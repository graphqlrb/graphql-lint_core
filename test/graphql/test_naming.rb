# frozen_string_literal: true

require_relative "../test_helper"

class TestNaming < Minitest::Test
  Naming = GraphQL::LintCore::Naming

  def test_validates_the_options
    rules = {
      "style" => "camelCase", "prefix" => "a", "suffix" => "b", "forbidden_prefixes" => ["c"], "forbidden_suffixes" => [],
      "forbidden_names" => %w[d e], "allow_leading_underscore" => false
    }
    assert_equal rules.transform_keys(&:to_sym), Naming.validate(rules)
    assert_equal({ allow_leading_underscore: true }, Naming.validate(allow_leading_underscore: true))

    ["PascalCase", nil, ["style"]].each { |value| assert_equal "A naming rule must be a mapping.", error(value) }
    assert_equal "Unknown naming option `styles`.", error("styles" => "camelCase")
    {
      "style" => ["kebab", nil], "prefix" => [1, nil], "suffix" => [["a"]], "pattern" => [1, nil], "allow_leading_underscore" => [nil, "true", 1],
      "forbidden_prefixes" => ["a", ["a", 1], nil], "forbidden_suffixes" => ["a", [nil]], "forbidden_names" => ["a", { "a" => 1 }, [1]]
    }.each do |name, values|
      values.each { |value| assert_equal "Invalid naming option `#{name}`.", error(name => value), "#{name}: #{value.inspect}" }
    end
    assert_match(/\AInvalid naming pattern: /, error("pattern" => "("))
  end

  def test_checks_names
    {
      {} => [%w[a A_b a1], %w[_a]],
      { "style" => "PascalCase" } => [%w[User UserId A1], %w[user User_id _User]],
      { style: "camelCase" } => [%w[user userId], %w[User user_id]],
      { style: "UPPER_CASE" } => [%w[A A_B1], %w[a A_b 1A]],
      { style: "snake_case" } => [%w[a a_b1], %w[A a_B]],
      { style: "camelCase", allow_leading_underscore: true } => [%w[_a __a a], %w[_A]],
      { prefix: "is" } => [%w[isA is], %w[A Ais]],
      { suffix: "Input" } => [%w[AInput], %w[A InputA]],
      { forbidden_prefixes: %w[get list] } => [%w[a target], %w[getA list]],
      { forbidden_suffixes: %w[Type] } => [%w[TypeA], %w[AType]],
      { forbidden_names: %w[data] } => [%w[dataA], %w[data]],
      { pattern: "a|b+" } => [%w[a bb], %w[ab ca bc]]
    }.each do |rules, (valid, invalid)|
      valid.each { |name| assert Naming.valid?(name, rules), "#{name} #{rules}" }
      invalid.each { |name| refute Naming.valid?(name, rules), "#{name} #{rules}" }
    end
    validated = Naming.validate(pattern: /A+/i)
    assert_equal [true, false], %w[aa ab].map { |name| Naming.valid?(name, validated) }
  end

  def test_compares_names_regardless_of_how_acronyms_are_written
    [%w[GetCRMUser GetCrmUser], %w[UserSSO UserSso], %w[GraphQLInfo GraphQlInfo], %w[HTTP2Info Http2Info], %w[SetAName SetAName]].each do |name, other|
      assert Naming.equivalent?(name, other), name
    end
    [%w[Savepayload SavePayload], %w[savePayload SavePayload], %w[SetAName SetaName], %w[Save_URL SaveUrl], %w[ID Is]].each do |name, other|
      refute Naming.equivalent?(name, other), name
    end
  end

  def test_suggests_a_name_that_follows_the_rules
    {
      ["user_id", { style: "PascalCase" }] => "UserId", ["HTTPServerID", { style: "camelCase" }] => "httpServerId",
      ["userId2Name", { "style" => "snake_case" }] => "user_id2_name", ["HTTPServer", { style: "UPPER_CASE" }] => "HTTP_SERVER",
      ["_user__id", { style: "camelCase" }] => "userId", ["user_Id", {}] => "user_Id",
      ["admin", { prefix: "is_" }] => "is_admin", ["is_admin", { prefix: "is_" }] => "is_admin",
      ["user", { style: "PascalCase", suffix: "Input" }] => "UserInput", ["UserInput", { suffix: "Input" }] => "UserInput"
    }.each { |(name, rules), expected| assert_equal expected, Naming.replacement(name, rules) }
    assert_equal "user-by-id", Naming.convert("UserById", "kebab-case")
  end

  private

  def error(rules) = assert_raises(GraphQL::LintCore::ConfigError, rules.inspect) { Naming.validate(rules) }.message
end
