# frozen_string_literal: true

require "minitest/autorun"
require "stringio"
require "graphql/lint_core"

class LintCoreOperationsTest < Minitest::Test
  Core = GraphQL::LintCore

  def test_shared_fragment_uses_its_own_location_and_related_operations
    set = document_set(
      "a.graphql" => "query A { ...Shared }",
      "b.gql" => "query B { ...Shared }",
      "shared.gql" => "fragment Shared on Query { missing }"
    )
    assert_empty set.diagnostics
    assert_equal %w[A B], set.operations_for(set.fragments.first)
    errors = Core::OperationValidator.new(schema).validate(set)
    assert_equal 1, errors.size
    assert_equal "spec/fields-on-correct-type", errors.first.rule_id
    assert_equal "shared.gql", errors.first.location.path
    assert_equal %w[A B], errors.first.operations
    assert_equal "missing", errors.first.data.fetch(:extensions).fetch("fieldName")
  end

  def test_fragment_resolution_prefers_local_definition_and_detects_cycles
    documents = {
      "a.graphql" => "query A { ...Shared } fragment Shared on Query { ...Shared }",
      "b.gql" => "fragment Shared on Query { name }",
      "c.gql" => "query C { ...Shared }"
    }
    set = document_set(documents)
    assert_equal ["spec/no-fragment-cycles", "spec/known-fragment-names"], set.diagnostics.map(&:rule_id)
    assert_equal ["A"], set.operations_for(set.fragments.first)
    assert_empty set.operations_for(set.fragments.last)
    assert_equal 1, set.units.count { |unit| unit.definition.fragment? }
    assert_equal 1, set.diagnostics_for(set.units.find { |unit| unit.definition.name == "C" }).size

    same_file = Core::Documents::DocumentSet.new(documents, fragment_resolution: "same_file")
    unknown = same_file.diagnostics.find { |diagnostic| diagnostic.rule_id == "spec/known-fragment-names" }
    assert_empty unknown.related
  end

  def test_import_comments_select_one_of_the_fragments_of_a_name
    set = document_set(
      "app/shared/bits.gql" => "fragment Bits on Query { name }",
      "app/admin/bits.gql" => "fragment Bits on Query { id }",
      "app/admin/alias.gql" => "#import \"~/shared/bits.gql\"\nquery Alias { ...Bits }",
      "app/admin/relative.gql" => "# import './bits.gql'\nquery Relative { ...Bits }",
      "app/admin/both.gql" => "#import \"./bits.gql\"\n#import \"../shared/bits.gql\"\nquery Both { ...Bits }",
      "app/admin/none.gql" => "query None { ...Bits }"
    )
    assert_equal ["Relative"], set.operations_for(set.fragments.find { |fragment| fragment.path == "app/admin/bits.gql" })
    assert_equal ["Alias"], set.operations_for(set.fragments.find { |fragment| fragment.path == "app/shared/bits.gql" })
    assert_equal %w[app/admin/both.gql app/admin/none.gql], set.diagnostics.map { |diagnostic| diagnostic.location.path }
    assert_equal "Fragment `Bits` has 2 definitions, and no `#import` comment selects one of them: `app/admin/bits.gql`, `app/shared/bits.gql`.", set.diagnostics.first.message
  end

  def test_equal_copies_of_a_fragment_resolve_a_spread
    outer = "fragment Outer on Query { a { ...Inner } }"
    inner = "fragment Inner on Query { name }"
    documents = {
      "a.api.ts" => "gql`#{outer.sub(" {", " {\n ")} ${Inner}`; gql`#{inner}`; gql`query A { ...Outer }`", "a.graphql" => "query B { ...Outer }",
      "outer.graphql" => outer, "z/outer.graphql" => outer, "inner.graphql" => inner
    }
    set = document_set(documents)
    assert_empty set.diagnostics
    assert_equal({ "a.api.ts" => [["A"], ["A"]], "outer.graphql" => [["B"]], "z/outer.graphql" => [[]], "inner.graphql" => [["B"]] },
      set.fragments.group_by(&:path).transform_values { |fragments| fragments.map { |fragment| set.operations_for(fragment) } })
    assert set.candidate?(set.fragments.find { |fragment| fragment.path == "z/outer.graphql" })

    refute document_set("q.gql" => "{ ...F }", "f.gql" => "fragment F on Query { name }").then { |other| other.candidate?(other.fragments.first) }
    loop = { "a" => "fragment A on Query { ...B }", "b" => "fragment B on Query { ...A }" }
    set = document_set("q.gql" => "{ ...A }", **loop.flat_map { |name, text| [["#{name}.gql", text], ["z/#{name}.gql", text]] }.to_h)
    assert_equal %w[spec/no-fragment-cycles], set.diagnostics.map(&:rule_id).uniq

    unclear = ->(changes) { document_set({ **documents, "a.api.ts" => "query" }.merge(changes)).diagnostics.filter_map { |item| item.data[:fragment] } }
    assert_empty unclear.({})
    assert_equal %w[Outer Inner Inner], unclear.({ "other.graphql" => inner.sub("name", "id") })
    assert_equal %w[Outer], unclear.({ "z/outer.graphql" => outer.sub("a {", "b {") })
    assert_equal %w[Outer], unclear.({ "a.graphql" => "query B { ...Outer } #{outer} #{outer}" }).uniq
  end

  def test_aliases_name_the_directories_of_import_comments
    documents = {
      "app/js/bits.gql" => "fragment Bits on Query { ...More }",
      "app/js/more.gql" => "fragment More on Query { name }",
      "ee/app/js/bits.gql" => "fragment Bits on Query { id }",
      "app/js/plain.gql" => "#import \"~/bits.gql\"\nquery Plain { ...Bits }",
      "app/js/first.gql" => "#import \"~/any/bits.gql\"\nquery First { ...Bits }",
      "app/js/other.gql" => "#import \"~/gone/bits.gql\"\nquery Other { ...Bits }"
    }
    selected = lambda do |aliases, files = documents|
      set = GraphQL::LintCore::Documents::DocumentSet.new(files, aliases: aliases)
      [set, set.operations.to_h { |operation| [operation.name, set.resolve(operation.node.selections.first)&.path] }]
    end

    set, paths = selected.call({ "~" => "app/js", "~/any" => ["ee/app/js", "app/js"] })
    assert_equal({ "Plain" => "app/js/bits.gql", "First" => "ee/app/js/bits.gql", "Other" => nil }, paths)
    assert_equal [true, true, true], set.fragments.map { |fragment| set.candidate?(fragment) }
    assert_equal ["app/js/other.gql"], set.diagnostics.map { |diagnostic| diagnostic.location.path }
    refute_match(/aliases/, set.diagnostics.first.message)

    _, paths = selected.call({ "~" => "app/js", "~/any" => ["missing", "app/js"] })
    assert_equal "app/js/bits.gql", paths["First"]

    set, = selected.call({ "~/any" => ["ee/app/js", "app/js"] }, documents.except("app/js/plain.gql", "app/js/other.gql"))
    assert_equal({ "app/js/bits.gql" => true, "app/js/more.gql" => true, "ee/app/js/bits.gql" => false },
      set.fragments.to_h { |fragment| [fragment.path, set.candidate?(fragment)] })

    set, paths = selected.call({})
    assert_equal [nil], paths.values.uniq
    assert_equal [true, true, true], set.fragments.map { |fragment| set.candidate?(fragment) }
    hints = set.diagnostics.to_h { |diagnostic| [diagnostic.location.path, diagnostic.message[/Set .*/]] }
    assert_equal "Set `documents.aliases` to the directory of `~`.", hints.fetch("app/js/plain.gql")
    assert_nil hints.fetch("app/js/other.gql")
  end

  def test_names_a_few_of_the_files_that_define_a_fragment
    message = ->(count) { document_set("q.gql" => "{ ...F }", **(1..count).to_h { |number| ["#{number}.gql", "fragment F on Query { a#{number} }"] }).diagnostics.first.message[/them: (.*)/, 1] }
    assert_equal ["`1.gql`, `2.gql`, `3.gql`, `4.gql`.", "`1.gql`, `2.gql`, `3.gql`, and 2 more."], [message.(4), message.(5)]
  end

  def test_static_validation_uses_the_same_local_fragment_resolution_as_the_walker
    set = document_set(
      "query.gql" => "query Q { ...A ...B }",
      "a.gql" => "fragment A on Query { ...Shared } fragment Shared on Query { value: name }",
      "b.gql" => "fragment B on Query { ...Shared } fragment Shared on Query { value: id }"
    )
    assert_empty set.diagnostics
    issues = Core::OperationValidator.new(schema).validate(set)
    assert_includes issues.map(&:rule_id), "spec/overlapping-fields-can-be-merged"
  end

  def test_syntax_executable_definitions_and_anonymous_operations_keep_other_documents
    set = document_set(
      "a.gql" => "type Query { name: String }\n{ name }\nquery Other { name }",
      "b.gql" => "query Broken {",
      "c.gql" => "query Other { name }"
    )
    assert_equal %w[<anonymous>@a.gql#1 Other@a.gql Other@c.gql], set.operations.map(&:display_name)
    assert_equal %w[spec/executable-definitions spec/lone-anonymous-operation core/syntax-error],
      set.diagnostics.map(&:rule_id)
    refute set.diagnostics.last.fatal
  end

  def test_selections_that_graphql_ruby_only_warns_about_are_errors
    loaded = Core::SchemaLoader.load("-", stdin: StringIO.new(<<~GRAPHQL))
      type Query { search: Result }
      union Result = User | Team
      type User { size: Int }
      type Team { size: Int! }
    GRAPHQL
    set = document_set("query.gql" => "query Q { search { ... on User { size } ... on Team { size } } }")
    diagnostics = Core::OperationValidator.new(loaded).validate(set)
    assert_equal [["spec/overlapping-fields-can-be-merged", "query.gql"]],
      diagnostics.map { |diagnostic| [diagnostic.rule_id, diagnostic.location.path] }
  end

  def test_fragments_that_graphql_ruby_does_not_check
    loaded = Core::SchemaLoader.load("-", stdin: StringIO.new(<<~GRAPHQL))
      type Query { search: Result size: Int other: Other }
      union Result = User | Other
      type User { size: Int name: String }
      type Other { name: String }
    GRAPHQL
    found = lambda do |text|
      Core::OperationValidator.new(loaded).validate(document_set("a.graphql" => text)).map { |item| [item.rule_id, item.location.line] }
    end
    merge = "spec/overlapping-fields-can-be-merged"
    spread = "spec/possible-fragment-spread"
    assert_equal [[merge, 2]], found.("fragment Unused on User {\nx: name\nx: size }")
    assert_equal [[merge, 2]], found.("fragment Unused on User { ...Part }\nfragment Part on User { x: name x: size }")
    assert_equal [[merge, 2]], found.("query Q { search { ...Part } }\nfragment Part on User { x: name x: size }")
    assert_empty found.("fragment Unused on User { x: name x: name }")
    assert_equal [[spread, 2], [spread, 3]], found.("query Q {\n...Results\n... on Result { __typename } }\nfragment Results on Result { __typename }")
    assert_empty found.("query Q { other { ...Results ... on Result { __typename } } }\nfragment Results on Result { __typename }")
  end

  def test_every_operation_gets_the_same_suggestion
    loaded = Core::SchemaLoader.load(Class.new(GraphQL::Schema).from_definition(
      "type Query { user: User post: Post } type User { name1: Int name2: Int } type Post { names: Int }"
    ))
    set = document_set(
      "a.graphql" => "query A { user { name } }", "b.graphql" => "query B { user { name } }",
      "c.graphql" => "query C { post { name } }"
    )
    messages = Core::OperationValidator.new(loaded).validate(set).map(&:message)
    user = "Field 'name' doesn't exist on type 'User' (Did you mean `name2` or `name1`?)"
    assert_equal [user, user, "Field 'name' doesn't exist on type 'Post' (Did you mean `names`?)"], messages
  end

  def test_unreferenced_fragments_are_validated
    set = document_set("unused.graphql" => "fragment Unused on Query { missing }")
    diagnostics = Core::OperationValidator.new(schema).validate(set)
    assert_equal ["spec/fields-on-correct-type"], diagnostics.map(&:rule_id)
    assert_empty diagnostics.first.operations
  end

  def test_types_that_no_root_type_leads_to_exist
    loaded = Core::SchemaLoader.load("-", stdin: StringIO.new("type Query { ok: Int } type Payload { id: ID, kind: Kind } enum Kind { A }"))
    set = document_set("payload.graphql" => "fragment P on Payload { id kind missing } fragment M on Missing { id }")
    messages = Core::OperationValidator.new(loaded).validate(set).map(&:message)
    assert_equal 2, messages.size
    assert_match(/Field 'missing' doesn't exist on type 'Payload'/, messages.first)
    assert_match(/No such type Missing/, messages.last)
  end

  def test_built_in_scalars_exist_in_every_schema
    loaded = Core::SchemaLoader.load("-", stdin: StringIO.new("type Query { ok(n: Int): Int }"))
    set = document_set("a.graphql" => "query A($id: ID!, $date: Date) { ok(id: $id, date: $date) }")
    messages = Core::OperationValidator.new(loaded).validate(set).map(&:message)
    assert_equal ["Date isn't a defined input type (on $date)", "Field 'ok' doesn't accept argument 'date'",
      "Field 'ok' doesn't accept argument 'id'"], messages.sort

    set = document_set("a.graphql" => "query A($f: Float) { ok(n: $f) }")
    assert_equal ["spec/variables-in-allowed-position"], Core::OperationValidator.new(loaded).validate(set).map(&:rule_id)
  end

  def test_undefined_variables_in_one_of_objects_are_reported
    set = document_set("query.gql" => "query Q { choose(input: { tag: $undefined }) }")
    loaded = Core::SchemaLoader.load("-", stdin: StringIO.new("type Query { choose(input: Choice): Int } input Choice @oneOf { tag: Int }"))
    refute loaded.fatal?, loaded.diagnostics.map(&:message).join(", ")
    diagnostics = Core::OperationValidator.new(loaded).validate(set)
    assert_includes diagnostics.map(&:rule_id), "spec/no-undefined-variables"

    rules = ->(text) { Core::OperationValidator.new(loaded).validate(document_set("query.gql" => text)).map(&:rule_id) }
    assert_empty rules.("query Q { choose(input: { tag: 1 }) }")
    assert_empty rules.("query Q($tag: Int!) { choose(input: { tag: $tag }) }")
    assert_equal ["spec/one-of-input-objects"], rules.("query Q($tag: Int) { choose(input: { tag: $tag }) }")
  end

  def test_usage_walker_retains_types_literals_and_fragment_chain
    set = document_set(
      "a.gql" => "query A($input: Search) { ...Shared }",
      "shared.gql" => "fragment Shared on Query { aliasName: name(filter: { tags: [NEW] }) }"
    )
    usage = Core::UsageIndex.new(schema.index, set)
    assert_equal [:type, :variable_type], usage.for_coordinate("Search").map { |ref| [ref.kind, ref.via] }.first
    assert usage.for_coordinate("Search").any? { |ref| ref.via == :literal }
    reference = usage.for_coordinate("Tag.NEW").first
    assert_equal :enum_value, reference.kind
    assert_equal "shared.gql", reference.location.path
    assert_equal ["Shared"], reference.fragment_chain
    assert_equal "A", reference.operation
    assert_equal "NEW", reference.node.name
  end

  def test_naming_rules_and_filename_conversion
    naming = Core::Naming
    rules = naming.validate(style: "PascalCase", suffix: "Query", forbidden_prefixes: ["Old"], allow_leading_underscore: true)
    assert naming.valid?("_HTTPRequestQuery", rules)
    refute naming.valid?("OldGetQuery", rules)
    assert_equal "GetUserQuery", naming.replacement("get_user", rules)
    assert_equal "http-request", naming.convert("HTTPRequest", "kebab-case")
    refute naming.valid?("FindUser", naming.validate(pattern: 'User'))
    assert_raises(Core::ConfigError) { naming.validate(unknown: "setting") }
  end

  private

  def document_set(documents)
    assert defined?(Core::Documents::DocumentSet), "Core should load the document set"
    Core::Documents::DocumentSet.new(documents)
  end

  def schema
    @schema ||= Core::SchemaLoader.load(Class.new(GraphQL::Schema).from_definition(<<~GRAPHQL))
      type Query { name(filter: Search): String id: ID }
      input Search { tags: [Tag!] }
      enum Tag { NEW OLD }
    GRAPHQL
  end
end
