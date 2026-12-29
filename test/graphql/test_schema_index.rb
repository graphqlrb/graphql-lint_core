# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"
require "tmpdir"

class TestSchemaIndex < Minitest::Test
  Core = GraphQL::LintCore
  SDL = <<~GRAPHQL
    directive @tag(size: TagSize) on OBJECT | FIELD_DEFINITION | SCHEMA
    directive @meta(level: Level) on SCHEMA
    directive @show(when: When) repeatable on FIELD | OBJECT
    directive @quiet(never: Never) on OBJECT
    "The API."
    schema @meta { query: Query }
    extend schema @tag { mutation: Change }
    "A date." scalar Date @specifiedBy(url: "https://example.com/date")
    type Query { node(id: ID!, filter: Filter = {}): Node any: Any @tag old: Int @deprecated bad: Int @deprecated(reason: "Slow.") }
    type Change { save(input: Input!): Boolean }
    interface Node { id: ID! }
    interface Named implements Node { id: ID! name: String }
    type User implements Named & Node { id: ID! name: String team: Team @tag(size: BIG) }
    extend type User @tag { born: Date }
    type Team { id: ID! @note }
    union Any = User | Photo
    type Photo { url: String }
    type Lost { id: ID }
    input Filter { text: String! = "a" sort: Sort }
    input Input @oneOf { choice: Choice id: ID }
    input Choice { sort: Sort! }
    enum Sort { ASC DESC }
    enum TagSize { BIG }
    enum Level { LOW }
    enum When { NOW }
    enum Never { NO }
    enum Mark { NEW }
    directive @note(mark: Mark) on FIELD_DEFINITION
  GRAPHQL

  def test_describes_types
    types = index.types
    assert_equal({
      "Query" => [:object, :query, :output], "Change" => [:object, :mutation, :output], "Node" => [:interface, nil, :output],
      "Named" => [:interface, nil, :output], "User" => [:object, nil, :output], "Any" => [:union, nil, :output], "Photo" => [:object, nil, :output],
      "Lost" => [:object, nil, :unreachable], "Filter" => [:input_object, nil, :input], "Choice" => [:input_object, nil, :input], "Sort" => [:enum, nil, :input],
      "TagSize" => [:enum, nil, :input], "Level" => [:enum, nil, :input], "When" => [:enum, nil, :input], "Never" => [:enum, nil, :unreachable], "Mark" => [:enum, nil, :input],
      "Date" => [:scalar, nil, :output], "String" => [:scalar, nil, :both], "Int" => [:scalar, nil, :output], "ID" => [:scalar, nil, :both], "Float" => [:scalar, nil, :unreachable]
    }, types.slice(*%w[Query Change Node Named User Any Photo Lost Filter Choice Sort TagSize Level When Never Mark Date String Int ID Float])
      .transform_values { |type| [type.kind, type.root_kind, type.position] })
    assert_equal [%w[Boolean Date Float ID Int String], %w[__Directive __DirectiveLocation]],
      [types.values.select { |type| type.kind == :scalar }.map(&:name).sort, types.keys.grep(/\A__D/).sort]
    assert_equal [%w[Boolean Float ID Int String], true], [types.values.select { |type| type.builtin? && type.kind == :scalar }.map(&:name).sort, types["__Type"].builtin?]
    assert_equal [%w[User], %w[User], %w[User Photo], []], %w[Node Named Any User].map { |name| types[name].possible_types }
    assert_equal [%w[Named Node], []], [types["User"].interfaces, types["Team"].interfaces]
    assert_equal({ "Node" => %w[Named User], "Named" => %w[User] }, index.implementations.reject { |name, _| name.start_with?("__") }.transform_values(&:sort))
    assert_equal [%w[id name team born], %w[url], nil], [types["User"].fields.keys, types["Photo"].fields.keys, types["User"].field("none")]
    assert_equal ["User.born", %w[text sort], {}, %w[ASC DESC]],
      [types["User"].field("born").coordinate, types["Filter"].input_fields.keys, types["Filter"].fields, types["Sort"].values.keys]
    assert_predicate types, :frozen?
    assert_predicate index.directives, :frozen?
  end

  def test_inspects_as_a_name_instead_of_the_whole_schema
    core = "GraphQL::LintCore"
    assert_equal ["#<#{core}::SchemaIndex>", "#<#{core}::TypeInfo User>", "#<#{core}::FieldInfo User.born>", "#<#{core}::DirectiveInfo @skip>"],
      [index, *%w[User User.born @skip].map { |name| index.find(name) }].map(&:inspect)
  end

  def test_describes_members
    assert_equal ["https://example.com/date", nil, "A date.", :inline], [*%w[Date Int].map { |name| index.types[name].specified_by_url }, index.find("Date").description, index.find("Date").description_style]
    assert_equal [true, false], [index.find("Input").one_of?, index.find("Filter").one_of?]
    assert_equal [["-", 14, 1]], index.find("User").extension_locations.map { |location| location.to_a.first(3) }
    assert_empty index.find("Team").extension_locations
    assert_equal [:query, nil], [index.find("Query.any").root_kind, index.find("User.id").root_kind]
    assert_equal [nil, ["No longer supported", false], ["Slow.", true]],
      %w[any old bad].map { |name| index.find("Query.#{name}").deprecation&.then { |deprecation| [deprecation.reason, deprecation.explicit?] } }
    assert_equal ["-", 9, 78], index.find("Query.old").deprecation.location.to_a.first(3)
    assert_equal [true, false, false, false], ["Query.node(id:)", "Query.node(filter:)", "Filter.text", "Input.id"].map { |coordinate| index.find(coordinate).required? }
    assert_equal ["Query.node", "Filter", "Sort"], ["Query.node(id:)", "Filter.sort", "Sort.ASC"].map { |coordinate| index.find(coordinate).owner.coordinate }
    assert_equal %w[Filter Filter], [index.find("Query.node(filter:)").type.named_type_info.name, index.find("Query.node(filter:)").type.to_s]
    assert_nil index.find("Query.none")

    applications = index.find("User").directives + index.find("User.team").directives
    assert_equal [["tag", {}, "User", 0, 14], ["tag", { "size" => "BIG" }, "User.team", 0, 13]],
      applications.map { |item| [item.name, item.arguments.transform_values(&:to_s), item.target.coordinate, item.index, item.location.line] }
  end

  def test_describes_directives
    directives = index.directives
    assert_equal %w[deprecated include meta note oneOf quiet show skip specifiedBy tag], directives.keys.sort
    assert_equal({ "tag" => [false, true, false, false], "show" => [true, true, true, false], "skip" => [true, false, false, true] },
      directives.slice("tag", "show", "skip").transform_values { |item| [item.executable?, item.type_system?, item.repeatable?, item.builtin?] })
    assert_equal ["@tag", "@tag(size:)", "@tag"], [index.find("@tag").coordinate, index.find("@tag(size:)").coordinate, index.find("@tag(size:)").owner.coordinate]
    assert_equal [true, false], [index.find("@skip(if:)").builtin?, index.find("@tag(size:)").builtin?]
  end

  def test_describes_the_schema
    assert_equal ["The API.", ["-", 6, 1], %w[meta tag]], [index.schema_description, index.schema_location.to_a.first(3), index.schema_directives.map(&:name)]
    assert_equal({ "query" => "Query", "mutation" => "Change" }, index.roots)
    assert_equal ["Query", "node", "BIG", nil], [index.find("Query"), index.find("Query.node"), index.find("TagSize.BIG")].map { |member| member.graphql_member.graphql_name } + [Core::SchemaIndex.new(GraphQL.parse(SDL), []).find("Query").graphql_member]

    extended = load("extend schema @meta { query: Q } type Q { a: Int } directive @meta on SCHEMA").index
    assert_equal [1, %w[meta], { "query" => "Q" }], [extended.schema_location.line, extended.schema_directives.map(&:name), extended.roots]
    inferred = load("type Query { a: Int } type Mutation { a: Int } type Other { a: Int }").index
    assert_equal [{ "query" => "Query", "mutation" => "Mutation" }, nil, []], [inferred.roots, inferred.schema_location, inferred.schema_directives]
  end

  def test_knows_where_a_type_is_referenced
    references = index.reverse_references.transform_values { |members| members.map(&:coordinate).sort }
    assert_equal ["Named", "Query.node", "User"], references["Node"]
    assert_equal ["Change.save(input:)"], references["Input"]
    assert_equal ["Choice.sort", "Filter.sort"], references["Sort"]
    assert_equal ["Any"], references["Photo"]
  end

  def test_members_of_the_prelude
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, "a.graphql"), "type Query { a: Money @cost(size: 1) }")
      File.write(File.join(directory, "prelude.graphql"), "scalar Money directive @cost(size: Int) on FIELD_DEFINITION")
      loaded = Core::SchemaLoader.load("a.graphql", prelude: "prelude.graphql", base_dir: directory)
      prelude = ->(coordinate) { loaded.index.find(coordinate).prelude? }
      assert_empty loaded.diagnostics
      assert_equal [true, true, true, false, false, false], ["Money", "@cost", "@cost(size:)", "Query", "Query.a", "Int"].map(&prelude)
      assert_equal %w[prelude.graphql a.graphql], loaded.source_files.map(&:path)
    end
  end

  def test_literals
    values = {
      "1" => ["1", 1], "1.50" => ["1.5", 1.5], '"a\"b"' => ['"a\"b"', 'a"b'], "true" => ["true", true], "null" => ["null", nil], "A" => %w[A A],
      "[1, [A]]" => ["[1, [A]]", [1, ["A"]]], "{b: 1, a: {c: null}}" => ["{a: {c: null}, b: 1}", { "a" => { "c" => nil }, "b" => 1 }]
    }
    values.each do |text, (literal, value)|
      actual = Core::Value.new(GraphQL.parse("{ a(b: #{text}) }").definitions.first.selections.first.arguments.first.value)
      assert_equal [literal, literal, value], [actual.literal, actual.to_s, actual.value], text
    end
    assert_equal "Infinity", Core::Value.new(Float::INFINITY).literal
    missing = Core::DefaultValue.new
    assert_equal [false, nil, ""], [missing.present?, missing.literal, missing.to_s]
  end

  def test_coordinates_of_graphql_ruby_members
    schema = load(SDL).schema
    query = schema.query
    directive = schema.directives["tag"]
    members = {
      "Query" => query, "Query.node" => query.fields["node"], "Query.node(id:)" => query.fields["node"].arguments["id"], "Sort.ASC" => schema.types["Sort"].enum_values.first,
      "Filter.text" => schema.types["Filter"].arguments["text"], "@tag" => directive, "@tag(size:)" => directive.arguments["size"]
    }
    members.each { |coordinate, member| assert_equal coordinate, Core::Coordinate.for(member) }
    assert_equal "Query.node", Core::Coordinate.for(index.find("Query.node"))
  end

  def test_coordinate_patterns
    pattern = ->(text, *coordinates) { coordinates.select { |coordinate| Core::CoordinatePattern.new(text).match?(coordinate) } }
    all = ["User", "User.name", "User.name(size:)", "@tag", "@tag(size:)", "SuperUser", "User\n"]
    assert_equal ["User"], pattern.("User", *all)
    assert_equal %w[User SuperUser], pattern.("*User", *all)
    assert_equal ["User.name(size:)", "@tag(size:)"], pattern.("**(*:)", *all)
    assert_equal all, pattern.("**", *all) + ["User\n"]
    refute Core::CoordinatePattern.new("**").match?(nil)
    assert_equal "Coordinate pattern must be a string.", assert_raises(Core::InputError) { Core::CoordinatePattern.new(/a/) }.message
  end

  def test_members_know_where_they_and_their_names_and_descriptions_start
    index = load(%("""Dates.""" type Query { "Now." now: Int then: Int }\n)).index
    columns = %w[Query Query.now Query.then].map do |name|
      member = index.find(name)
      [member.description_location, member.location, member.name_location].map { |place| place&.column }
    end
    assert_equal [[1, 14, 19], [27, 34, 34], [nil, 43, 43]], columns
    int = index.find("Int")
    assert_equal [nil, nil, nil], [int.description_location, int.location, int.name_location]
  end

  private

  def index = @index ||= load(SDL).index

  def load(sdl)
    Core::SchemaLoader.load("-", stdin: StringIO.new(sdl)).tap { |loaded| assert_empty loaded.diagnostics.map(&:message) }
  end
end
