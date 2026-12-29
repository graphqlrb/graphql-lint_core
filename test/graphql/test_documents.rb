# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"
require "tmpdir"

class TestDocuments < Minitest::Test
  Core = GraphQL::LintCore
  SCHEMA = "type Query { id: ID user: User } type User { id: ID name(size: Int): String }"

  def test_reads_the_matching_files_once_and_in_order
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        FileUtils.mkdir_p(%w[app/old app/folder.graphql])
        %w[app/b.gql app/a.graphql app/notes.txt app/old/c.graphql].each { |path| File.write(path, "# #{path}") }
        read = ->(**options) { [].tap { |found| Core::Documents::FileSource.new(**options).each_document { |path, text| found << [path, text] } } }

        all = %w[app/a.graphql app/b.gql app/old/c.graphql].map { |path| [path, "# #{path}"] }
        assert_equal all, read.(include: ["app/**/*", "app/b.gql"])
        assert_equal all.last(1), read.(include: "app/old/*")
        assert_equal all.first(1), read.(include: ["app/**/*"], exclude: ["app/old/**", "**/*.{gql,txt}"])
        assert_equal all.first(2), read.(include: ["app/**/*"], exclude: "app/old/*")
        assert_empty read.(include: "missing/*")

        set = Core::DocumentSet.new(Core::Documents::FileSource.new(include: "app/**/*"))
        assert_equal all.map(&:first), set.sources.map(&:path)
      end
    end
  end

  def test_a_set_needs_documents_and_a_known_resolution
    assert_match(/must be a path-to-text mapping or a document source/, assert_raises(Core::InputError) { Core::DocumentSet.new(["a.graphql"]) }.message)
    error = assert_raises(Core::ConfigError) { Core::DocumentSet.new({}, fragment_resolution: "local") }
    assert_equal "documents.fragment_resolution must be global or same_file.", error.message
    ["app", { "~" => 1 }, { "~" => ["app", nil] }].each do |aliases|
      error = assert_raises(Core::ConfigError) { Core::DocumentSet.new({}, aliases: aliases) }
      assert_equal "documents.aliases must map each name to a directory or a list of directories.", error.message
    end
    assert_empty Core::DocumentSet.new({}, fragment_resolution: :same_file).documents
  end

  def test_describes_documents_and_definitions
    set = set("b\\b.gql" => "\n\nfragment F on User { id }\n mutation { a }", "a.gql" => "query Q { user { ...F ... on User { ...G } } }", :"c.gql" => "fragment G on User { id }")
    assert_equal %w[a.gql b/b.gql c.gql], set.documents.map(&:path)
    assert_equal [["a.gql", 1, 1], ["b/b.gql", 1, 1]], set.documents.first(2).map { |document| document.location.to_a.first(3) }
    assert_equal [["query", "Q", "Q", 1, true], ["fragment", "F", "F", nil, false], ["mutation", nil, "<anonymous>@b/b.gql#1", 1, true], ["fragment", "G", "G", nil, false]],
      set.documents.flat_map(&:definitions).map { |item| [item.kind, item.name, item.display_name, item.ordinal, item.operation?] }
    assert_equal ["b/b.gql", 4, 2], set.operations.last.location.to_a.first(3)

    query, fragment = set.operations.first, set.fragments.first
    assert_equal %w[F G], set.spreads.map(&:name)
    assert_equal set.fragments, set.spreads.map { |spread| set.resolve(spread) }
    assert_equal [query, query, fragment], [set.owner(set.spreads.last), set.owner(query.node), set.owner(fragment.node)]
    assert_equal [%w[Q], %w[Q], %w[Q], []], [set.operations_for(query), set.operations_for(fragment), set.operations_for(set.spreads.first), set.operations_for(GraphQL.parse("{ a }"))]
    assert_nil set.owner(GraphQL.parse("{ a }"))
  end

  def test_names_operations_so_that_each_name_is_unique
    set = set("a.gql" => "query Q { id }\nquery Q { id }\nquery Only { id }", "b.gql" => "query Q { id }", "c.gql" => "{ id }", "d.gql" => "{ id } query R { id }")
    assert_equal %w[Q@a.gql#1 Q@a.gql#2 Only Q@b.gql <anonymous>@c.gql#1 <anonymous>@d.gql#1 R], set.operations.map(&:display_name)
    assert_equal [["spec/lone-anonymous-operation", "d.gql", ["<anonymous>@d.gql#1"]]],
      set.diagnostics.map { |item| [item.rule_id, item.location.path, item.operations] }
  end

  def test_problems_of_a_file_have_a_place_in_it
    {
      "" => ["core/syntax-error", 1, 1, "Unexpected end of document"],
      "query Q {\n  a(" => ["core/syntax-error", 2, 4, nil],
      "\xFF" => ["core/syntax-error", 1, 1, "Invalid UTF-8 in a.gql."],
      nil => ["core/syntax-error", 1, 1, "Expected UTF-8 text in a.gql."],
      "\n  fragment on User { id }" => ["spec/executable-definitions", 2, 3, "An executable fragment must have a name."],
      "\n scalar A" => ["spec/executable-definitions", 2, 2, "A schema definition cannot occur in an executable document."]
    }.each do |text, (rule, line, column, message)|
      set = set("a.gql" => text)
      diagnostic = set.diagnostics.fetch(0)
      assert_equal [1, rule, :error, "a.gql", line, column], [set.diagnostics.size, diagnostic.rule_id, diagnostic.severity, *diagnostic.location.to_a.first(3)], text.inspect
      assert_equal message, diagnostic.message if message
      assert_empty set.operations + set.fragments
    end
  end

  def test_reports_each_cycle_of_fragments_once
    cycles = ->(text) do
      set("a.gql" => text).diagnostics.map { |item| [item.message, item.location.column, item.operations, item.data[:fragments]] }
    end
    assert_equal [["Fragment cycle: A -> B -> A.", 81, ["Q"], %w[A B A]]],
      cycles.("query Q { ...A } fragment A on User { ...B } fragment B on User { name ... { id ...A } }")
    assert_equal [["Fragment cycle: A -> A.", 60, [], %w[A A]]], cycles.("fragment D on User { ...A ...A } fragment A on User { name ...A }")
    assert_equal [["Fragment cycle: B -> C -> B.", 88, [], %w[B C B]]], cycles.("fragment A on User { ...B } fragment B on User { ...C } fragment C on User { id id id  ...B }")
    assert_empty cycles.("fragment A on User { ...B ...C } fragment B on User { ...D } fragment C on User { ...D ...B } fragment D on User { id }")
  end

  def test_a_unit_has_one_definition_and_the_fragments_that_it_needs
    set = set("a.gql" => "query Q { user { ...A ...C } } fragment A on User { ...B ...A } fragment B on User { ...A } fragment C on User { id } " \
      "fragment Unused on User { ...C ...Loop } fragment Loop on User { ...Loop }")
    assert_equal [["Q", "Q", %w[A B C]], ["Unused", nil, %w[C Loop]], ["Loop", nil, []]],
      set.units.map { |unit| [unit.definition.name, unit.operation&.name, unit.fragments.map(&:name)] }
  end

  def test_the_diagnostics_of_a_unit
    set = set("a.gql" => "query A { ...None } query B { id } scalar S", "b.gql" => "query C { id }", "c.gql" => "scalar S", "d.gql" => "fragment F on User { ...Nothing }")
    found = set.units.to_h { |unit| [unit.definition.name, set.diagnostics_for(unit).map { |item| [item.rule_id, item.location.path] }] }
    definitions = ["spec/executable-definitions", "a.gql"]
    assert_equal({
      "A" => [["spec/known-fragment-names", "a.gql"], definitions], "B" => [definitions], "C" => [], "F" => [["spec/known-fragment-names", "d.gql"]]
    }, found)
    unknown = set.diagnostics.first
    assert_equal ["Fragment `None` could not be resolved.", { fragment: "None" }, [], ["A"]], [unknown.message, unknown.data, unknown.related, unknown.operations]
  end

  def test_the_candidates_of_an_ambiguous_fragment_are_related
    diagnostic = set("a.gql" => "query A { user { ...F } }", "b.gql" => "fragment F on User { id }", "c.gql" => "\nfragment F on User { name }").diagnostics.first
    assert_equal [["Candidate definition", "b.gql", 1], ["Candidate definition", "c.gql", 2]],
      diagnostic.related.map { |item| [item[:message], item[:location].path, item[:location].line] }
  end

  def test_fragments_of_one_name_do_not_mix_in_the_validation
    assert_empty errors({
      "q.gql" => "query Q { ...A ...B }",
      "a.gql" => "fragment A on Query { user { ...Shared } } fragment Shared on User { name }",
      "b.gql" => "fragment B on Query { ...Shared ...GraphqlLintFragment1 } fragment Shared on Query { id } fragment GraphqlLintFragment1 on Query { id }"
    })
    assert_equal ["Fragment Shared on Query can't be spread inside User"], errors({
      "q.gql" => "query Q { ...A ...B }",
      "a.gql" => "fragment A on Query { user { ...Shared } } fragment Shared on Query { id }",
      "b.gql" => "fragment B on Query { ...Shared } fragment Shared on Query { user { id } }"
    }).map(&:message)
  end

  def test_an_ambiguous_fragment_is_not_one_of_the_fragments_of_the_operation
    documents = {
      "q.gql" => "query Q { user { ...Bits name { ...Bits } } ...A }",
      "a.gql" => "fragment A on Query { ...Bits } fragment Bits on Query { id }",
      "b.gql" => "fragment Bits on Query { __typename }"
    }
    assert_equal ["spec/scalar-leafs"], errors(documents).map(&:rule_id)

    documents = documents.merge(
      "q.gql" => "query Q { user { ...Bits } ...A ...B }",
      "a.gql" => "fragment A on Query { ...Bits ...Shared } fragment Bits on Query { id } fragment Shared on Query { id }",
      "c.gql" => "fragment B on Query { ...Shared } fragment Shared on Query { id }"
    )
    assert_empty errors(documents)
  end

  def test_a_validation_error_says_where_and_what
    error = errors({ "q.gql" => "query Q {\n  user { name(size: \"a\") }\n}", "r.gql" => "query R { user { id } }" }).fetch(0)
    assert_equal ["spec/value-literals-of-correct-type", :error, "argumentLiteralsIncompatible", ["q.gql", 2, 10], ["Q"], []],
      [error.rule_id, error.severity, error.message_key, error.location.to_a.first(3), error.operations, error.related]
    assert_equal "Argument 'size' on Field 'name' has an invalid value (\"a\"). Expected type 'Int'.", error.message
    assert_equal "Update the document to satisfy the GraphQL validation rule.", error.suggestion
    assert_equal ["argumentLiteralsIncompatible", ["query Q", "user", "name", "size"], "size"],
      [error.data[:code], error.data[:path], error.data[:extensions]["argumentName"]]
  end

  def test_the_other_places_of_a_conflict_are_related
    error = errors({ "q.gql" => "query Q {\n  user {\n    a: id\n    ...F\n  }\n}", "f.gql" => "fragment F on User { a: name }" }).fetch(0)
    assert_equal ["spec/overlapping-fields-can-be-merged", ["q.gql", 3, 5]], [error.rule_id, error.location.to_a.first(3)]
    assert_equal [["Related document location", ["f.gql", 1, 22]]], error.related.map { |item| [item[:message], item[:location].to_a.first(3)] }
  end

  def test_columns_of_validation_errors_count_characters
    text = 'query Q { user { a: name(size: "日本") b: name(size: "é") } }'
    assert_equal [text.index("a:") + 1, text.index("b:") + 1], errors({ "q.gql" => text }).map { |item| item.location.column }
  end

  def test_lists_the_rules_of_its_errors
    ids = Core::OperationValidator::RULE_IDS
    assert_equal ids.uniq, ids
    found = errors({ "q.gql" => "query Q($a: Int, $a: Int) { b user user { ...F @c id(d: 1) } } fragment F on User { user { ...F } }" }).map(&:rule_id)
    assert_operator found.uniq.size, :>, 4
    assert_empty found - ids
    assert_includes ids, "spec/other"
  end

  def test_limits_the_number_of_errors
    documents = { "q.gql" => "query Q { a b c d }" }
    assert_equal 4, errors(documents).size
    assert_equal 2, errors(documents, max_errors: 2).size
  end

  def test_a_variable_below_an_error_is_not_unused
    {
      "query Q($a: ID, $b: ID) { none(id: $a) { id } }" => %w[$b],
      "query Q($a: ID, $b: ID) { none(ids: [[{ id: $a }]]) id @none(id: $b) }" => [],
      "query Q($a: ID) { ...None }" => [],
      "query Q($a: ID, $b: ID) { ...F } fragment F on Query { none(id: $a) }" => %w[$b],
      "query Q($a: ID = 1, $b: ID) { id }" => %w[$a $b]
    }.each do |text, unused|
      found = errors({ "q.gql" => text }).select { |item| item.rule_id == "spec/no-unused-variables" }
      assert_equal unused, found.map { |item| item.message[/\$\w+/] }, text
    end
  end

  def test_a_validation_that_takes_too_long_is_a_warning
    slow = Class.new(GraphQL::Schema::Scalar) do
      graphql_name "Slow"
      define_singleton_method(:coerce_input) { |*| Queue.new.pop }
    end
    query = Class.new(GraphQL::Schema::Object) do
      graphql_name "Query"
      field(:id, "ID") { argument :slow, slow }
    end
    loaded = Core::SchemaLoader.load("-", stdin: StringIO.new(SCHEMA))
    loaded.schema = Class.new(GraphQL::Schema) { query(query) }
    set = set("q.gql" => "query Q { id(slow: 1) }")
    diagnostic = Core::OperationValidator.new(loaded, timeout: 0.01).validate(set).fetch(0)
    assert_equal ["core/validation-timeout", :warning, "validationTimeout", "Increase the validation timeout.", ["q.gql", 1, 1], ["Q"]],
      [diagnostic.rule_id, diagnostic.severity, diagnostic.message_key, diagnostic.suggestion, diagnostic.location.to_a.first(3), diagnostic.operations]
  end

  private

  def set(documents) = Core::DocumentSet.new(documents)

  def errors(documents, **options)
    loaded = Core::SchemaLoader.load("-", stdin: StringIO.new(SCHEMA))
    Core::OperationValidator.new(loaded, **options).validate(set(documents))
  end
end
