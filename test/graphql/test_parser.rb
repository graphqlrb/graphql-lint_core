# frozen_string_literal: true

require_relative "../test_helper"

class TestParser < Minitest::Test
  Core = GraphQL::LintCore

  def test_counts_characters_whatever_the_version_does
    text = "# あいう\n\n\"い\" type Query {\n  \"う\" a: Int\n  b(c: ID = \"え\", d: ID): Int }\ntype T { e: Int }\n"
    [Core::Parser.new(text, filename: "a.graphql").parse, Core::Parser.parse(text, filename: "a.graphql")].each do |document|
      query, type = document.definitions
      nodes = [query, query.fields.first.type, query.fields.last, *query.fields.last.arguments, type, *type.fields]
      assert_equal [[3, 1], [4, 10], [5, 3], [5, 5], [5, 18], [6, 1], [6, 10]], nodes.map(&:position)
      assert_equal ["い", "う", "a.graphql"], [query.description, query.fields.first.description, query.filename]
    end
  end

  def test_leaves_it_to_the_versions_that_count_right
    own = 0
    TracePoint.new(:call) { |call| own += 1 if call.self.is_a?(Core::Parser) && call.method_id == :initialize && call.path.include?("lint_core") }.enable do
      Core::Parser.parse("{ a }", filename: "a.graphql")
    end
    assert_equal Gem::Version.new(GraphQL::VERSION) < Gem::Version.new("2.6.12") ? 1 : 0, own
  end

  def test_counts_characters_up_to_a_syntax_error
    { "}" => [1, 1], "# あ\n{ a }\n \"い\" }" => [3, 6], "{ あ" => [1, 3], "{ a" => [1, 3] }.each do |text, place|
      error = assert_raises(GraphQL::ParseError, text) { Core::Parser.new(text, filename: "a.graphql").parse }
      assert_equal place, [error.line, error.col], text
    end
  end
end
