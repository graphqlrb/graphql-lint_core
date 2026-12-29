# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"

# The expected documents are those that relay-compiler 21.0 makes, apart from the names of the fragments.
class TestRelayArguments < Minitest::Test
  Core = GraphQL::LintCore
  SCHEMA = <<~GRAPHQL
    type Query { user(id: ID): User users(first: Int, tags: [String], where: Where): [User] }
    input Where { a: String b: [Int] }
    type User { name(size: Int, format: String): String friend(id: ID): User }
  GRAPHQL

  def test_puts_the_arguments_in_the_place_of_the_variables
    {
      "query($n: Int) { ...F @arguments(size: $n) x { ...F } }
       fragment F on Q @argumentDefinitions(size: {type: \"Int\"}, format: {type: \"String\", defaultValue: \"f\"}) {
         a(size: $size, format: $format, id: $id) }" =>
        "query($n: Int) { ...F_1 x { ...F_2 } }
         fragment F_1 on Q { a(size: $n, format: \"f\", id: $id) } fragment F_2 on Q { a(format: \"f\", id: $id) }",
      "{ ...F } fragment F on Q @argumentDefinitions(tag: {type: \"String\"}, n: {type: \"Int\"}) {
         a(tags: [$tag, \"y\"], where: {a: $tag, b: [$n]}) }" =>
        "{ ...F_1 } fragment F_1 on Q { a(tags: [\"y\"], where: {b: []}) }",
      "{ ...F x { ...G @arguments(size: null) ...G @arguments(size: 3) } }
       fragment F on Q @argumentDefinitions(n: {type: \"Int\"}) { ...G @arguments(size: $n) }
       fragment G on Q @argumentDefinitions(size: {type: \"Int\", defaultValue: 9}) { a(size: $size) }" =>
        "{ ...F_1 x { ...G_2 ...G_3 } }
         fragment F_1 on Q { ...G_2 } fragment G_2 on Q { a(size: 9) } fragment G_3 on Q { a(size: 3) }",
      "{ ...F @arguments(on: false) } fragment F on Q @argumentDefinitions(on: {type: \"Boolean!\"}) { ... on Q @include(if: $on) { a @skip(if: $on) } }" =>
        "{ ...F_1 } fragment F_1 on Q { ... on Q @include(if: false) { a @skip(if: false) } }",
      "query($n: Int) { ...F } fragment F on Q @argumentDefinitions(size: {type: \"Int!\", provider: \"../a/Size.relayprovider\"}) { a(n: $n, size: $size) }" =>
        "query($n: Int, $__relay_internal__pv__Sizerelayprovider: Int!) { ...F_1 }
         fragment F_1 on Q { a(n: $n, size: $__relay_internal__pv__Sizerelayprovider) }",
      "{ ...F @arguments(n: 1) ...None } fragment F on Q @argumentDefinitions(n: {type: \"Int\"}) { a(n: $n) ...F @arguments(n: 2) }" =>
        "{ ...F_1 ...None } fragment F_1 on Q { a(n: 1) ...F_1 }",
      "{ ...F ...F_1 } fragment F_1 on Q { b } fragment F on Q @argumentDefinitions(n: 1) { a(n: $n) }" =>
        "{ ...F_1_ ...F_1 } fragment F_1_ on Q { a } fragment F_1 on Q { b }",
      "fragment F on Q @argumentDefinitions(n: {type: \"Int\"}) { a(n: $n) }" => "fragment F on Q { a(n: $n) }"
    }.each do |text, sent|
      assert_equal GraphQL.parse(sent).to_query_string, Core::RelayArguments.new(GraphQL.parse(text)).document.to_query_string, text
    end
  end

  def test_validates_what_relay_sends
    assert_empty errors(<<~JS)
      graphql`query aQuery($n: Int, $ids: [ID!]!) @relay_test_operation {
        user { __id ...a_user @arguments(size: $n) friend @required(action: LOG) { name @appendNode(connections: $ids) } } }`;
      graphql`fragment a_user on User @refetchable(queryName: "aRefetchQuery") @argumentDefinitions(size: {type: "Int"}) {
        name(size: $size) }`;
    JS
    assert_empty errors("graphql`{ user { ...a_id } }`; graphql`fragment a_id on User { __id }`")
  end

  def test_leaves_out_what_no_operation_asks_for
    text = <<~JS
      graphql`query aQuery($n: Int) { user { ...a_user @arguments(on: %s) friend(id: 1) { name @skip(if: true) } } }`;
      graphql`fragment a_user on User @argumentDefinitions(on: {type: "Boolean!"}) {
        name @skip(if: $on) none @include(if: $on) ... @include(if: $on) { name(size: $n) } }`;
    JS
    assert_empty errors(text.sub("%s", "false"))
    assert_equal ["Field 'none' doesn't exist on type 'User'"], errors(text.sub("%s", "true"))
  end

  def test_reports_the_names_and_places_of_the_app
    text = <<~JS
      graphql`{ user { ...a_user @arguments(size: "x") friend { ...a_user } } }`;
      graphql`fragment a_user on User @argumentDefinitions(size: {type: "Int"}) { name(size: $size) @typo none }`;
    JS
    found = errors(text, &:itself)
    assert_equal [["spec/value-literals-of-correct-type", 2], ["spec/fields-on-correct-type", 2], ["spec/known-directives", 2]].sort,
      found.map { |item| [item.rule_id, item.location.line] }.uniq.sort
    refute_match(/a_user_\d/, found.map(&:to_h).to_s)
  end

  def test_reports_a_conflict_between_two_sets_of_arguments
    text = <<~JS
      graphql`{ user { ...a_user @arguments(size: 1) ...a_user } }`;
      graphql`fragment a_user on User @argumentDefinitions(size: {type: "Int"}) { name(size: $size) }`;
    JS
    assert_equal ["spec/overlapping-fields-can-be-merged"], errors(text, &:rule_id)
  end

  def test_reports_an_error_once_for_all_sets_of_arguments
    text = <<~JS
      graphql`{ user { ...a_user @arguments(id: 1) } other: user { ...a_user @arguments(id: 2) } }`;
      graphql`fragment a_user on User @argumentDefinitions(id: {type: "ID"}) { friend(id: $id) { none } }`;
    JS
    set = Core::DocumentSet.new({ "a.js" => text })
    assert_equal ["Field 'none' doesn't exist on type 'User'"], validator(SCHEMA).validate_unit(set.units.first).map(&:message)
  end

  def test_the_fields_that_the_compiler_adds
    names = %w[User.id Query.node Query.node(id:) UserEdge.cursor Users.pageInfo PageInfo PageInfo.endCursor
      User.idea User.node_id PageInfoX User nodes id]
    added = ->(tag) { names.select { |name| Core::DocumentSet.new({ "a.js" => "#{tag}`{ a }`", "b.graphql" => "{ b }" }).adds?(name) } }
    assert_equal names.first(7), added.("graphql")
    assert_empty added.("gql")
    refute Core::DocumentSet.new({ "a.js" => "graphql`{ a }`" }).adds?(nil)
  end

  def test_other_clients_have_no_directives_of_relay
    query = "{ user { name @required(action: LOG) } }"
    assert_equal ["spec/known-directives"], errors("gql`#{query}`", &:rule_id)
    assert_equal ["spec/known-directives"], errors("graphql(`#{query}`)", &:rule_id)
    assert_empty errors("graphql `#{query}`")
    schema = "directive @required(action: Action) on FIELD enum Action { NONE } #{SCHEMA}"
    assert_equal ["spec/value-literals-of-correct-type"], errors("graphql`#{query}`", schema: schema, &:rule_id)
  end

  private

  def errors(text, schema: SCHEMA, &block)
    set = Core::DocumentSet.new({ "a.js" => text })
    validator(schema).validate(set).map(&(block || :message))
  end

  def validator(schema) = Core::OperationValidator.new(Core::SchemaLoader.load("-", stdin: StringIO.new(schema)))
end
