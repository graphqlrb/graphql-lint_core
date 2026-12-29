# frozen_string_literal: true

require_relative "../test_helper"

class TestFormatter < Minitest::Test
  Core = GraphQL::LintCore
  Documented = Struct.new(:description, :docs_url)

  def test_text
    assert_equal <<~TEXT, render("text")
         error [core/input-error] No such file.
      a b.graphql
        3:5 error [names] Bad name `x`,
      50% done::  (Query.x)
          Rename it.
        4 warning [names] Long name.
      b.graphql
         info [size] Large.  (Query.y)
      2 errors, 1 warnings, 1 infos, 1 suppressed, 0 baseline entries resolved
    TEXT
    assert_equal ["\e[31merror\e[0m", "\e[31merror\e[0m", "\e[33mwarning\e[0m", "\e[36minfo\e[0m"],
      render("text", color: true).scan(/\e\[\d+m\w+\e\[0m/)
    assert_equal render("text"), render("text", color: true).gsub(/\e\[\d+m/, "")
    assert_equal "0 errors, 0 warnings, 0 infos, 0 suppressed, 0 baseline entries resolved\n", Core::Formatter.render("text", result([]))
  end

  def test_compact
    assert_equal <<~TEXT, render("compact")
      error [core/input-error] No such file.
      a b.graphql:3:5: error [names] Bad name `x`, 50% done:: Rename it. (Query.x)
      a b.graphql:4: warning [names] Long name.
      b.graphql: info [size] Large. (Query.y)
    TEXT
    assert_equal "", Core::Formatter.render("compact", result([]))
    nowhere = diagnostic("a", :info, "One\r\n\ntwo.", Core::Location.new)
    assert_equal "info [a] One two.\n", Core::Formatter.render(:compact, result([nowhere]))
  end

  def test_github
    assert_equal <<~TEXT, render("github")
      ::error title=core/input-error::No such file.
      ::error file=a b.graphql,line=3,col=5,title=names::Bad name `x`,%0A50%25 done::%0ARename it.
      ::warning file=a b.graphql,line=4,title=names::Long name.
      ::notice file=b.graphql,title=size::Large.
    TEXT
    special = diagnostic("a", :error, "1,2\r%", Core::Location.new(path: "C:/a,b%\r\n.graphql", line: 1))
    assert_equal "::error file=C%3A/a%2Cb%25%0D%0A.graphql,line=1,title=a::1,2%0D%25\n", Core::Formatter.render("github", result([special]))
  end

  def test_json
    data = JSON.parse(render("json"))
    assert_equal JSON.pretty_generate(data) + "\n", render("json")
    assert_equal data, JSON.parse(JSON.generate(@result))
    assert_equal data, JSON.parse(@result.to_json)
    assert_equal %w[format_version tool summary diagnostics], data.keys
    assert_equal [1, { "name" => "test", "version" => "0.1" }], data.values_at("format_version", "tool")
    assert_equal({
      "errors" => 2, "warnings" => 1, "infos" => 1, "suppressed" => { "comment" => 0, "config" => 1, "baseline" => 0 },
      "baseline_resolved" => 0, "exit_status" => 2
    }, data["summary"])
    assert_equal ["core/input-error", "names", "names", "size", "hidden"], data["diagnostics"].map { |item| item["rule"] }

    place = ->(path, line, column, last = nil) { { "path" => path, "line" => line, "column" => column, "end_line" => last, "end_column" => nil } }
    record = data["diagnostics"][1]
    assert_match(/\Asha256:\h{64}\z/, record.delete("fingerprint"))
    assert_equal({
      "rule" => "names", "severity" => "error", "message" => "Bad name `x`,\n50% done::", "suggestion" => "Rename it.", "coordinate" => "Query.x",
      "subject" => { "kind" => "field" }, "location" => place.("a b.graphql", 3, 5, 6),
      "related" => [{ "location" => place.("b.graphql", 1, 2), "message" => "Here" }, { "location" => nil, "message" => "Nowhere" }, place.("c.graphql", 7, 8)],
      "operations" => ["Get", { "name" => "List" }, { "name" => "Struct" }], "data" => { "max" => 1 }, "fatal" => false, "suppressed_by" => nil
    }, record)
    record = data["diagnostics"][0]
    assert_equal [nil, [], [], {}, true, nil], record.values_at("location", "related", "operations", "data", "fatal", "suppressed_by")
    assert_equal "config", data["diagnostics"][4]["suppressed_by"]
  end

  def test_sarif
    docs = {
      "names" => Documented.new("Use good names.", "https://example.com/names"), "size" => Documented.new(nil, "https://example.com/size"),
      "core/input-error" => Struct.new(:description).new("Read the input.")
    }
    fingerprints = @result.reportable.map { |item| { "primaryLocationLineHash" => item.fingerprint } }
    assert_equal 4, fingerprints.uniq.size
    expected = {
      "$schema" => "https://json.schemastore.org/sarif-2.1.0.json", "version" => "2.1.0",
      "runs" => [{
        "tool" => { "driver" => { "name" => "test", "version" => "0.1", "rules" => [
          { "id" => "core/input-error", "shortDescription" => { "text" => "Read the input." } },
          { "id" => "names", "shortDescription" => { "text" => "Use good names." }, "helpUri" => "https://example.com/names" },
          { "id" => "size", "shortDescription" => { "text" => "size" } }
        ] } },
        "columnKind" => "unicodeCodePoints",
        "results" => [
          { "ruleId" => "core/input-error", "level" => "error", "message" => { "text" => "No such file." }, "partialFingerprints" => fingerprints[0] },
          { "ruleId" => "names", "level" => "error", "message" => { "text" => "Bad name `x`,\n50% done::\nRename it." }, "partialFingerprints" => fingerprints[1],
            "locations" => [{
              "physicalLocation" => { "artifactLocation" => { "uri" => "a%20b.graphql" }, "region" => { "startLine" => 3, "startColumn" => 5, "endLine" => 6 } },
              "logicalLocations" => [{ "fullyQualifiedName" => "Query.x" }]
            }] },
          { "ruleId" => "names", "level" => "warning", "message" => { "text" => "Long name." }, "partialFingerprints" => fingerprints[2],
            "locations" => [{ "physicalLocation" => { "artifactLocation" => { "uri" => "a%20b.graphql" }, "region" => { "startLine" => 4 } } }] },
          { "ruleId" => "size", "level" => "note", "message" => { "text" => "Large." }, "partialFingerprints" => fingerprints[3],
            "locations" => [{ "physicalLocation" => { "artifactLocation" => { "uri" => "b.graphql" } }, "logicalLocations" => [{ "fullyQualifiedName" => "Query.y" }] }] }
        ]
      }]
    }
    assert_equal JSON.pretty_generate(expected) + "\n", render("sarif", docs: docs)
    assert_equal %w[core/input-error names size], JSON.parse(render("sarif")).dig("runs", 0, "tool", "driver", "rules").map { |rule| rule["shortDescription"]["text"] }

    directory = result([diagnostic("a", :error, "Empty.", Core::Location.new(path: "app//sdl/"))])
    assert_includes Core::Formatter.render("sarif", directory), '"uri": "app//sdl/"'
  end

  def test_markdown
    assert_equal <<~TEXT, render("markdown")
      2 errors, 1 warnings, 1 infos, 1 suppressed, 0 baseline entries resolved

      | Severity | Rule | Location | Message |
      | --- | --- | --- | --- |
      | error | core/input-error |  | No such file. |
      | error | names | a b.graphql:3:5 | Bad name \\`x\\`, 50% done:: Rename it. |
      | warning | names | a b.graphql:4 | Long name. |
      | info | size | b.graphql | Large. |
    TEXT
    special = diagnostic("a", :info, "\\ | * _ [b] ~\r\n<i> & 'c'", nil, coordinate: "Query._x")
    assert_equal "| info | a | Query.\\_x | \\\\ \\| \\* \\_ \\[b\\] \\~ &lt;i&gt; &amp; 'c' |\n", Core::Formatter.render("markdown", result([special])).lines.last
  end

  def test_markdown_stays_within_the_limit_of_a_step_summary
    limit = 65_536 - 100
    records = Array.new(700) { |index| diagnostic("rule-#{index + 100}", :error, "x" * 100, nil) }
    rows = Core::Formatter.render("markdown", result(records)).lines
    kept = rows.size - 6
    assert_equal ["\n", "#{700 - kept} additional diagnostics were omitted.\n"], rows.last(2)
    length = rows[0...-2].sum(&:length)
    assert_includes (limit - rows[4].length + 1)..limit, length

    empty = Core::Formatter.render("markdown", result([diagnostic("a", :error, "", nil)])).length
    exact = ->(length) { Core::Formatter.render("markdown", result([diagnostic("a", :error, "x" * (length - empty), nil)])) }
    assert_equal limit, exact.call(limit).length
    assert_match(/^1 additional diagnostics were omitted\.\n\z/, exact.call(limit + 1))
  end

  def test_markdown_lists_errors_before_warnings
    severities = %i[warning info error warning error info]
    records = severities.each_with_index.map { |severity, index| diagnostic("rule#{index}", severity, "text", nil) }
    rows = Core::Formatter.render("markdown", result(records)).lines.drop(4)
    assert_equal %w[rule2 rule4 rule0 rule3 rule1 rule5], rows.map { |row| row[/rule\d/] }
  end

  def test_quiet_leaves_the_errors
    assert_equal render("compact").lines.first(2).join, render("compact", quiet: true)
    assert_equal render("github").lines.first(2).join, render("github", quiet: true)
    assert_equal render("text").lines.values_at(0, 1, 2, 3, 4, 8).join, render("text", quiet: true)
    assert_equal render("markdown").lines.first(6).join, render("markdown", quiet: true)
    assert_equal %w[core/input-error names], JSON.parse(render("sarif", quiet: true)).dig("runs", 0, "results").map { |item| item["ruleId"] }
    assert_equal render("json"), render("json", quiet: true)
  end

  def test_an_unknown_format_is_an_input_error
    assert_equal 'Unknown format "xml".', assert_raises(Core::InputError) { render("xml") }.message
  end

  def test_log_messages_are_safe_in_github_actions
    previous = ENV.fetch("GITHUB_ACTIONS", nil)
    message = "a::b ##[error]\n100%"
    safe = "GraphQL lint: a%3A%3Ab ##%5Berror]%0A100%25"
    { nil => message, "false" => message, "true" => safe }.each do |value, expected|
      ENV["GITHUB_ACTIONS"] = value
      assert_equal expected, Core::Formatter.log_message(message)
    end
    assert_equal message, Core::Formatter.log_message(message, github: false)
    assert_equal safe, Core::Formatter.log_message(message, github: true)
  ensure
    ENV["GITHUB_ACTIONS"] = previous
  end

  def setup
    place = ->(path, line = nil, column = nil, **last) { Core::Location.new(path: path, line: line, column: column, **last) }
    @result = result([
      diagnostic("core/input-error", :error, "No such file.", nil, fatal: true),
      diagnostic("names", :error, "Bad name `x`,\n50% done::", place.("a b.graphql", 3, 5, end_line: 6),
        coordinate: "Query.x", suggestion: "Rename it.", subject: { kind: "field" }, data: { max: 1 },
        related: [{ location: place.("b.graphql", 1, 2), message: "Here" }, { location: nil, message: "Nowhere" }, place.("c.graphql", 7, 8)],
        operations: ["Get", { name: "List" }, Struct.new(:name).new("Struct")]),
      diagnostic("names", :warning, "Long name.", place.("a b.graphql", 4)),
      diagnostic("size", :info, "Large.", place.("b.graphql"), coordinate: "Query.y"),
      diagnostic("hidden", :error, "Old.", place.("d.graphql"))
    ], config: { "ignore" => [{ "rule" => "hidden" }] })
  end

  private

  def render(format, **options) = Core::Formatter.render(format, @result, **options)

  def result(diagnostics, **options) = Core::Result.new(diagnostics: diagnostics, tool: "test", version: "0.1", **options)

  def diagnostic(id, severity, message, location, **options)
    Core::Diagnostic.new(rule_id: id, severity: severity, message: message, location: location, **options)
  end
end
