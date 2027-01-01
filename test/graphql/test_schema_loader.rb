# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"
require "tmpdir"

class TestSchemaLoader < Minitest::Test
  Core = GraphQL::LintCore
  QUERY = "type Query { a: Int }\n"

  class Ruby < GraphQL::Schema
    class Query < GraphQL::Schema::Object
      field :a, Integer
    end
    query Query
  end

  def test_reads_each_kind_of_source
    in_directory("a.graphql" => QUERY, "b.graphql" => "scalar B", "sdl" => QUERY, "schema.json" => JSON.generate(Ruby.as_json)) do |directory|
      generated = "(generated:TestSchemaLoader::Ruby)"
      {
        "a.graphql" => [%w[a.graphql], :sdl, false],
        "*.graphql" => [%w[a.graphql b.graphql], :sdl, false],
        "sdl" => [%w[sdl], :sdl, false],
        "sdl:a.graphql" => [%w[a.graphql], :sdl, false],
        { sdl: "a.graphql" } => [%w[a.graphql], :sdl, false],
        ["b.graphql", { "sdl" => "*.graphql" }] => [%w[b.graphql a.graphql], :sdl, false],
        "-" => [%w[-], :stdin, false],
        Ruby => [[generated], :ruby, true],
        "ruby:TestSchemaLoader::Ruby" => [[generated], :ruby, true],
        { ruby: { class: "TestSchemaLoader::Ruby" } } => [[generated], :ruby, true],
        { "ruby" => { "class" => Ruby, "context" => { "a" => 1 } } } => [[generated], :ruby, true],
        "schema.json" => [["(generated:schema.json)"], :introspection, true],
        { introspection: "schema.json" } => [["(generated:schema.json)"], :introspection, true]
      }.each do |input, (paths, origin, generated)|
        loaded = load(input, base_dir: directory)
        assert_equal [paths, origin, generated, false], [loaded.sources.map(&:path), loaded.origin, loaded.generated?, loaded.fatal?], input.inspect
        assert_equal "Query.a", loaded.index.find("Query.a").coordinate
      end
    end
  end

  def test_rejects_other_sources
    one = "A schema requires SDL/git files or one Ruby, introspection, or stdin source."
    needed = "A schema source is required."
    not_a_schema = "Cannot load Ruby schema: Ruby schema must be a GraphQL::Schema subclass."
    git = "Git input must use git:<ref>:<path or glob>."
    in_directory("a.graphql" => QUERY, "folder.graphql/a" => "") do |directory|
      {
        [] => one, [Ruby, Ruby] => one, ["a.graphql", "-"] => one,
        nil => needed, "" => needed, 1 => needed, [""] => needed, GraphQL::Schema => needed,
        { sdl: "a.graphql", git: "b" } => "Invalid schema source #{{ sdl: "a.graphql", git: "b" }.inspect}.",
        { url: "a" } => "Invalid schema source #{{ url: "a" }.inspect}.",
        {} => "Invalid schema source {}.",
        { sdl: 1 } => "SDL path must be a string.", "sdl:" => "SDL path must be a string.",
        "none.graphql" => 'No SDL files match "none.graphql".',
        "folder.graphql" => 'No SDL files match "folder.graphql".',
        "other:a.graphql" => 'No SDL files match "other:a.graphql".',
        { ruby: GraphQL::Schema } => not_a_schema, { ruby: "String" } => not_a_schema, { ruby: 1 } => not_a_schema,
        "git:HEAD" => git, "git::a.graphql" => git, "git:HEAD:" => git, "git:-x:a.graphql" => git, { git: { ref: "HEAD" } } => git, { git: { ref: 1, path: "a" } } => git
      }.each do |input, message|
        loaded = load(input, base_dir: directory)
        assert_equal [[message, "core/input-error", :error, true]], loaded.diagnostics.map { |item| [item.message, item.rule_id, item.severity, item.fatal?] }, input.inspect
        assert_equal [true, [], nil], [loaded.fatal?, loaded.sources, loaded.schema]
      end
    end
  end

  def test_requires_files_for_a_ruby_schema
    name = "SchemaLoaderFixture"
    in_directory("schema.rb" => "class #{name} < GraphQL::Schema\n  query(Class.new(GraphQL::Schema::Object) { graphql_name 'Query'; field :b, 'Int' })\nend\n") do |directory|
      loaded = load({ ruby: { require: "schema.rb", class: name } }, base_dir: directory)
      assert_empty loaded.diagnostics.map(&:message)
      assert loaded.index.find("Query.b")
      assert_equal ["(generated:#{name})"], loaded.sources.map(&:path)
    end
  ensure
    Object.send(:remove_const, name) if Object.const_defined?(name)
  end

  def test_reads_files_of_a_revision
    in_directory("app/a.graphql" => "type Query { \"é\" a: Int }", "app/b.graphql" => "scalar B", "app/deep/c.graphql" => "scalar C") do |directory|
      git = ->(*args) { system("git", "-C", directory, "-c", "user.name=t", "-c", "user.email=t@example.com", *args, out: File::NULL, err: File::NULL, exception: true) }
      git.("init")
      git.("add", ".")
      git.("commit", "--no-gpg-sign", "-m", "a")
      File.write(File.join(directory, "app/a.graphql"), "changed")

      both = %w[app/a.graphql@HEAD app/b.graphql@HEAD]
      { "git:HEAD:app/*.graphql" => both, { git: { ref: "HEAD", path: "app/{a,b}.graphql" } } => both, { "git" => { "ref" => "HEAD", "path" => "app/a.*" } } => both.first(1) }.each do |input, paths|
        loaded = load(input, repository: directory)
        assert_equal [paths, :git, "é"], [loaded.sources.map(&:path), loaded.origin, loaded.index.find("Query.a").description]
      end
      assert_equal both, load("git:HEAD:app/*.graphql", base_dir: directory).sources.map(&:path)
      assert_equal ['No paths at "HEAD" match "a:b".'], load("git:HEAD:a:b", repository: directory).diagnostics.map(&:message)
    end
  end

  def test_the_message_of_git_is_text
    skip "Windows does not pass invalid UTF-8 to git" if Gem.win_platform?
    message = load("git:HEAD:a", repository: "/missing\xFF").diagnostics.fetch(0).message
    assert_predicate message, :valid_encoding?
    assert_match(/\AGit input failed: fatal: .*missing.*\S\z/, message)
  end

  def test_problems_of_a_file_have_a_place_in_it
    {
      "\xFF" => ["Invalid UTF-8 in -.", 1, 1],
      "type Query {\n  a: }" => ["Definition `a` requires a type.", 2, 3],
      "type Query { a: [[]] }" => ["Definition `a` requires a type.", 1, 14],
      "type Query { a(b: ): Int }" => ["Definition `b` requires a type.", 1, 16],
      "input I {\n  a: }" => ["Definition `a` requires a type.", 2, 3],
      "directive @d(a: ) on FIELD" => ["Definition `a` requires a type.", 1, 14]
    }.each do |text, expected|
      found = load("-", stdin: StringIO.new(text)).diagnostics
      assert_equal [["core/syntax-error", *expected]], found.map { |item| [item.rule_id, item.message, item.location.line, item.location.column] }, text
    end
  end

  def test_reports_a_schema_that_graphql_ruby_does_not_build
    loaded = load("-", stdin: StringIO.new("type Query { a: Missing }"), skip_checks: ["TS-03"])
    assert_equal ["core/skipped-schema-check", "core/schema-build-error"], loaded.diagnostics.map(&:rule_id)
    assert_match(/\ACannot build schema: .*Missing/, loaded.diagnostics.last.message)
    assert_equal [true, nil], [loaded.fatal?, loaded.schema]
  end

  def test_accepts_values_that_graphql_ruby_does_not_build
    loaded = load("-", stdin: StringIO.new(<<~GRAPHQL))
      directive @tag(a: [Int], b: Any, c: By) on ARGUMENT_DEFINITION | ENUM_VALUE
      directive @mark(a: [Int]) on SCALAR
      directive @other(d: [Int!]! = 1 @tag(a: 1)) on FIELD
      scalar Any @mark(a: null)
      enum Kind { A @tag(b: { x: 1 }) }
      input By { xs: [Int!]! = 1, ys: [Float] = [null], z: Int! }
      type Query { a(xs: [Int!]! = 1, by: By = { xs: 1, z: 1 } @tag(c: { z: 1 }), old: Int @deprecated): Int b(xs: [Int!]!): Int }
    GRAPHQL
    assert_empty loaded.diagnostics
    assert_equal "No longer supported", loaded.schema.query.fields["a"].arguments["old"].deprecation_reason
    messages = lambda do |text|
      set = Core::Documents::DocumentSet.new({ "a.graphql" => text })
      Core::OperationValidator.new(loaded).validate(set).map(&:message)
    end
    assert_empty messages.("query Q($xs: [Int!]) { a(xs: $xs, by: { z: 1 }) @other }")
    assert_equal ["Argument 'xs' on Field 'a' has an invalid value (null). Expected type '[Int!]!'.",
      "Argument 'z' on InputObject 'By' is required. Expected type Int!", "Field 'b' is missing required arguments: xs"].sort,
      messages.("{ a(xs: null) x: a(by: {}) b }").sort
  end

  def test_accepts_defaults_and_directives_that_contain_themselves
    ["input N { f: N = {} }", "directive @d(a: E) on ENUM_VALUE enum E { A @d(a: A) }"].each do |text|
      assert_empty load("-", stdin: StringIO.new("type Query { a: Int } #{text}")).diagnostics, text
    end
  end

  def test_builds_the_schema_from_its_definition_and_extensions
    types = "directive @a on SCHEMA directive @b on SCHEMA type Q { a: Int } type M { a: Int }"
    {
      "schema @a { query: Q }" => [%w[a], "Q", nil],
      "schema @a { query: Q } extend schema @b { mutation: M }" => [%w[a b], "Q", "M"],
      "extend schema @b { query: Q mutation: M }" => [%w[b], "Q", "M"]
    }.each do |sdl, expected|
      schema = load("-", stdin: StringIO.new("#{sdl} #{types}")).schema
      assert_equal expected, [schema.schema_directives.map(&:graphql_name), schema.query.graphql_name, schema.mutation&.graphql_name], sdl
    end
  end

  def test_builds_types_from_their_definitions_and_extensions
    sdl = <<~GRAPHQL
      directive @a on SCALAR | OBJECT
      scalar S
      extend scalar S @a
      interface I { a: ID }
      interface J { b: Int }
      extend interface I { c(d: Float): S }
      type Query implements I { a: ID u: U e(i: N): E }
      extend type Query implements J @a { b: Int }
      extend type Query { c(d: Float): S }
      type T { a: ID }
      union U = T
      extend union U = Query
      enum E { A }
      extend enum E { B }
      input N { a: ID }
      extend input N { b: Boolean }
    GRAPHQL
    loaded = load("-", stdin: StringIO.new(sdl))
    assert_empty loaded.diagnostics
    types = loaded.schema.types
    assert_equal [%w[a], %w[a]], %w[S Query].map { |name| types[name].directives.map(&:graphql_name) }
    assert_equal [%w[a c], %w[a b c e u]], %w[I Query].map { |name| types[name].fields.keys.sort }
    assert_equal %w[I J], types["Query"].interfaces.map(&:graphql_name).sort
    assert_equal %w[Query T], types["U"].possible_types.map(&:graphql_name).sort
    assert_equal [%w[A B], %w[a b]], [types["E"].values.keys, types["N"].arguments.keys]
  end

  def test_makes_no_suggestions_when_they_are_off
    message = -> do
      loaded = load("-")
      set = Core::DocumentSet.new({ "a.graphql" => "query Q { aa }" })
      Core::OperationValidator.new(loaded).validate(set).fetch(0).message
    end
    assert_match(/Did you mean/, message.())
    before = GraphQL::Schema.did_you_mean
    begin
      GraphQL::Schema.did_you_mean(nil)
      refute_match(/Did you mean/, message.())
    ensure
      GraphQL::Schema.did_you_mean(before)
    end
  end

  private

  def in_directory(files)
    Dir.mktmpdir do |directory|
      files.each do |path, text|
        FileUtils.mkdir_p(File.dirname(File.join(directory, path)))
        File.binwrite(File.join(directory, path), text)
      end
      yield directory
    end
  end

  def load(input, stdin: StringIO.new(QUERY), **options) = Core::SchemaLoader.load(input, stdin: stdin, **options)
end
