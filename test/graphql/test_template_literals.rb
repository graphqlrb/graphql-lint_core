# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"
require "timeout"
require "tmpdir"

class TestTemplateLiterals < Minitest::Test
  Core = GraphQL::LintCore

  def test_finds_the_documents_of_each_way_to_mark_them
    {
      "gql`{ a }`" => "{ a }",
      "graphql `{ a }`" => "{ a }",
      "graphql(`{ a }`)" => "{ a }",
      "gql(\n  /* GraphQL */ `{ a }`)" => "{ a }",
      "const a = /* GraphQL */ `{ a }`" => "{ a }",
      "const a = /*GraphQL*/`{ a }`" => "{ a }",
      "gql`{ a } ${B} ${c({ d: `e` })}`" => "{ a }",
      "gql`{ a(b: \"\\`\") }`" => "{ a(b: \"\\`\") }",
      "<p>Don't</p>; gql`{ a }`" => "{ a }",
      "const url = 'https://a.test/*'; gql`{ a }`" => "{ a }",
      "x = /[/`]\\//; gql`{ a }`" => "{ a }",
      "a = b / c; gql`{ a }`; d / e" => "{ a }",
      "<a>:/ </a>; gql`{ a }`" => "{ a }",
      "/*#__PURE__*/gql`{ a }`" => "{ a }"
    }.each { |text, document| assert_equal [document], documents(text).map(&:strip), text }
  end

  def test_leaves_what_is_no_document
    ["`{ a }`", "sql`{ a }`", "mygql`{ a }`", "$gql`{ a }`", "client.gql`{ a }`", "`${URL}/graphql`; a = \"`\"", "gqlError `{ a }`", "gql``", "gql`${A}\n${B}`",
      "// gql`{ a }`", "/* gql`{ a }` */", "/**\n * gql`{ a }`\n */", "\"gql`{ a }`\"", "'\\'gql`{ a }`'", "gql`{ a }",
      "s.matchAll(/gql`([\\s\\S]*?)`/g)", "a = /b[/]c = gql`(d)`;/g", "a = b ? /gql`c`/ : 1", ""].each do |text|
      assert_empty documents(text), text
    end
  end

  def test_ends_soon_for_a_template_without_an_end
    text = "gql`#{"${a} " * 5_000}"
    assert_empty Timeout.timeout(20) { documents(text) }
  end

  def test_keeps_the_place_of_every_character
    text = "const あ = 1;\r\nconst A = gql`{ é } ${B}\n# graphql`\nconst C = gql`{ c }`; // \"\n"
    masked, templates = Core::TemplateLiterals.extract(text)
    assert_equal "#{" " * 12}\r\n#{" " * 14}{ é }     \n# graphql \n#{" " * 14}{ c }#{" " * 7}\n", masked
    assert_equal ["\n#{" " * 14}{ é }     \n# graphql\n", "\n\n\n#{" " * 14}{ c }\n"], templates.map(&:padded)
  end

  def test_reads_each_template_of_a_file_as_a_document
    set = Core::DocumentSet.new({ "a.tsx" => <<~TS, "b.ts" => "export const b = 1", "c.graphql" => "query C { ...F }" })
      const A = gql`{ a }`;
      const Broken = gql`{ a(`;
      const あ = gql`{ b } ${F}`, S = gql`{ c } scalar S`;
      const F = gql`fragment F on Query { ...G }`;
    TS
    assert_equal %w[a.tsx c.graphql], set.sources.map(&:path)
    assert_equal %w[a.tsx c.graphql], set.documents.map(&:path)
    assert_equal ["<anonymous>@a.tsx#1", "<anonymous>@a.tsx#2", "<anonymous>@a.tsx#3", "C"], set.operations.map(&:display_name)
    assert_equal [[1, 15], [3, 15], [3, 36], [1, 1]], set.operations.map { |operation| operation.location.to_a[1, 2] }
    assert_equal [["core/syntax-error", 2], ["spec/executable-definitions", 3], ["spec/known-fragment-names", 4]],
      set.diagnostics.map { |item| [item.rule_id, item.location.line] }.sort
    assert_equal %w[C], set.operations_for(set.fragments.first)
  end

  def test_a_template_with_an_expression_for_a_part_of_a_definition_is_not_checked
    outcome = ->(text) { Core::DocumentSet.new({ "a.js" => "gql`#{text}`" }).diagnostics.map { |item| [item.rule_id, item.severity, item.location.column] } }
    unchecked = [["core/limited-input", :info, 6]]
    ["{ ${A}(b: 1) }", "{ a(b: [${A}!]) }", "{ a { b } ...${A} }", "{ a { b } ${A}(c: 1) }", "fragment ${A} on Query { a }",
      "{ ${A}(b: 1) # }\n }"].each { |text| assert_equal unchecked, outcome.(" #{text}"), text }
    ["{ a( } ${A}", "${A} { a( }", "{ a { b } ${A} ${B}", "query A { a } ${A}${B} # ${C}\n query { b(: 1) } ${D}"].each do |text|
      assert_equal [["core/syntax-error", :error]], outcome.(text).map { |item| item.first(2) }, text
    end
    assert_empty outcome.("query Get${A}($a: Int) { a }")
    assert_empty outcome.("query A { a } ${A}${B} # ${C}\n ${D} query B { b { c } ${E} }")
  end

  def test_an_expression_in_a_template_may_use_the_variables
    loaded = Core::SchemaLoader.load("-", stdin: StringIO.new("type Query { a: Int }"))
    unused = lambda do |text|
      set = Core::DocumentSet.new({ "a.js" => text, "b.js" => "gql`fragment F on Query { a ${G} }`" })
      Core::OperationValidator.new(loaded).validate(set).map(&:rule_id)
    end
    query = "query Q($b: Int) { a } ${F}"
    assert_equal ["spec/no-unused-variables"], unused.("gql`#{query}`")
    assert_empty unused.("gql`#{query.sub("a }", "a ${B} }")}`")
    assert_empty unused.("gql`#{query.sub("a }", "...F }")}`")
  end

  def test_code_that_reads_a_fragment_from_a_cache_uses_it
    used = ->(code) { Core::DocumentSet.new({ "a.ts" => "const F = gql`fragment F on Query { a }`; #{code}" }).then { |set| set.candidate?(set.fragments.first) } }
    assert_equal [true, true, false, false], ["client.readFragment({ fragment: F })", "cache.writeFragment({ fragment: F })", "useFragment(F)", ""].map(&used)
  end

  def test_a_template_with_only_type_definitions_is_a_schema
    set = Core::DocumentSet.new({ "server.ts" => "gql`type Query { a: Int } extend type User { b: Int }`; gql`{ a } scalar S`", "a.gql" => "scalar S" })
    assert_equal [["spec/executable-definitions", "a.gql", 1], ["spec/executable-definitions", "server.ts", 1]],
      set.diagnostics.map { |item| [item.rule_id, *item.location.to_a.first(2)] }
    assert_equal 1, set.operations.size
  end

  def test_parses_the_templates_of_a_file_at_once
    parses = ->(text) do
      count = 0
      TracePoint.new(:call) { |call| count += 1 if call.self.equal?(Core::Parser) && call.method_id == :parse }.enable { Core::DocumentSet.new({ "a.ts" => text }) }
      count
    end
    assert_equal [1, 1, 3], [parses.("gql`{ a }`"), parses.("gql`{ a }`;\n gql` # あ\n\n , query B { b } { c }`; gql`  fragment F on Q { a }`"), parses.("gql`{ a }`; gql`{ b`")]
  end

  # Read together, these templates would make other documents than each one makes alone.
  def test_no_template_ends_in_the_next_one
    {
      "gql`query A`;\ngql`{ a } query B { b }`" => [["<anonymous>@a.ts#1", 2, 5], ["B", 2, 11]],
      "gql`{ a { b`; gql`c } } query B { b }`" => [],
      "gql`{ a { b }`;\ngql`c }\nquery B { b }`" => [],
      "gql`{ a }`; gql`# note`; gql`{ b }`" => [["<anonymous>@a.ts#1", 1, 5], ["<anonymous>@a.ts#2", 1, 30]],
      "gql`{ a }`; gql`\n # あ\n , query B { b } fragment F on Q { a }`; gql`type T { a: Int }`; gql`{ d } # é`; gql`{ c }`" =>
        [["<anonymous>@a.ts#1", 1, 5], ["B", 3, 4], ["<anonymous>@a.ts#3", 3, 70], ["<anonymous>@a.ts#4", 3, 86]]
    }.each do |text, operations|
      set = Core::DocumentSet.new({ "a.ts" => text })
      assert_equal operations, set.operations.map { |item| [item.display_name, *item.location.to_a[1, 2]] }, text
    end
  end

  def test_anonymous_operations_of_one_template_are_not_alone
    set = Core::DocumentSet.new({ "a.js" => "gql`{ a }`; gql`{ b } query Q { c }`" })
    assert_equal [["spec/lone-anonymous-operation", ["<anonymous>@a.js#2"]]], set.diagnostics.map { |item| [item.rule_id, item.operations] }
  end

  def test_a_file_that_is_not_text_is_a_problem_of_that_file
    set = Core::DocumentSet.new({ "a.ts" => "\xFF", "b.vue" => "<script>gql`{ a }`</script>" })
    assert_equal ["Invalid UTF-8 in a.ts."], set.diagnostics.map(&:message)
    assert_equal ["b.vue"], set.operations.map(&:path)
  end

  def test_files_are_found_by_their_extension
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        names = %w[a.cjs a.cts a.gql a.graphql a.js a.jsx a.mjs a.mts a.svelte a.ts a.tsx a.vue]
        (names + %w[a.json a.rb]).each { |name| File.write(name, "gql`{ a }`") }
        found = []
        Core::Documents::FileSource.new(include: "*").each_document { |path, _| found << path }
        assert_equal names, found
      end
    end
  end

  private

  def documents(text) = Core::TemplateLiterals.extract(text).last.map(&:text)
end
