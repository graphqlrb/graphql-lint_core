# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"

class TestSourceFile < Minitest::Test
  Core = GraphQL::LintCore

  def test_a_location_counts_characters
    source = source("query Q { a(b: \"\"\"\né\"\"\") c }\n")
    field = Core::Parser.parse(source.parse_text, filename: "a.graphql").definitions.first.selections.last
    assert_equal ["a.graphql", 2, 7], source.location(field).to_a.first(3)
    assert_equal [["a.graphql", 2, nil, nil, nil], ["a.graphql", 3, 3, nil, nil], nil], [source.location(2).to_a, source.location(3, 3).to_a, source.location(nil)]
    assert_nil source("a", generated: true).location(1, 1)
  end

  def test_a_byte_order_mark_is_not_a_part_of_the_text
    source = source("\uFEFFtype Query { a: Int }")
    assert_equal "type Query { a: Int }", source.text
    assert_equal 6, source.name_location(Core::Parser.parse(source.parse_text, filename: "a.graphql").definitions.first).column
    assert_equal ["Expected UTF-8 text in a.graphql.", "Invalid UTF-8 in a.graphql."],
      [nil, "\xFF"].map { |text| assert_raises(Core::InputError) { source(text) }.message }
  end

  def test_the_text_for_the_parser_ends_with_one_line_break
    assert_equal ["a\n", "a\n", "a\n\n", "\n"], ["a", "a\n", "a\n\n", ""].map { |text| source(text).parse_text }
  end

  def test_finds_the_name_of_each_node
    text = <<~GRAPHQL
      "A name: id" directive @tag(id: ID) repeatable on FIELD
      """
      id
      """
      extend type Query { id: ID, "name" other(id: ID, name: ID = "id"): ID }
      query Q($id: ID) @tag { id, x: id @tag, ...Q }
    GRAPHQL
    source = source(text.sub("extend ", ""))
    nodes = Core::Parser.parse(source.parse_text, filename: "a.graphql").definitions
    fields = nodes[1].fields
    query = nodes[2]
    columns = ->(*items) { items.map { |node| source.name_location(node).to_a[1, 2] } }
    assert_equal [[1, 25], [1, 29], [5, 6], [5, 14], [5, 29], [5, 35], [5, 43]], columns.(nodes[0], *nodes[0].arguments, nodes[1], *fields, *fields[1].arguments)
    assert_equal [[6, 7], [6, 10], [6, 19], [6, 25], [6, 32], [6, 36], [6, 44]],
      columns.(query, *query.variables, *query.directives, *query.selections.first(2), *query.selections[1].directives, query.selections[2])
    assert_equal [[5, 14], [6, 1]], columns.(fields.first.merge(name: "renamed"), GraphQL::Language::Nodes::OperationDefinition.new(line: 6, col: 1))

    extension = source("extend type Query { id: ID }")
    assert_equal 13, extension.name_location(Core::Parser.parse(extension.text, filename: "a.graphql").definitions.first).column
    assert_nil source(text, generated: true).name_location(query)
  end

  def test_tells_block_descriptions_from_inline_ones
    index = index(<<~GRAPHQL)
      type Query {
        "One." a: Int, """Two.""" b(c: Int, "\\"\\"\\"" d: Int): Int
        e: Int """
        Three.
        """
        f: Int
        "" g: Int
      }
    GRAPHQL
    styles = %w[a b b(c:) b(d:) e f g].map { |name| index.find("Query.#{name}").then { |member| [member.description, member.description_style] } }
    assert_equal [["One.", :inline], ["Two.", :block], [nil, nil], ['"""', :inline], [nil, nil], ["Three.", :block], ["", :inline]], styles
    assert_equal [nil, nil], [index.find("Query").description, index.find("Query").description_style]

    generated = Core::SchemaLoader.load(GraphQL::Schema.from_definition('type Query { "One." a: Int }')).index.find("Query.a")
    assert_equal ["One.", :block], [generated.description, generated.description_style]
  end

  def test_reads_the_description_of_the_schema
    {
      'type Q { "日本" a: Int } "The API." schema { query: Q }' => "The API.",
      "\"\"\"\nThe\nAPI.\n\"\"\"\nschema { query: Q } type Q { a: Int }" => "The\nAPI.",
      '"Q" type Q { a: Int } schema { query: Q }' => nil,
      '"Query" type Query { a: Int }' => nil
    }.each do |text, description|
      description.nil? ? assert_nil(index(text).schema_description, text) : assert_equal(description, index(text).schema_description, text)
    end
  end

  private

  def source(text, **options) = Core::SourceFile.new(path: "a.graphql", text: text, **options)

  def index(sdl)
    loaded = Core::SchemaLoader.load("-", stdin: StringIO.new(sdl))
    assert_empty loaded.diagnostics.map(&:message)
    loaded.index
  end
end
