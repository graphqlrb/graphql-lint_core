# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"

class TestWalker < Minitest::Test
  Core = GraphQL::LintCore
  SCHEMA = <<~GRAPHQL
    directive @tag(size: Size) on FIELD | QUERY | FRAGMENT_SPREAD | FRAGMENT_DEFINITION | INLINE_FRAGMENT | VARIABLE_DEFINITION
    type Query { user(id: ID, filter: [[Filter]]!, size: Size = S): User node: Node }
    type Mutation { run: Boolean }
    interface Node { id: ID! }
    type User implements Node { id: ID! name(size: Size): String friend: User }
    input Filter { size: Size, sizes: [Size!], filter: Filter }
    enum Size { S M }
  GRAPHQL

  # A line has the kind of the node, its path, coordinate, type, the type around it, and the depth.
  def test_visits_each_part_of_a_document_with_its_types
    assert_visits "query Q($size: Size! = M @tag(size: S), $ids: [ID!]) @tag { me: user(size: $size) @tag(size: M) { name } }", <<~TEXT
      operation | query Q | Query | Query | Query | 0
      variable_definition | query Q > $size | Size | Size! | Query | 0
      directive | query Q > $size > @tag | @tag |  | Query | 0
      argument | query Q > $size > @tag > size | @tag(size:) | Size | Query | 0
      enum_literal | query Q > $size > @tag > size | Size.S | Size | Query | 0
      enum_literal | query Q > $size | Size.M | Size | Query | 0
      variable_definition | query Q > $ids | ID | [ID!] | Query | 0
      directive | query Q > @tag | @tag |  | Query | 0
      field | query Q > me | Query.user | User | Query | 1
      argument | query Q > me > size | Query.user(size:) | Size | Query | 1
      directive | query Q > me > @tag | @tag |  | Query | 1
      argument | query Q > me > @tag > size | @tag(size:) | Size | Query | 1
      enum_literal | query Q > me > @tag > size | Size.M | Size | Query | 1
      field | query Q > me > name | User.name | String | User | 2
    TEXT
  end

  def test_visits_the_values_in_lists_and_objects
    assert_visits "{ user(filter: [[{ size: S }, { sizes: [M], filter: { size: M } }], []]) { id } }", <<~TEXT
      operation | query <anonymous>@a.graphql#1 | Query | Query | Query | 0
      field | query <anonymous>@a.graphql#1 > user | Query.user | User | Query | 1
      argument | query <anonymous>@a.graphql#1 > user > filter | Query.user(filter:) | [[Filter]]! | Query | 1
      input_object | query <anonymous>@a.graphql#1 > user > filter > 0 > 0 | Filter | Filter | Query | 1
      input_object_field | query <anonymous>@a.graphql#1 > user > filter > 0 > 0 > size | Filter.size | Size | Query | 1
      enum_literal | query <anonymous>@a.graphql#1 > user > filter > 0 > 0 > size | Size.S | Size | Query | 1
      input_object | query <anonymous>@a.graphql#1 > user > filter > 0 > 1 | Filter | Filter | Query | 1
      input_object_field | query <anonymous>@a.graphql#1 > user > filter > 0 > 1 > sizes | Filter.sizes | [Size!] | Query | 1
      enum_literal | query <anonymous>@a.graphql#1 > user > filter > 0 > 1 > sizes > 0 | Size.M | Size | Query | 1
      input_object_field | query <anonymous>@a.graphql#1 > user > filter > 0 > 1 > filter | Filter.filter | Filter | Query | 1
      input_object | query <anonymous>@a.graphql#1 > user > filter > 0 > 1 > filter | Filter | Filter | Query | 1
      input_object_field | query <anonymous>@a.graphql#1 > user > filter > 0 > 1 > filter > size | Filter.size | Size | Query | 1
      enum_literal | query <anonymous>@a.graphql#1 > user > filter > 0 > 1 > filter > size | Size.M | Size | Query | 1
      field | query <anonymous>@a.graphql#1 > user > id | User.id | ID | User | 2
    TEXT

    assert_visits "query Q { user(filter: { size: S }) }", <<~TEXT
      operation | query Q | Query | Query | Query | 0
      field | query Q > user | Query.user | User | Query | 1
      argument | query Q > user > filter | Query.user(filter:) | [[Filter]]! | Query | 1
      input_object | query Q > user > filter > 0 > 0 | Filter | Filter | Query | 1
      input_object_field | query Q > user > filter > 0 > 0 > size | Filter.size | Size | Query | 1
      enum_literal | query Q > user > filter > 0 > 0 > size | Size.S | Size | Query | 1
    TEXT
  end

  def test_visits_unknown_names_without_a_type
    assert_visits "query Q { user(no: [{ a: S }]) @no(b: C) { no { name } } no }", <<~TEXT
      operation | query Q | Query | Query | Query | 0
      field | query Q > user | Query.user | User | Query | 1
      argument | query Q > user > no |  |  | Query | 1
      input_object | query Q > user > no > 0 |  |  | Query | 1
      input_object_field | query Q > user > no > 0 > a |  |  | Query | 1
      enum_literal | query Q > user > no > 0 > a |  |  | Query | 1
      directive | query Q > user > @no |  |  | Query | 1
      argument | query Q > user > @no > b |  |  | Query | 1
      enum_literal | query Q > user > @no > b |  |  | Query | 1
      field | query Q > user > no |  |  | User | 2
      field | query Q > user > no > name |  |  |  | 3
      field | query Q > no |  |  | Query | 1
    TEXT
    assert_visits "mutation M { run }", <<~TEXT
      operation | mutation M | Mutation | Mutation | Mutation | 0
      field | mutation M > run | Mutation.run | Boolean | Mutation | 1
    TEXT
    assert_visits "subscription S { run __typename }", <<~TEXT
      operation | subscription S |  |  |  | 0
      field | subscription S > run |  |  |  | 1
      field | subscription S > __typename |  |  |  | 1
    TEXT
  end

  def test_visits_introspection_fields
    assert_visits "query Q { __typename __schema { types { kind } } t: __type(name: \"A\") { __typename } user { __type __schema } }", <<~TEXT
      operation | query Q | Query | Query | Query | 0
      field | query Q > __typename |  | String | Query | 1
      field | query Q > __schema |  | __Schema | Query | 1
      field | query Q > __schema > types | __Schema.types | __Type | __Schema | 2
      field | query Q > __schema > types > kind | __Type.kind | __TypeKind | __Type | 3
      field | query Q > t |  | __Type | Query | 1
      argument | query Q > t > name |  |  | Query | 1
      field | query Q > t > __typename |  | String | __Type | 2
      field | query Q > user | Query.user | User | Query | 1
      field | query Q > user > __type |  |  | User | 2
      field | query Q > user > __schema |  |  | User | 2
    TEXT
    types = Core::TypedWalker.new(index, set("{ __typename __schema { a } }")).walk(@set.operations.first)
      .filter_map { |event, info| info.definition.type.to_s if event == :enter_field && info.definition }
    assert_equal %w[String! __Schema], types
  end

  def test_visits_fragments
    text = "query Q { node { ... on User @tag { friend { ...F @tag } } ... { id } } } fragment F on Node @tag { id ...F ...G ...None } fragment G on User { name }"
    assert_visits text, <<~TEXT
      operation | query Q | Query | Query | Query | 0
      field | query Q > node | Query.node | Node | Query | 1
      inline_fragment | query Q > node | User | User | Node | 1
      directive | query Q > node > @tag | @tag |  | User | 1
      field | query Q > node > friend | User.friend | User | User | 2
      fragment_spread | query Q > node > friend > ...F |  |  | User | 2
      directive | query Q > node > friend > ...F > @tag | @tag |  | User | 2
      inline_fragment | query Q > node |  | Node | Node | 1
      field | query Q > node > id | Node.id | ID | Node | 2
    TEXT
    assert_visits text, <<~TEXT, definition: "F"
      fragment_definition | fragment F | Node | Node | Node | 0
      directive | fragment F > @tag | @tag |  | Node | 0
      field | fragment F > id | Node.id | ID | Node | 1
      fragment_spread | fragment F > ...F |  |  | Node | 0
      fragment_spread | fragment F > ...G |  |  | Node | 0
      fragment_spread | fragment F > ...None |  |  | Node | 0
    TEXT
    assert_visits text, <<~TEXT, expand_fragments: true
      operation | query Q | Query | Query | Query | 0
      field | query Q > node | Query.node | Node | Query | 1
      inline_fragment | query Q > node | User | User | Node | 1
      directive | query Q > node > @tag | @tag |  | User | 1
      field | query Q > node > friend | User.friend | User | User | 2
      fragment_spread | query Q > node > friend > ...F |  |  | User | 2
      directive | query Q > node > friend > ...F > @tag | @tag |  | User | 2
      fragment_definition | query Q > node > friend > ...F | Node | Node | User | 2
      directive | query Q > node > friend > ...F > @tag | @tag |  | Node | 2
      field | query Q > node > friend > ...F > id | Node.id | ID | Node | 3
      fragment_spread | query Q > node > friend > ...F > ...F |  |  | Node | 2
      fragment_spread | query Q > node > friend > ...F > ...G |  |  | Node | 2
      fragment_definition | query Q > node > friend > ...F > ...G | User | User | Node | 2
      field | query Q > node > friend > ...F > ...G > name | User.name | String | User | 3
      fragment_spread | query Q > node > friend > ...F > ...None |  |  | Node | 2
      inline_fragment | query Q > node |  | Node | Node | 1
      field | query Q > node > id | Node.id | ID | Node | 2
    TEXT
    assert_visits text, <<~TEXT, definition: "F", expand_fragments: true
      fragment_definition | fragment F | Node | Node | Node | 0
      directive | fragment F > @tag | @tag |  | Node | 0
      field | fragment F > id | Node.id | ID | Node | 1
      fragment_spread | fragment F > ...F |  |  | Node | 0
      fragment_spread | fragment F > ...G |  |  | Node | 0
      fragment_definition | fragment F > ...G | User | User | Node | 0
      field | fragment F > ...G > name | User.name | String | User | 1
      fragment_spread | fragment F > ...None |  |  | Node | 0
    TEXT
  end

  def test_events_name_the_operations_and_fragments_around_them
    set("query A { a: node { ...F } } query B { ...G } fragment F on Node { id } fragment G on Query { node { ...F } } fragment H on Node { id }")
    around = ->(name, expand) do
      walk(name, expand_fragments: expand).select { |_, event| event.node.respond_to?(:name) && event.node.name == "id" }.map(&:last).uniq.map do |event|
        assert_equal event.document_definition.source.location(event.node), event.location
        [event.operations, event.operation, event.fragment_chain, event.document_definition.name, event.ancestors.map(&:name), event.response_key]
      end
    end
    assert_equal [[%w[A], "A", %w[F], "F", %w[node id], "id"]], around.("A", true)
    assert_equal [[%w[B], "B", %w[G F], "F", %w[node id], "id"]], around.("B", true)
    assert_equal [[%w[A B], nil, %w[F], "F", %w[id], "id"]], around.("F", false)
    assert_equal [[%w[A B], nil, %w[G F], "F", %w[node id], "id"]], around.("G", true)
    assert_equal [[[], nil, %w[H], "H", %w[id], "id"]], around.("H", true)

    alias_event = walk("A").map(&:last).find { |event| event.path.last == "a" }
    assert_equal ["a", "a.graphql", 1, 11], [alias_event.response_key, *alias_event.location.to_a.first(3)]
    assert_equal 14, alias_event.name_location.column
    assert_equal [%w[A], []], [alias_event.operations, alias_event.fragment_chain]
  end

  def test_walks_a_document_without_a_schema
    assert_visits "query Q($a: [Size] = S) { __typename user(filter: { size: S }, ids: [1]) @tag { id ... on User { name } } }", <<~TEXT, index: nil
      operation | query Q |  |  |  | 0
      variable_definition | query Q > $a |  | [Size] |  | 0
      enum_literal | query Q > $a > 0 |  |  |  | 0
      field | query Q > __typename |  |  |  | 1
      field | query Q > user |  |  |  | 1
      argument | query Q > user > filter |  |  |  | 1
      input_object | query Q > user > filter |  |  |  | 1
      input_object_field | query Q > user > filter > size |  |  |  | 1
      enum_literal | query Q > user > filter > size |  |  |  | 1
      argument | query Q > user > ids |  |  |  | 1
      directive | query Q > user > @tag |  |  |  | 1
      field | query Q > user > id |  |  |  | 2
      inline_fragment | query Q > user |  |  |  | 1
      field | query Q > user > name |  |  |  | 2
    TEXT
  end

  def test_usages_are_the_references_of_the_operations_and_of_unused_fragments
    set(<<~GRAPHQL)
      query Q($size: Size, $filter: Filter) { user(size: M, filter: [[{ size: S }]]) @tag(size: S) { ...F no } __typename }
      fragment F on Node { ... on User { id } }
      fragment Unused on User { name(size: M) ...Nested }
      fragment Nested on Node { id }
    GRAPHQL
    usage = Core::UsageIndex.new(index, @set)
    lines = usage.references.map do |reference|
      [reference.coordinate, reference.kind, reference.via, reference.return_type, reference.operation, reference.operation_definition&.name,
        reference.fragment_chain.join(">"), reference.path.last, reference.parent_type&.name, reference.definition.coordinate == reference.coordinate].join(" | ")
    end
    assert_equal <<~TEXT, lines.join("\n") + "\n"
      Size | type | variable_type |  | Q | Q |  | $size | Query | true
      Filter | type | variable_type |  | Q | Q |  | $filter | Query | true
      Query.user | field | selection | User | Q | Q |  | user | Query | true
      Query.user(size:) | argument | literal |  | Q | Q |  | size | Query | true
      Size.M | enum_value | literal |  | Q | Q |  | size | Query | true
      Query.user(filter:) | argument | literal |  | Q | Q |  | filter | Query | true
      Filter | type | literal |  | Q | Q |  | 0 | Query | true
      Filter.size | input_field | literal |  | Q | Q |  | size | Query | true
      Size.S | enum_value | literal |  | Q | Q |  | size | Query | true
      @tag | directive | selection |  | Q | Q |  | @tag | Query | true
      @tag(size:) | directive_argument | literal |  | Q | Q |  | size | Query | true
      Size.S | enum_value | literal |  | Q | Q |  | size | Query | true
      Node | type | type_condition |  | Q | Q | F | ...F | User | true
      User | type | type_condition |  | Q | Q | F | ...F | Node | true
      User.id | field | selection | ID | Q | Q | F | id | User | true
      User | type | type_condition |  |  |  | Unused | fragment Unused | User | true
      User.name | field | selection | String |  |  | Unused | name | User | true
      User.name(size:) | argument | literal |  |  |  | Unused | size | User | true
      Size.M | enum_value | literal |  |  |  | Unused | size | User | true
      Node | type | type_condition |  |  |  | Nested | fragment Nested | Node | true
      Node.id | field | selection | ID |  |  | Nested | id | Node | true
    TEXT
    assert_equal usage.references.select { |reference| reference.coordinate == "User" }, usage.for_coordinate("User")
    assert_equal [], usage.for_coordinate("Mutation")
    assert_equal ["a.graphql", 2, 36], usage.for_coordinate("User.id").first.location.to_a.first(3)
  end

  private

  def index = @index ||= Core::SchemaLoader.load("-", stdin: StringIO.new(SCHEMA)).index

  def set(text) = @set = Core::DocumentSet.new({ "a.graphql" => text })

  def walk(name, index: self.index, **options)
    definition = @set.documents.first.definitions.find { |candidate| name.nil? || candidate.name == name }
    Core::TypedWalker.new(index, @set).walk(definition, **options).to_a
  end

  def assert_visits(text, expected, definition: nil, **options)
    set(text)
    open = []
    lines = walk(definition, **options).filter_map do |name, event|
      action, kind = name.to_s.split("_", 2)
      if action == "leave"
        assert_equal open.pop, [kind, event]
        next
      end
      open << [kind, event]
      type = event.type.respond_to?(:name) ? event.type.name : event.type
      [kind, event.path.join(" > "), event.coordinate, type, event.parent_type&.name, event.depth].join(" | ")
    end
    assert_empty open
    assert_equal expected, lines.join("\n") + "\n"
  end
end
