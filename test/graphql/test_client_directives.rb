# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"

# The expected documents are those that removeDirectivesFromDocument of Apollo Client 4.3 makes.
class TestClientDirectives < Minitest::Test
  Core = GraphQL::LintCore
  SCHEMA = "type Query { user(id: ID): User } type User { name: String user: User }"

  def test_leaves_out_what_the_client_resolves
    {
      "{ a b @client { c } }" => "{ a }",
      "{ a @client }" => nil,
      "{ __typename a @client }" => "{ __typename }",
      "{ a { b @client } }" => "{ a { __typename } }",
      "{ a ... @client { b } ...F @client } fragment F on Q { c }" => "{ a }",
      "{ a @connection(key: \"k\") @skip(if: true) ... @nonreactive { b @client } ...F @unmask } fragment F on Q { c @nonreactive }" =>
        "{ a @skip(if: true) ... { __typename } ...F } fragment F on Q { c }",
      "{ a ...F } fragment F on Q { b @client }" => "{ a }",
      "{ ...F } fragment F on Q { __typename b @client }" => nil,
      "{ ...F b @client } fragment F on Q { __typename }" => "{ ...F } fragment F on Q { __typename }",
      "{ ...F } fragment F on Q { ...G } fragment G on Q { b @client }" => "{ ...F } fragment F on Q { __typename }",
      "{ ...F a @client } fragment F on Q { b { ...G } } fragment G on Q { c { ...F } }" =>
        "{ ...F } fragment F on Q { b { ...G } } fragment G on Q { c { ...F } }",
      "{ ...None ...F @client a { ...G } } fragment F on Q { ...G } fragment G on Q { b }" => "{ ...None a { ...G } } fragment G on Q { b }",
      "query($a: Int, $b: Int, $c: Int) { a(a: $a) b(a: $a, b: $b) @client }" => "query($a: Int, $c: Int) { a(a: $a) }",
      "query($a: Int) { ...F b @client } fragment F on Q { a(a: $a) }" => "query($a: Int) { ...F } fragment F on Q { a(a: $a) }",
      "fragment F on Q { a @client b }" => "fragment F on Q { b }",
      "fragment F on Q { a @client }" => nil
    }.each do |text, sent|
      document = Core::ClientDirectives.new(GraphQL.parse(text), Core::ClientDirectives::NAMES).document
      assert_equal [sent && GraphQL.parse(sent).to_query_string], [document&.to_query_string], text
    end
  end

  def test_validates_what_the_server_receives
    assert_empty errors("query Q($all: Boolean) { user { isSelected @client(always: true) name } local(all: $all) @client { any } }")
    assert_empty errors("{ local @client }")
    assert_empty errors("{ user { ...F } }", "fragment F on User { name isSelected @client }")
    assert_equal [["spec/fields-on-correct-type", 2, 1]], errors("{ local @client user {\nnone } }")
    assert_equal [["spec/no-unused-variables", 1, 1]], errors("query Q($a: ID) { user { name local @client } }")
    assert_equal [["spec/known-directives", 1, 15]], errors("{ user { name @cached } local @client }")
  end

  def test_a_schema_that_defines_the_directives_describes_the_client
    schema = "directive @client on FIELD\n#{SCHEMA}\nextend type Query { local: Int }"
    text = "{ local @client none @client user @connection(key: \"a\") { name } }"
    assert_equal [["spec/fields-on-correct-type", 1, 17]], errors(text, schema: schema)
  end

  private

  def errors(*texts, schema: SCHEMA)
    set = Core::DocumentSet.new(texts.each_with_index.to_h { |text, index| ["#{index}.graphql", text] })
    loaded = Core::SchemaLoader.load("-", stdin: StringIO.new(schema))
    Core::OperationValidator.new(loaded).validate(set).map { |item| [item.rule_id, *item.location.to_a[1, 2]] }
  end
end
