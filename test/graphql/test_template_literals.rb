# frozen_string_literal: true

require_relative "../test_helper"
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
      "const url = 'https://a.test/*'; gql`{ a }`" => "{ a }"
    }.each { |text, document| assert_equal [document], documents(text).map(&:strip), text }
  end

  def test_leaves_what_is_no_document
    ["`{ a }`", "sql`{ a }`", "mygql`{ a }`", "$gql`{ a }`", "client.gql`{ a }`", "gqlError `{ a }`", "gql``", "gql`${A}\n${B}`",
      "// gql`{ a }`", "/* gql`{ a }` */", "/**\n * gql`{ a }`\n */", "\"gql`{ a }`\"", "'\\'gql`{ a }`'", "gql`{ a }", ""].each do |text|
      assert_empty documents(text), text
    end
  end

  def test_ends_soon_for_a_template_without_an_end
    text = "gql`#{"${a} " * 5_000}"
    assert_empty Timeout.timeout(20) { documents(text) }
  end

  def test_keeps_the_place_of_every_character
    text = "const あ = 1;\r\nconst A = gql`{ é } ${B}\n# graphql`\nconst C = gql`{ c }`; // \"\n"
    masked, documents = Core::TemplateLiterals.extract(text)
    assert_equal "#{" " * 12}\r\n#{" " * 14}{ é }     \n# graphql \n#{" " * 14}{ c }#{" " * 7}\n", masked
    assert_equal ["\n#{" " * 14}{ é }     \n# graphql\n", "\n\n\n#{" " * 14}{ c }\n"], documents
  end

  def test_reads_each_template_of_a_file_as_a_document
    set = Core::DocumentSet.new({ "a.tsx" => <<~TS, "b.ts" => "export const b = 1", "c.graphql" => "query C { ...F }" })
      const A = gql`{ a }`;
      const Broken = gql`{ a(`;
      const あ = gql`{ b } ${F}`, S = gql`scalar S`;
      const F = gql`fragment F on Query { ...G }`;
    TS
    assert_equal %w[a.tsx c.graphql], set.sources.map(&:path)
    assert_equal %w[a.tsx c.graphql], set.documents.map(&:path)
    assert_equal ["<anonymous>@a.tsx#1", "<anonymous>@a.tsx#2", "C"], set.operations.map(&:display_name)
    assert_equal [[1, 15], [3, 15], [1, 1]], set.operations.map { |operation| operation.location.to_a[1, 2] }
    assert_equal [["core/syntax-error", 2], ["spec/executable-definitions", 3], ["spec/known-fragment-names", 4]],
      set.diagnostics.map { |item| [item.rule_id, item.location.line] }.sort
    assert_equal %w[C], set.operations_for(set.fragments.first)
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

  def documents(text) = Core::TemplateLiterals.extract(text).last
end
