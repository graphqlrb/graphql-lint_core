# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"

class TestTypeSystem < Minitest::Test
  Core = GraphQL::LintCore

  # Each schema breaks one rule of the specification, next to parts that keep to it.
  INVALID = {
    "query Q { a } type Query { a: Int }" => { "TS-01" => [:executable_definition] },
    "directive @d on FIELD directive @d on FIELD type Query { a: Int }" => { "TS-02" => [:duplicate_definition] },
    "directive @d(a: Int, a: Int) on FIELD type Query { a: Int }" => { "TS-02" => [:duplicate_definition] },
    "type Query { a(b: Int, b: Int): Int }" => { "TS-02" => [:duplicate_definition] },
    "type Query { a: Int } extend type Query { a: Int }" => { "TS-02" => [:duplicate_definition] },
    "enum E { A B A } type Query { a: E }" => { "TS-02" => [:duplicate_definition] },
    "type Query { a: U } union U = Query | Query" => { "TS-07" => [:duplicate_definition] },
    "type Query { a: Int } extend interface Query { b: Int }" => { "TS-04" => [:invalid_extension] },
    "type Int { a: ID } type Query { a: ID }" => { "TS-15" => [:builtin_scalar] },
    "scalar ID @specifiedBy(url: \"https://a.test\") type Query { a: ID }" => { "TS-15" => [:builtin_scalar] },

    "schema { query: Query } schema { query: Query } type Query { a: Int }" =>
      { "TS-08" => %i[duplicate_schema duplicate_root] },
    "schema { query: Query } extend schema { query: Query } type Query { a: Int }" => { "TS-08" => [:duplicate_root] },
    "schema { query: Query mutation: Query } type Query { a: Int }" => { "TS-08" => [:shared_root_type] },
    "schema { query: Query mutation: M } type Query { a: Int } interface M { a: Int }" => { "TS-08" => [:invalid_root_type] },
    "schema { query: Query mutation: M } type Query { a: Int }" => { "TS-08" => [:invalid_root_type] },

    "type Query { a: T } type T" => { "TS-11" => [:empty_type] },
    "type Query { a(i: I): Int } input I" => { "TS-11" => [:empty_type] },
    "type Query { a: U } union U" => { "TS-07" => [:empty_union] },
    "type Query { a: U } union U = Query | Missing" => { "TS-03" => [:unknown_type] },
    "input I @oneOf { a: Int = 1 b: Int } type Query { a(i: I): Int }" => { "TS-12" => [:invalid_one_of_field] },
    "input I { a: Int! @deprecated b: Int @deprecated } type Query { a(i: I): Int }" =>
      { "TS-13" => [:deprecated_required_input] },
    "type Query { a(i: Query): Int }" => { "TS-06" => [:invalid_type_position] },
    "input I { a: Query } type Query { a(i: I): Int }" => { "TS-06" => [:invalid_type_position] },
    "input A { b: B! } input B { c: Int a: [A!]! b: B! } type Query { a(i: A): Int }" => { "TS-14" => [:cycle] },

    "type __T { a: Int } type Query { a: __T }" => { "TS-10" => [:reserved_name] },
    "type Query { a(__b: Int): Int }" => { "TS-10" => [:reserved_name] },
    "enum E { __A } type Query { a: E }" => { "TS-10" => [:reserved_name] },
    "directive @__d on FIELD type Query { a: Int }" => { "TS-10" => [:reserved_name] },

    "type Query implements Missing { a: Int }" => { "TS-03" => [:invalid_interface] },
    "type Query implements T { a: Int } type T { a: Int }" => { "TS-05" => [:invalid_interface] },
    "interface A { a: Int } interface B implements A { a: Int } type Query implements B { a: Int }" =>
      { "TS-05" => [:missing_ancestor] },
    "interface I { a: Int! } type Query implements I { a: Int }" => { "TS-05" => [:invalid_implementation] },
    "interface I { a: [Int] } type Query implements I { a: Int }" => { "TS-05" => [:invalid_implementation] },
    "interface I { a: Int } type Query implements I { a: [Int] }" => { "TS-05" => [:invalid_implementation] },
    "interface I { a: [Int!] } type Query implements I { a: [Int]! }" => { "TS-05" => [:invalid_implementation] },
    "interface I { a: I } type Query implements I { a: T } type T { a: Int }" => { "TS-05" => [:invalid_implementation] },
    "interface I { a(b: Int): Int } type Query implements I { a: Int }" => { "TS-05" => [:missing_interface_argument] },
    "interface I { a(b: Int): Int } type Query implements I { a(b: Int!): Int }" =>
      { "TS-05" => [:missing_interface_argument] },
    "interface I { a: Int } type Query implements I { a(b: Int!): Int }" => { "TS-05" => [:required_extra_argument] },

    "type Query { a: Int @missing }" => { "TS-09" => [:unknown_directive] },
    "directive @d on FIELD | FIELD type Query { a: Int }" => { "TS-09" => [:invalid_directive_locations] },
    "directive @d on FIELD | NOWHERE type Query { a: Int }" => { "TS-09" => [:invalid_directive_locations] },
    "directive @d on FIELD_DEFINITION type Query { a: Int @d @d }" => { "TS-09" => [:duplicate_application] },
    "directive @d(n: Int!) on FIELD_DEFINITION type Query { a: Int @d }" => { "TS-09" => [:missing_directive_argument] },
    "directive @d(n: Int) on FIELD_DEFINITION type Query { a: Int @d(m: 1) }" => { "TS-09" => [:invalid_directive_argument] },
    "directive @d(n: Int) on FIELD_DEFINITION type Query { a: Int @d(n: 1, n: 1) }" => { "TS-09" => [:duplicate_definition] }
  }.freeze

  def test_reports_each_violation_and_nothing_else
    INVALID.each do |sdl, expected|
      diagnostics = load(sdl).diagnostics
      refute_includes diagnostics.map(&:location), nil, sdl
      found = diagnostics.group_by { |item| item.data[:check] }
      assert_equal expected, found.transform_values { |items| items.map { |item| item.message_key.to_sym } }, sdl
    end
  end

  def test_reports_directives_in_a_wrong_place_of_the_schema
    {
      "SCHEMA" => "schema @d { query: Query } type Query { a: Int }",
      "SCALAR" => "scalar S @d type Query { a: S }",
      "OBJECT" => "type Query @d { a: Int }",
      "FIELD_DEFINITION" => "type Query { a: Int @d }",
      "ARGUMENT_DEFINITION" => "type Query { a(b: Int @d): Int }",
      "INTERFACE" => "interface I @d { a: Int } type Query { a: I }",
      "UNION" => "union U @d = Query type Query { a: U }",
      "ENUM" => "enum E @d { A } type Query { a: E }",
      "ENUM_VALUE" => "enum E { A @d } type Query { a: E }",
      "INPUT_OBJECT" => "input I @d { a: Int } type Query { a(i: I): Int }",
      "INPUT_FIELD_DEFINITION" => "input I { a: Int @d } type Query { a(i: I): Int }"
    }.each do |location, sdl|
      assert_empty load("directive @d on #{location} #{sdl}").diagnostics, location
      assert_equal ["Directive `@d` cannot be applied at #{location}."],
        load("directive @d on FIELD #{sdl}").diagnostics.map(&:message), location
    end
  end

  def test_a_violation_has_the_place_of_the_member_that_is_wrong
    {
      "interface I { a: Int }\ntype Query implements I { b: Int }" => [["Query", 2, 1]],
      "interface I { a: Int }\ntype Query implements I {\na: ID }" => [["Query", 3, 1]],
      "type Query implements B & A { a: Int }\ninterface A implements B { a: Int }\ninterface B implements A { a: Int }" => [["A", 2, 1], ["B", 3, 1], ["A", 2, 1]]
    }.each do |sdl, expected|
      found = load(sdl).diagnostics.map { |item| [item.coordinate, item.location.line, item.location.column] }
      assert_equal expected, found, sdl
    end
  end

  def test_checks_default_values_against_their_types
    types = "enum E { A } input I { a: Int! b: E = A c: [Int] } input One @oneOf { a: Int b: Int } scalar Any"
    {
      "Int" => [%w[1 null -2147483648 2147483647], %w[1.5 2147483648 -2147483649 true "1"]],
      "Int!" => [%w[1], %w[null]],
      "Float" => [%w[1 1.5], %w["1.5" A]],
      "String" => [%w["a"], %w[1 A]],
      "Boolean" => [%w[true false], %w[1 "true"]],
      "ID" => [%w["a" 1], %w[1.5 true]],
      "E" => [%w[A], %w[B "A"]],
      "Any" => [%w[A 1 {a:1}], []],
      "[Int!]" => [%w[1 [1,2] [] null], %w[[1,null] ["a"] "a"]],
      "[Int]!" => [%w[1 [null]], %w[null ["a"]]],
      "[[Int]]" => [%w[[[1],null]], %w[[["a"]]]],
      "I" => [%w[{a:1} {a:1,b:null,c:[2]}], %w[{} {a:null} {a:1,b:B} {a:1,d:1} {a:1,a:1} 1]],
      "One" => [%w[{a:1}], %w[{} {a:null} {a:1,b:1} {a:"1"}]]
    }.each do |type, (valid, invalid)|
      check = ->(value) { load("#{types} type Query { a(b: #{type} = #{value}): Int }").diagnostics.map(&:message_key) }
      valid.each { |value| assert_empty check.(value), "#{type} = #{value}" }
      invalid.each { |value| assert_equal ["invalid_default"], check.(value), "#{type} = #{value}" }
    end
  end

  def test_accepts_everything_the_specification_allows
    loaded = load(<<~GRAPHQL)
      directive @tag(name: String!, note: String) repeatable on FIELD_DEFINITION | OBJECT
      schema { query: Query }
      extend schema { mutation: Mutation }
      type Mutation { run: Boolean }

      interface Node { id: ID }
      interface Named implements Node { id: ID! name(short: Boolean): String owner: Node related: [Node]! grid: [[Int]] any: Any }
      type User implements Named & Node @tag(name: "a") {
        id: ID!
        name(short: Boolean, length: Int = 3, prefix: String): String!
        owner: User!
        related: [User!]!
        grid: [[Int!]]!
        any: Query
      }
      union Any = User | Query
      type Query { node: Node a: Int @tag(name: "a") @tag(name: "b", note: null) }
      extend type Query { b(filter: Filter): Any }

      input Filter { and: [Filter!] not: Filter from: Point! to: Point! }
      input Point { filters: [Filter!]! }
    GRAPHQL
    assert_empty loaded.diagnostics.map(&:message)
  end

  def test_a_skipped_check_leaves_a_warning_and_the_other_checks
    sdl = "interface I { a: Int } type Query implements I { a(b: Int!): Int }"
    loaded = load(sdl, skip_checks: ["TS-05"])
    refute loaded.fatal?
    assert_equal ["core/skipped-schema-check"], loaded.diagnostics.map(&:rule_id)
    assert load(sdl, skip_checks: ["TS-14"]).fatal?
    assert_includes load(sdl, skip_checks: ["TS-99"]).fatal_diagnostics.map(&:message), "Unknown schema checks: TS-99."
  end

  def test_the_checks_go_from_1_to_16
    checks = (1..16).map { |number| format("TS-%02d", number) }
    refute load("type Query { a: Int }", skip_checks: checks).fatal?
    assert_equal ["Unknown schema checks: TS-00, TS-17."],
      load("type Query { a: Int }", skip_checks: ["TS-00", *checks, "TS-17"]).fatal_diagnostics.map(&:message)
  end

  private

  def load(sdl, **options) = Core::SchemaLoader.load("-", stdin: StringIO.new(sdl), **options)
end
