# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"

class TestRule < Minitest::Test
  Core = GraphQL::LintCore

  class Parent < Core::Rule
    id "parent"
    category "style"
    default_severity :error
    description "A parent."
    docs_url "https://example.com/parent"
    requires_schema
    option :max, type: :integer, default: 3, description: "A limit.", since: "1.0"
    option "names", type: :string_list
    message :bad, "%{coordinate} is bad."
    message "worse", "Worse."
    suggestion :bad, "Remove %{coordinate}."
  end

  class Child < Parent
    id "child"
    requires_schema false
    option :max, type: :enum, default: "a", values: %w[a b]
    message :worse, "Much worse: %{count} of %{total} %{Name_1} %{unknown} %(count)."
    suggestion :worse, "Count to %{count}."
    fingerprint_keys :count, [:total]
  end

  class Plain < Core::Rule; end

  class Typed < Core::Rule
    id "typed"
    option :anything, type: :any
    option :text, type: :string, default: "a"
    option :pattern, type: :regexp
    option :count, type: :integer
    option :flag, type: :boolean
    option :choice, type: :enum, values: %i[one two]
    option :overdue, type: :enum, values: %w[error off]
    option :words, type: :string_list
    option :globs, type: :glob_list
    option :coordinates, type: :coordinate_patterns
    option :list, type: :array
    option :limits, type: :hash, default: { query: 1, nested: { a: 1, b: 2 } }
    option :table, type: :hash, default: {}, schema: { "name" => :string, max: { type: :integer, nullable: true }, deep: { type: :hash, schema: { flag: :boolean } } }
    option :optional, type: :string, default: "b", nullable: true
  end

  def test_a_rule_inherits_what_it_does_not_declare
    attributes = ->(rule) { %i[id category default_severity description docs_url requires_schema? fingerprint_keys].map { |name| rule.public_send(name) } }
    assert_equal ["parent", "style", :error, "A parent.", "https://example.com/parent", true, []], attributes.call(Parent)
    assert_equal ["child", "style", :error, "A parent.", "https://example.com/parent", false, %i[count total]], attributes.call(Child)
    assert_equal [nil, nil, nil, nil, nil, false, []], attributes.call(Plain)
    late = Class.new(Parent) { id "late" }
    assert_equal ["late", "style", :error, "A parent.", "https://example.com/parent", true, []], attributes.call(late)
    assert_equal %i[count total], Class.new(Child).fingerprint_keys

    max = { type: :integer, default: 3, values: nil, description: "A limit.", since: "1.0" }
    names = { type: :string_list, default: nil, values: nil, description: nil }
    assert_equal({ max: max, names: names }, Parent.options)
    assert_equal({ max: { type: :enum, default: "a", values: %w[a b], description: nil }, names: names }, Child.options)
    assert_equal({ "bad" => "%{coordinate} is bad.", "worse" => "Worse." }, Parent.messages)
    assert_equal ["%{coordinate} is bad.", true], [Child.messages["bad"], Child.messages["worse"].start_with?("Much worse")]
    assert_equal %w[bad worse], Child.suggestions.keys
    assert_equal %w[bad], Parent.suggestions.keys
    assert_equal [{}, {}, {}], [Plain.options, Plain.messages, Plain.suggestions]
  end

  def test_options_without_a_value_keep_their_defaults
    expected = {
      anything: nil, text: "a", pattern: nil, count: nil, flag: nil, choice: nil, overdue: nil, words: nil, globs: nil, coordinates: nil, list: nil,
      table: {}, optional: "b"
    }
    assert_equal expected.merge(limits: { "query" => 1, "nested" => { "a" => 1, "b" => 2 } }), Typed.resolve_options({})
    assert_equal({ max: 3, names: nil }, Parent.resolve_options({}))
  end

  def test_accepts_values_of_the_declared_type
    {
      anything: [1, nil, "a"], text: [""], count: [0, -1], flag: [true, false], choice: %w[one two], words: [[], ["a"]], globs: [["*.a"]],
      list: [[], [1, nil]], optional: ["c", nil], table: [{}, { "name" => "a", "max" => nil }, { "max" => 1, "deep" => { "flag" => true } }]
    }.each do |name, values|
      values.each { |value| assert_equal [value], [Typed.resolve_options(name => value).fetch(name)], name.to_s }
    end
    assert_equal({ "query" => 5, "nested" => { "a" => 1, "b" => 3 }, "mutation" => 1 },
      Typed.resolve_options(limits: { query: 5, nested: { b: 3 }, mutation: 1 }).fetch(:limits))

    assert_equal "off", Typed.resolve_options(overdue: false).fetch(:overdue)
    pattern = Typed.resolve_options("pattern" => "a+b").fetch(:pattern)
    assert_equal [/a+b/, 1.0], [pattern, pattern.timeout]
    coordinates = Typed.resolve_options("coordinates" => ["Query.*", "User"]).fetch(:coordinates)
    assert_equal [true, true, false], ["Query.a", "User", "User.a"].map { |coordinate| coordinates.match?(coordinate) }
    refute Typed.resolve_options("coordinates" => []).fetch(:coordinates).match?("User")
  end

  def test_names_the_option_with_a_wrong_value
    {
      { text: nil } => "text must be string.",
      { text: 1 } => "text must be string.",
      { pattern: 1 } => "pattern must be regexp.",
      { count: 1.5 } => "count must be integer.",
      { flag: "true" } => "flag must be boolean.",
      { choice: "three" } => "choice must be enum.",
      { choice: false } => "choice must be enum.",
      { overdue: true } => "overdue must be enum.",
      { words: "a" } => "words must be string_list.",
      { words: ["a", 1] } => "words must be string_list.",
      { globs: [1] } => "globs must be glob_list.",
      { coordinates: "a" } => "coordinates must be coordinate_patterns.",
      { list: {} } => "list must be array.",
      { limits: [] } => "limits must be hash.",
      { table: { name: 1 } } => "table.name must be string.",
      { table: { max: "1" } } => "table.max must be integer.",
      { table: { deep: { flag: 1 } } } => "table.deep.flag must be boolean."
    }.each do |options, message|
      assert_equal "rules.typed.options.#{message}", assert_raises(Core::InputError, options.inspect) { Typed.resolve_options(options) }.message
    end
    {
      { txt: "a" } => 'Unknown setting rules.typed.options.txt. Did you mean "text"?',
      { table: { nam: "a" } } => 'Unknown setting rules.typed.options.table.nam. Did you mean "name"?'
    }.each do |options, message|
      assert_equal message, assert_raises(Core::InputError) { Typed.resolve_options(options) }.message
    end
    assert_match(/\Arules\.typed\.options\.pattern: .*\(/, assert_raises(Core::InputError) { Typed.resolve_options(pattern: "(") }.message)
  end

  def test_a_report_fills_the_texts_with_its_values
    place = Core::Location.new(path: "a.graphql", line: 1, column: 2)
    reports = reports(Child) do |rule|
      rule.report(place, :bad, coordinate: "Query.a")
      rule.report(place, :worse, count: 1, total: nil, Name_1: "names", data: { count: 1, total: 2 }, subject: { kind: "x" })
      rule.report(place, "bad", coordinate: "Query.a", severity: :info, suggestion: "Rename %{coordinate} to %{name}.", name: "b", related: [place])
      rule.report(place, :undeclared)
    end
    assert_equal ["Query.a is bad.", "Much worse: 1 of  names %{unknown} %(count).", "Query.a is bad.", "undeclared"], reports.map(&:message)
    assert_equal ["Remove Query.a.", "Count to 1.", "Rename Query.a to b.", nil], reports.map(&:suggestion)
    assert_equal ["Query.a", nil, "Query.a", nil], reports.map(&:coordinate)
    assert_equal %i[error error info error], reports.map(&:severity)
    assert_equal %w[bad worse bad undeclared], reports.map(&:message_key)
    assert_equal [["child"], [place], [[]], [[], [place]]],
      [reports.map(&:rule_id).uniq, reports.map(&:location).uniq, reports.map(&:operations).uniq, reports.map(&:related).uniq]
    assert_equal [{}, { count: 1, total: 2 }, nil, { kind: "x" }], [reports[0].data, reports[1].data, reports[0].subject, reports[1].subject]
  end

  def test_the_configured_severity_comes_before_the_one_of_the_rule
    place = Core::Location.new(path: "a.graphql")
    severity = ->(rule, **options) { reports(rule, **options) { |instance| instance.report(place, :bad) }.first.severity }
    assert_equal %i[error warning warning info], [severity.(Parent), severity.(Parent, severity: "warning"), severity.(Plain), severity.(Plain, severity: :info)]
  end

  def test_fingerprints_differ_by_the_declared_keys_and_the_path
    place = Core::Location.new(path: "a.graphql", line: 1, column: 2)
    prints = ->(rule, *data) { reports(rule) { |instance| data.each { |values| instance.report(place, :bad, data: values) } }.map(&:fingerprint).uniq.size }
    assert_equal [2, 1], [prints.(Child, { count: 1 }, { count: 2 }), prints.(Parent, { count: 1 }, { count: 2 })]

    target = Struct.new(:location, :path)
    paths = reports(Parent) { |rule| [["a"], ["a"], ["b"]].each { |path| rule.report(target.new(place, path), :bad) } }
    assert_equal [2, place], [paths.map(&:fingerprint).uniq.size, paths.first.location]
  end

  def test_a_report_points_at_the_requested_part_of_a_member
    loaded = Core::SchemaLoader.load("-", stdin: StringIO.new(<<~GRAPHQL))
      type Query {
        "The size."
        size: Int
        old(limit: Int): Int @deprecated
      }
    GRAPHQL
    field, old = %w[Query.size Query.old].map { |coordinate| loaded.index.find(coordinate) }
    other = Core::Location.new(path: "other.graphql", line: 9)
    positions = ->(member, *locations) do
      reports(Parent) { |rule| locations.each { |location| rule.report(member, :bad, location: location) } }.map { |report| report.location&.to_a&.first(3) }
    end
    assert_equal [["-", 3, 3], ["-", 2, 3], ["-", 3, 3], nil, ["other.graphql", 9, nil]], positions.(field, :start, :description, :name, :deprecation, other)
    assert_equal [["-", 4, 24], ["-", 4, 3], ["-", 4, 3]], positions.(old, :deprecation, :start, :description)
    assert_equal [["other.graphql", 9, nil], ["other.graphql", 9, nil], nil], positions.(other, :start, :name, :deprecation)
    assert_equal [nil, nil, nil], positions.(Object.new, :start, :name, :description)

    reports = reports(Parent) do |rule|
      rule.report(field, :bad)
      rule.report(field, :bad, coordinate: "Query")
    end
    assert_equal [["Query.size is bad.", "Query.size"], ["Query is bad.", "Query"]], reports.map { |report| [report.message, report.coordinate] }
  end

  def test_a_report_on_a_node_of_a_document_names_its_operations
    set = Core::DocumentSet.new({ "a.graphql" => "query Get { a: b ...F } query List { ...F } fragment F on Query { c }" })
    reports = reports(Parent) do |rule|
      set.documents.first.definitions.each do |definition|
        Core::TypedWalker.new(nil, set).walk(definition) { |event, info| rule.report(info, event, location: :name) if event == :enter_field }
      end
      rule.report(set.documents.first, :bad, operations: ["Given"])
    end
    assert_equal [[%w[Get], 16], [%w[Get List], 67], [%w[Given], 1]], reports.map { |report| [report.operations, report.location.column] }
  end

  def test_a_rule_keeps_its_options_and_context
    rule = Parent.new(options: { max: 1 })
    assert_nil rule.context
    rule.setup(:context)
    assert_equal [{ max: 1 }, :context, nil], [rule.options, rule.context, rule.finish]
    assert_equal({}, Parent.new.options)
  end

  private

  def reports(rule, **options)
    [].tap { |diagnostics| yield rule.new(diagnostics: diagnostics, **options) }
  end
end
