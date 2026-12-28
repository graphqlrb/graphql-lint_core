# frozen_string_literal: true

require_relative "../test_helper"
require "tmpdir"

class TestResult < Minitest::Test
  Core = GraphQL::LintCore

  def test_the_status_depends_on_severity_level_and_warning_limit
    {
      [] => { {} => 0, { "fail_level" => "info", "max_warnings" => 0 } => 0 },
      %i[info] => { {} => 0, { "fail_level" => "warning", "max_warnings" => 0 } => 0, { "fail_level" => "info" } => 1 },
      %i[warning warning] => {
        {} => 0, { "fail_level" => "warning" } => 1, { "fail_level" => "info" } => 1,
        { "max_warnings" => 1 } => 1, { "max_warnings" => 2 } => 0
      },
      %i[error] => { {} => 1, { "fail_level" => "info" } => 1, { "fail_level" => "error", "max_warnings" => 9 } => 1 }
    }.each do |severities, statuses|
      statuses.each do |config, status|
        result = result(severities.map { |severity| diagnostic(severity: severity) }, config: config)
        assert_equal [status, false], [result.exit_status, result.fatal?], [severities, config].inspect
      end
    end

    fatal = result([diagnostic(severity: :info, fatal: true)])
    assert_equal [2, true], [fatal.exit_status, fatal.fatal?]
    crash = result([diagnostic(fatal: true)], exit_status: 3)
    assert_equal [3, false], [crash.exit_status, crash.fatal?]
  end

  def test_counts_what_is_reported_and_what_is_not
    source = source("# graphql-lint-disable-next-line\na\nb")
    records = [diagnostic(line: 2), diagnostic(line: 3), diagnostic(rule_id: "b", severity: :warning), diagnostic(severity: :info)]
    result = result(records, sources: [nil, source], stats: { documents: 1, errors: 9 }, config: { "ignore" => [{ "rule" => "b" }] })
    summary = { errors: 1, warnings: 0, infos: 1, suppressed: { comment: 1, config: 1, baseline: 0 }, baseline_resolved: 0, exit_status: 1 }
    assert_equal summary, result.summary
    assert_equal({ documents: 1 }.merge(summary), result.stats)
    assert_predicate result.stats, :frozen?
    assert_equal [nil] * 4, records.map(&:suppressed_by)

    empty = result([]).summary
    assert_equal({ errors: 0, warnings: 0, infos: 0, suppressed: { comment: 0, config: 0, baseline: 0 }, baseline_resolved: 0, exit_status: 0 }, empty)
  end

  def test_orders_by_place_rule_and_message
    attributes = [
      { path: nil, rule_id: "z" }, { path: "a", line: 2, column: 1 }, { path: "a", line: 2, column: 3, rule_id: "a" },
      { path: "a", line: 2, column: 3, rule_id: "b", coordinate: "Query.a" }, { path: "a", line: 2, column: 3, rule_id: "b", coordinate: "Query.b", message: "a" },
      { path: "a", line: 2, column: 3, rule_id: "b", coordinate: "Query.b", message: "b" }, { path: "a", line: 10 }, { path: "b", line: 1 }
    ]
    expected = attributes.map { |values| diagnostic(**values).sort_key }
    assert_equal expected, result(attributes.rotate(3).reverse.map { |values| diagnostic(**values) }).diagnostics.map(&:sort_key)

    notices = result([diagnostic(line: 3)], sources: [source("# graphql-lint-disable-file b\na\nb\n")],
      config: { "suppression" => { "report_unused" => "info" } })
    assert_equal ["core/unused-suppression", "a"], notices.diagnostics.map(&:rule_id)
  end

  # Every line has a problem of the rule a and one of the rule b. The table says which lines stay in the report.
  SUPPRESSIONS = {
    "1\n2\n" => { "a" => [1, 2], "b" => [1, 2] },
    "# graphql-lint-disabled\n# disable\n3\n" => { "a" => [1, 2, 3], "b" => [1, 2, 3] },
    "# graphql-lint-disable-next-line\n\n  # note\n \n5\n6\n" => { "a" => [1, 2, 3, 4, 6], "b" => [1, 2, 3, 4, 6] },
    "1\n2\n# graphql-lint-disable-next-line" => { "a" => [1, 2, 3], "b" => [1, 2, 3] },
    "1\n2 # graphql-lint-disable-file a\n3\n" => { "a" => [], "b" => [1, 2, 3] },
    "1\n2 # graphql-lint-disable a, b\n3\n4\n" => { "a" => [1, 2], "b" => [1, 2] },
    "# graphql-lint-disable ,a -- b\n2" => { "a" => [1], "b" => [1, 2] },
    "# graphql-lint-disable -- a\n2" => { "a" => [1], "b" => [1] },
    "# graphql-lint-disable --a\n2" => { "a" => [1, 2], "b" => [1, 2] },
    "# graphql-lint-disable a b\n2\n# graphql-lint-enable\n4\n" => { "a" => [1, 3, 4], "b" => [1, 3, 4] },
    "# graphql-lint-disable\n2\n# graphql-lint-enable\n4\n" => { "a" => [1, 3, 4], "b" => [1, 3, 4] },
    "# graphql-lint-disable a b\n2\n# graphql-lint-enable a\n4\n" => { "a" => [1, 3, 4], "b" => [1] },
    "# graphql-lint-disable a\n2\n# graphql-lint-enable b\n4\n" => { "a" => [1], "b" => [1, 2, 3, 4] },
    "# graphql-lint-disable\n# graphql-lint-enable a\n# graphql-lint-enable b\n4\n" => { "a" => [1, 2, 3, 4], "b" => [1, 3, 4] },
    "# graphql-lint-disable a\n2\n# graphql-lint-enable a\n4\n# graphql-lint-enable a\n6\n" => { "a" => [1, 3, 4, 5, 6], "b" => [1, 2, 3, 4, 5, 6] },
    "# graphql-lint-disable-file a\n# graphql-lint-enable a\n3\n" => { "a" => [], "b" => [1, 2, 3] },
    "# graphql-lint-disable a\n# graphql-lint-disable b\n3\n# graphql-lint-enable a\n5\n" => { "a" => [1, 4, 5], "b" => [1, 2] }
  }.freeze

  def test_comments_suppress_the_rules_on_the_lines_after_them
    SUPPRESSIONS.each do |text, expected|
      lines = 1..text.lines.size
      records = lines.flat_map { |line| %w[a b].map { |rule| diagnostic(rule_id: rule, line: line) } }
      reported = result(records, sources: [source(text)]).reportable.group_by(&:rule_id).transform_values { |items| items.map { |item| item.location.line } }
      actual = { "a" => [], "b" => [] }.merge(reported)
      # Leaves open what a comment that enables one rule does to the other rules on its own line.
      expected, actual = [expected, actual].map { |map| map.to_h { |rule, values| [rule, values - lines_that_enable_another(rule, text)] } }
      assert_equal expected, actual, text
    end
  end

  def test_a_comment_on_the_last_line_covers_the_end_of_the_file
    text = "query A {\n# graphql-lint-disable-next-line\n"
    records = [1, 2, 3, 4].map { |line| diagnostic(line: line) }
    assert_equal [1, 2, 4], result(records, sources: [source(text)]).reportable.map { |item| item.location.line }
  end

  def test_comments_leave_other_problems_alone
    records = [
      diagnostic(path: nil), diagnostic(path: "other.graphql", line: 2), diagnostic(line: nil), diagnostic(line: 2, fatal: true), diagnostic(line: 2)
    ]
    result = result(records, sources: [source("# graphql-lint-disable\na\n")])
    assert_equal [[nil, nil], ["a.graphql", nil], ["a.graphql", 2], ["other.graphql", 2]],
      result.reportable.map { |item| [item.location&.path, item.location&.line] }
    assert_equal 2, result.exit_status
  end

  def test_notices_about_suppressions
    missing = ["core/suppression-without-reason", :warning, "A suppression needs a reason."]
    unused = ["core/unused-suppression", :info, "This suppression did not match any diagnostics."]
    comments = {
      "a\n  # graphql-lint-disable-next-line b" => [[*missing, 2, 3], [*unused, 2, 3]],
      "# graphql-lint-disable-file b -- Old." => [[*unused, 1, 1]],
      "# graphql-lint-disable-file a -- " => [[*missing, 1, 1]],
      "# graphql-lint-disable-file a -- \t-- see #1" => [],
      "# graphql-lint-disable-file a -- Old." => [],
      "# graphql-lint-disable -- Old.\n# graphql-lint-enable a" => [[*unused, 1, 1]],
      "# graphql-lint-disable -- Old.\nb\n# graphql-lint-enable b" => [],
      "# graphql-lint-disable -- Old.\n# graphql-lint-enable a\nb" => [],
      "# graphql-lint-enable a" => [],
      "# note" => []
    }
    comments.each do |text, expected|
      records = text.lines.each_with_index.filter_map { |line, index| diagnostic(rule_id: line.strip, line: index + 1) if line.match?(/\A[ab]$/) }
      records << diagnostic(line: 1) if text.include?("disable-file a")
      notices = ->(options) do
        result(records, sources: [source(text)], config: { "suppression" => options }).diagnostics
          .select { |item| item.rule_id.start_with?("core/") }
          .map { |item| [item.rule_id, item.severity, item.message, item.location.line, item.location.column] }
      end
      assert_equal expected, notices.({ "require_reason" => true, "report_unused" => "info" }), text
      assert_equal expected.select { |notice| notice.first == unused.first }.map { |notice| notice.dup.tap { |copy| copy[1] = :warning } },
        notices.({ "require_reason" => false, "report_unused" => "warning" }), text
      assert_empty notices.({ "report_unused" => "off" }), text
      assert_empty notices.({}), text
    end
  end

  def test_ignore_entries_need_all_their_selectors_to_match
    records = {
      field: { rule_id: "names", coordinate: "Query.a", path: "app/a.graphql" },
      argument: { rule_id: "names", coordinate: "Query.a(b:)", path: "lib/b.graphql" },
      operation: { rule_id: "ns/size", path: "app/deep/c.graphql", operations: ["GetUser", { "name" => "GetTeam" }] },
      nowhere: { rule_id: "ns/size", path: nil },
      anonymous: { rule_id: "ns/size", operations: [{ line: 1 }] },
      fatal: { rule_id: "names", coordinate: "Query.a", path: "app/a.graphql", fatal: true }
    }
    {
      { "rule" => "names" } => %i[field argument],
      { "rule" => "n*" } => %i[field argument operation nowhere anonymous],
      { "rule" => "name" } => [],
      { "rule" => "names", "coordinate" => "Query.*" } => %i[field],
      { "rule" => "*", "coordinate" => "**" } => %i[field argument],
      { "rule" => "*", "path" => "app/*.graphql" } => %i[field],
      { "rule" => "*", "path" => "*" } => %i[anonymous],
      { "rule" => "*", "path" => "{app,lib}/**/*.graphql" } => %i[field argument operation],
      { "rule" => "*", "operation" => "Get*" } => %i[operation],
      { "rule" => "*", "operation" => "GetTeam" } => %i[operation],
      { "rule" => "names", "coordinate" => "Query.a", "path" => "lib/**" } => [],
      { "rule" => "names", "coordinate" => "Query.a", "path" => "app/**", "operation" => "*" } => []
    }.each do |entry, expected|
      result = result(records.map { |name, attributes| diagnostic(message: name.to_s, **attributes) }, config: { "ignore" => [entry] })
      assert_equal expected.sort, result.diagnostics.select { |item| item.suppressed_by == :config }.map { |item| item.message.to_sym }.sort, entry.inspect
    end
  end

  def test_an_absolute_ignore_path_matches_a_relative_location
    skip "Result only knows absolute patterns that start with a slash." if Gem.win_platform?

    record = diagnostic(path: "app/a.graphql", line: 1)
    entry = ->(path) { { "ignore" => [{ "rule" => "a", "path" => path }] } }
    assert_empty result([record], config: entry.call(File.expand_path("app/*.graphql"))).reportable
    assert_equal 1, result([record], config: entry.call("/other/app/*.graphql")).reportable.size
  end

  def test_the_first_reason_for_a_suppression_stays
    in_directory do
      known = result([diagnostic(line: 2), diagnostic(line: 3)])
      Core::Baseline.write("baseline.json", known)
      config = { "ignore" => [{ "rule" => "a" }], "baseline" => "baseline.json" }
      result = result([diagnostic(line: 2), diagnostic(rule_id: "b", line: 3)], sources: [source("# graphql-lint-disable-next-line\na\nb")], config: config)
      assert_equal [:comment, nil], result.diagnostics.map(&:suppressed_by)
      assert_equal 2, result.baseline_resolved
    end
  end

  def test_the_file_of_a_baseline
    in_directory do
      first = diagnostic(rule_id: "names", coordinate: "Query.a")
      second = diagnostic(rule_id: "size", path: "b.graphql")
      hidden = diagnostic(rule_id: "hidden")
      result = result([first, second, first, hidden, diagnostic(fatal: true)], config: { "ignore" => [{ "rule" => "hidden" }] })
      Core::Baseline.write("baseline.json", result)

      entries = [
        { "fingerprint" => first.fingerprint, "rule" => "names", "coordinate" => "Query.a", "count" => 2 },
        { "fingerprint" => second.fingerprint, "rule" => "size", "coordinate" => nil, "count" => 1 }
      ].sort_by { |entry| entry["fingerprint"] }
      assert_equal JSON.pretty_generate("format_version" => 1, "tool" => "test", "entries" => entries) + "\n", File.read("baseline.json")
      assert_equal ["baseline.json"], Dir.children(".")

      Core::Baseline.write("baseline.json", result([first, diagnostic(rule_id: "new")]), prune: true)
      assert_equal [entries.find { |entry| entry["rule"] == "names" }.merge("count" => 1)], Core::Baseline.read("baseline.json", "test")
      Core::Baseline.write("baseline.json", result([first] * 3), prune: true)
      assert_equal [1], Core::Baseline.read("baseline.json", "test").map { |entry| entry["count"] }
    end
  end

  # graphql-ruby 2.6 and Minitest load tempfile, graphql-ruby 2.5 does not.
  def test_writes_a_baseline_when_nothing_else_loaded_tempfile
    known = result([diagnostic])
    features = $LOADED_FEATURES.grep(/\/tempfile\.rb\z/).each { |feature| $LOADED_FEATURES.delete(feature) }
    original = Object.send(:remove_const, :Tempfile)
    in_directory do
      Core::Baseline.write("baseline.json", known)
      assert_path_exists "baseline.json"
    end
  ensure
    Object.send(:remove_const, :Tempfile) if Object.const_defined?(:Tempfile)
    Object.const_set(:Tempfile, original)
    $LOADED_FEATURES.concat(features - $LOADED_FEATURES)
  end

  def test_a_baseline_never_hides_a_fatal_problem
    in_directory do
      known = result([diagnostic])
      Core::Baseline.write("baseline.json", known)
      result = result([diagnostic(fatal: true)], config: { "baseline" => "baseline.json" })
      assert_equal [2, 1], [result.exit_status, result.baseline_resolved]
      assert_equal [1, 0], result([diagnostic], config: { "baseline" => "missing.json" }).then { |other| [other.exit_status, other.baseline_resolved] }
    end
  end

  def test_rejects_a_file_that_is_not_a_baseline_of_the_tool
    entry = { "fingerprint" => "a", "count" => 1 }
    baseline = { "format_version" => 1, "tool" => "test", "entries" => [entry] }
    in_directory do
      invalid = "Invalid baseline for test: baseline.json."
      entries = "Invalid or duplicate baseline entries in baseline.json."
      {
        [] => invalid, baseline.merge("format_version" => 2) => invalid, baseline.merge("tool" => "other") => invalid, baseline.merge("entries" => {}) => invalid,
        baseline.merge("entries" => [1]) => entries, baseline.merge("entries" => [entry.merge("fingerprint" => 1)]) => entries,
        baseline.merge("entries" => [entry.merge("count" => 0)]) => entries, baseline.merge("entries" => [entry.merge("count" => "1")]) => entries,
        baseline.merge("entries" => [entry, entry]) => entries
      }.each do |content, message|
        File.write("baseline.json", JSON.generate(content))
        assert_equal message, assert_raises(Core::InputError, content.inspect) { result([], config: { "baseline" => "baseline.json" }) }.message
      end

      File.write("baseline.json", "{")
      assert_match(/\ACannot read baseline baseline\.json: ./, assert_raises(Core::InputError) { Core::Baseline.read("baseline.json", "test") }.message)
      assert_match(/\ACannot read baseline missing\.json: No such file/, assert_raises(Core::InputError) { Core::Baseline.read("missing.json", "test") }.message)
    end
  end

  # The values are SHA-256 hashes of [rule, message key, coordinate or place, subject, data of the fingerprint keys].
  # A change of one of them makes the baselines of every project useless.
  def test_fingerprints_stay_the_same_between_versions
    {
      "46b40fb6c31b463696b8351a15ddb2a4d9c536c1a0c21aa74e59278d053dc599" =>
        [{ coordinate: "Query.a" }, { coordinate: "Query.a", message: "Other.", operations: ["Get"], data: { max: 1 }, severity: :info }],
      "bcd13b0822b4b5c9c4c4a0ce551b60c071ac0c1a63998a44c3d79f6c366518f4" =>
        [{ coordinate: "Query.a", message_key: :long, subject: { kind: "field" }, data: { :a => 1, "b" => 2, :c => 3 }, fingerprint_keys: %i[a b] }],
      "65ecaf647d165f1753e0ac46083a2cce6d07322b489e120983da442468a24996" =>
        [{ operations: ["Get", { "name" => "List" }] }, { operations: [{ id: "Get" }, { "id" => "List" }] }],
      "a201dcc0a8b51e52ea1786c4ced112346ae860bdc63b0aca376a88972e3f3a39" =>
        [{ path: ["query Get", "user"] }, { data: { path: ["query Get", "user"] } }, { data: { "path" => ["query Get", "user"] } }]
    }.each do |hash, variants|
      variants.each do |attributes|
        record = Core::Diagnostic.new(rule_id: "names", severity: :error, message: "A problem.",
          location: Core::Location.new(path: "a.graphql", line: 1), **attributes)
        assert_equal "sha256:#{hash}", record.fingerprint, attributes.inspect
      end
    end
    assert_equal "given", diagnostic(fingerprint: "given").fingerprint
  end

  private

  def result(diagnostics, **options) = Core::Result.new(diagnostics: diagnostics, tool: "test", version: "1", **options)

  def source(text) = Core::SourceFile.new(path: "a.graphql", text: text)

  def diagnostic(rule_id: "a", severity: :error, message: "A problem.", path: "a.graphql", line: nil, column: nil, **options)
    location = Core::Location.new(path: path, line: line, column: column) if path
    Core::Diagnostic.new(rule_id: rule_id, severity: severity, message: message, location: location, **options)
  end

  def lines_that_enable_another(rule, text)
    text.lines.each_with_index.filter_map { |line, index| index + 1 if line.match?(/graphql-lint-enable (?!.*\b#{rule}\b)/) }
  end

  def in_directory(&block)
    Dir.mktmpdir { |directory| Dir.chdir(directory, &block) }
  end
end
