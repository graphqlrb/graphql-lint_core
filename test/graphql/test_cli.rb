# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../demo_lint"
require "open3"
require "psych"
require "stringio"
require "tmpdir"

class TestCLI < Minitest::Test
  Core = GraphQL::LintCore
  SCHEMA = "type Query {\n  age: Int\n  nickname: String\n}\n"
  VARIABLES = %w[GITHUB_ACTIONS GITHUB_STEP_SUMMARY NO_COLOR].freeze

  class Terminal < StringIO
    def tty? = true
  end

  # Returns what the CLI gives to it in place of a lint of the schema.
  class Recorder
    VERSION = "9"
    attr_reader :calls

    def initialize(&result)
      @calls = []
      @result = result || -> { result([]) }
    end

    def rules = {}

    def run(**arguments)
      @calls << arguments
      @result.call
    end

    def result(diagnostics, **options) = Core::Result.new(diagnostics: diagnostics, tool: "recorder", version: VERSION, **options)
  end

  def setup
    @environment = VARIABLES.to_h { |name| [name, ENV.delete(name)] }
    @start = Dir.pwd
    @directory = Dir.mktmpdir
    Dir.chdir(@directory)
    File.write("schema.graphql", SCHEMA)
  end

  def teardown
    Dir.chdir(@start)
    FileUtils.remove_entry(@directory)
    ENV.update(@environment)
  end

  def test_check_exits_with_the_status_of_the_result
    assert_equal [0, "schema.graphql:3:3: warning [no-long-names] `Query.nickname` is longer than 6 characters. (Query.nickname)\n", ""], cli
    assert_equal cli, cli("check")

    status, output, errors = cli("--schema", "schema.graphql", "--fail-level", "warning")
    assert_equal [1, 1, ""], [status, output.lines.size, errors]
    assert_equal 1, cli("--max-warnings", "0").first
    assert_equal 0, cli("--max-warnings", "1").first
    assert_equal [0, "", ""], cli("--except", "no-long-names", "--fail-level", "info")
  end

  def test_options_reach_the_product_as_overrides
    File.write("other.yml", "version: 1\n")
    {
      [] => {},
      %w[--fail-level info] => { "fail_level" => "info" },
      %w[--max-warnings 3] => { "max_warnings" => 3 },
      %w[-r one --require two] => { "require" => %w[one two] },
      %w[-f json --format text:out.txt] => { "format" => %w[json text:out.txt] },
      %w[--baseline known.json] => { "baseline" => "known.json" },
      %w[--no-baseline] => { "baseline" => nil },
      %w[--only a,b] => { "only" => %w[a b] },
      %w[--except a,b] => { "except" => %w[a b] },
      %w[--no-color] => { "no_color" => true },
      %w[-q] => { "quiet" => true },
      %w[--quiet] => { "quiet" => true },
      %w[--debug] => { "debug" => true }
    }.each do |arguments, overrides|
      product = Recorder.new
      assert_equal 0, cli(*arguments, product: product).first, arguments.join(" ")
      assert_equal [{ config: nil, overrides: overrides }], product.calls
    end

    %w[-c --config].each do |option|
      product = Recorder.new
      cli("check", option, "other.yml", product: product)
      assert_equal [{ config: "other.yml", overrides: {} }], product.calls
    end
  end

  def test_the_arguments_of_the_caller_stay_as_they_are
    arguments = %w[check --quiet schema.graphql].freeze
    assert_equal [0, "", ""], cli(*arguments, frozen: arguments)
  end

  def test_positional_arguments_need_a_product_that_takes_them
    File.write("other.graphql", "type Query { b: Int }")
    assert_equal [0, "", ""], cli("other.graphql")
    [["check", "other.graphql"], %w[update]].each do |arguments|
      status, output, errors = cli(*arguments, options: ->(*) {})
      assert_equal [2, "", "Unexpected arguments: #{arguments.last}.\n"], [status, output, errors]
    end
  end

  def test_version_and_help_do_not_check_anything
    line = "graphql-demo-lint 1.2.3, graphql-lint_core #{Core::VERSION}, graphql #{GraphQL::VERSION}, Ruby #{RUBY_VERSION}\n"
    [%w[version], %w[--version], %w[check --version]].each { |arguments| assert_equal [0, line, ""], cli(*arguments) }

    [%w[--help], %w[check -h]].each do |arguments|
      status, output, errors = cli(*arguments)
      assert_equal [0, ""], [status, errors]
      assert_equal "Usage: graphql-demo-lint [check|init|rules|explain RULE|baseline update|baseline prune|version] [options]\n",
        output.lines.first
      %w[--config --format --fail-level --max-warnings --require --baseline --no-baseline --only --except --no-color --quiet
        --debug --preset --force --help --version --schema].each { |option| assert_match(/^ .*#{option}\b/, output) }
    end
  end

  def test_wrong_input_is_a_line_on_standard_error_and_status_2
    File.write("typed.yml", "version: 1\nmax_warnings: many\n")
    {
      %w[--unknown] => "invalid option: --unknown",
      %w[--max-warnings many] => "invalid argument: --max-warnings many",
      %w[--fail-level fatal] => "Configuration: fail_level must be one of error, warning, info.",
      %w[-c typed.yml] => "typed.yml: max_warnings must be a non-negative integer.",
      %w[baseline] => "Usage: graphql-demo-lint baseline update|prune.",
      %w[baseline drop] => "Usage: graphql-demo-lint baseline update|prune.",
      %w[init extra] => "Unexpected arguments: extra.",
      %w[rules one two] => "Unexpected arguments: one two.",
      %w[explain] => "Usage: graphql-demo-lint explain RULE",
      %w[explain no-ints no-long-names] => "Usage: graphql-demo-lint explain RULE",
      %w[explain missing] => 'Unknown rule "missing".',
      %w[init --preset missing] => 'Unknown preset "missing".',
      %w[rules -r ./missing.rb] => /\ACannot load extension: .*missing\.rb/
    }.each do |arguments, message|
      status, output, errors = cli(*arguments)
      assert_equal [2, ""], [status, output], arguments.join(" ")
      message.is_a?(Regexp) ? assert_match(message, errors) : assert_equal("#{message}\n", errors)
    end
  end

  def test_configuration_errors_keep_the_requested_formats
    report = ->(*arguments) { cli("-c", "missing.yml", *arguments) }
    message = report.call.last.chomp
    assert_match(/\Amissing\.yml: No such file/, message)

    status, output, errors = report.call("-f", "text", "-f", "json:report.json", "-f", "nonsense")
    assert_equal [2, "#{message}\n"], [status, errors]
    assert_equal "   error [core/config-error] #{message}\n" \
      "1 errors, 0 warnings, 0 infos, 0 suppressed, 0 baseline entries resolved\n", output
    json = JSON.parse(File.read("report.json"))
    assert_equal({ "name" => "graphql-demo_lint", "version" => "1.2.3" }, json.fetch("tool"))
    assert_equal [["core/config-error", true]], json.fetch("diagnostics").map { |item| item.values_at("rule", "fatal") }

    assert_equal [2, "", "#{message}\n"], report.call("--format", "nonsense")
  end

  def test_an_unexpected_error_is_status_3
    crash = Recorder.new { raise "a bug" }
    line = "Internal error in graphql-demo-lint: a bug. Please report this error.\n"
    assert_equal [3, "", line], cli(product: crash)

    status, output, errors = cli("--debug", product: crash)
    assert_equal [3, "", line], [status, output, errors.lines.first]
    assert_match(/test_cli\.rb:\d+.*a bug \(.*RuntimeError.*\)/, errors.lines.drop(1).join)
  end

  def test_debug_prints_the_duration
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    errors = cli("--debug").last
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    assert_match(/\Agraphql-demo-lint completed in \d+\.\d{3} seconds\.\n\z/, errors)
    assert_operator errors[/[\d.]+(?= seconds)/].to_f, :<=, elapsed + 0.001
  end

  def test_a_terminal_gets_colored_text
    summary = "0 errors, 1 warnings, 0 infos, 0 suppressed, 0 baseline entries resolved\n"
    row = ->(level) { "schema.graphql\n  3:3 #{level} [no-long-names] `Query.nickname` is longer than 6 characters.  (Query.nickname)\n#{summary}" }
    plain, colored = row.call("warning"), row.call("\e[33mwarning\e[0m")

    assert_equal colored, cli(stdout: Terminal.new)[1]
    assert_equal colored, cli("-f", "text", stdout: Terminal.new)[1]
    assert_equal plain, cli("-f", "text")[1]
    assert_equal plain, cli("--no-color", stdout: Terminal.new)[1]
    ENV["NO_COLOR"] = ""
    assert_equal plain, cli(stdout: Terminal.new)[1]
    ENV.delete("NO_COLOR")

    assert_equal "", cli("--format", "text:report.txt", stdout: Terminal.new)[1]
    assert_equal plain, File.read("report.txt")
  end

  def test_an_output_without_a_terminal_method_gets_compact_lines
    lines = []
    output = Object.new
    output.define_singleton_method(:write) { |text| lines << text }
    assert_equal 0, Core::CLI.run(DemoLint, [], name: "graphql-demo-lint", defaults: DemoLint::DEFAULTS, presets: DemoLint::PRESETS,
      options: ->(*) {}, stdout: output, stderr: StringIO.new)
    assert_match(/\Aschema\.graphql:3:3: warning /, lines.join)
  end

  def test_formats_come_from_the_file_until_an_option_replaces_them
    file = Gem.win_platform? ? path("lines.txt") : "a:b.txt"
    File.write(".graphql-demo-lint.yml", "version: 1\nformat: [json, 'compact:#{file}']\nquiet: true\n")
    status, output, errors = cli
    assert_equal [0, ""], [status, errors]
    assert_equal 1, JSON.parse(output).dig("summary", "warnings")
    assert_equal "", File.read(file)
    assert_equal "", cli("-f", "compact")[1]
  end

  def test_sarif_output_describes_the_rules_of_the_product
    rules = JSON.parse(cli("-f", "sarif")[1]).dig("runs", 0, "tool", "driver", "rules")
    assert_equal [{ "id" => "no-long-names", "shortDescription" => { "text" => "Keep the names of fields short." } }], rules
  end

  def test_the_github_format_adds_a_summary_to_the_step
    ENV["GITHUB_STEP_SUMMARY"] = File.join(Dir.pwd, "summary.md")
    File.write("summary.md", "Before\n")
    cli("-f", "compact")
    assert_equal "Before\n", File.read("summary.md")

    line = "::warning file=schema.graphql,line=3,col=3,title=no-long-names::`Query.nickname` is longer than 6 characters.\n"
    assert_equal [0, line, ""], cli("-f", "github")
    summary = File.read("summary.md").lines
    assert_equal ["Before\n", "0 errors, 1 warnings, 0 infos, 0 suppressed, 0 baseline entries resolved\n"], summary.first(2)
    assert_equal "| warning | no-long-names | schema.graphql:3:3 | \\`Query.nickname\\` is longer than 6 characters. |\n", summary.last

    ENV.delete("GITHUB_STEP_SUMMARY")
    assert_equal [0, line, ""], cli("-f", "github")
  end

  def test_errors_do_not_start_workflow_commands_in_github_actions
    crash = Recorder.new { raise "one\n::set-output name=a::b" }
    message = "one\n::set-output name=a::b"
    plain = "Internal error in graphql-demo-lint: #{message}. Please report this error.\n"
    escaped = "GraphQL lint: Internal error in graphql-demo-lint: one%0A%3A%3Aset-output name=a%3A%3Ab. Please report this error.\n"

    assert_equal plain, cli(product: crash).last
    assert_equal plain, cli("-f", "text:github", product: crash).last
    assert_equal escaped, cli("-f", "text", "-f", "github", product: crash).last
    assert_equal escaped, cli("-f", "github:out.txt", product: crash).last
    ENV["GITHUB_ACTIONS"] = "false"
    assert_equal plain, cli(product: crash).last
    ENV["GITHUB_ACTIONS"] = "true"
    assert_equal escaped, cli(product: crash).last
  end

  def test_diagnostics_that_stop_a_check_are_repeated_on_standard_error
    File.write("schema.graphql", "type Query { a: Missing }\n")
    status, output, errors = cli
    assert_equal [2, "schema.graphql:1:14: error [core/invalid-schema] Unknown type `Missing`. (Query.a)\n", "Unknown type `Missing`.\n"],
      [status, output, errors]

    File.write("schema.graphql", "type Query { crash: Int }\n")
    assert_equal [3, "error [core/internal-error] the type is a crash\n", "the type is a crash\n"], cli("-c", strict)

    File.write("schema.graphql", "type Query { a: ID, a: ID }\n")
    File.write("skip.yml", "version: 1\nschema: {skip_checks: [TS-02]}\n")
    assert_equal [0, "warning [core/skipped-schema-check] Schema check TS-02 was skipped.\n", "Schema check TS-02 was skipped.\n"],
      cli("-c", "skip.yml")

    File.write("schema.graphql", "type Query { a: Int }\n")
    assert_equal [1, ""], cli("-c", strict).values_at(0, 2)
    mixed = Recorder.new { mixed.result([diagnostic("one", :error, fatal: true), diagnostic("two", :warning)]) }
    assert_equal [2, "one problem\n"], cli(product: mixed).values_at(0, 2)
  end

  def test_init_writes_the_defaults_of_the_product
    expected = { "version" => 1, "extends" => ["recommended"], "schema" => DemoLint::DEFAULTS["schema"], "documents" => { "include" => ["*.gql"] } }
    assert_equal [0, "Created .graphql-demo-lint.yml.\n", ""], cli("init")
    assert_equal expected, Psych.safe_load_file(".graphql-demo-lint.yml")
    assert_equal 0, cli.first

    File.write(".graphql-demo-lint.yml", "# mine#{" " * 1000}")
    status, output, errors = cli("init")
    assert_equal [2, ""], [status, output]
    assert_match(/File exists.*\.graphql-demo-lint\.yml/, errors)
    assert_match(/\A# mine/, File.read(".graphql-demo-lint.yml"))

    assert_equal [0, "Created .graphql-demo-lint.yml.\n", ""], cli("init", "--force", "--preset", "strict", "--preset", "ints")
    assert_equal expected.merge("extends" => %w[strict ints]), Psych.safe_load_file(".graphql-demo-lint.yml")

    assert_equal [0, "Created other.yml.\n", ""], cli("init", "-c", "other.yml")
    assert_equal expected, Psych.safe_load_file("other.yml")
  end

  def test_init_leaves_out_what_the_product_does_not_have
    assert_equal 0, cli("init", "--preset", "any", presets: {}, defaults: {}).first
    assert_equal({ "version" => 1 }, Psych.safe_load_file(".graphql-demo-lint.yml"))
  end

  def test_init_needs_nothing_else_to_be_loaded
    script = <<~RUBY
      require "graphql/lint_core"
      product = Struct.new(:rules).new({})
      exit GraphQL::LintCore::CLI.run(product, ["init"], name: "graphql-demo-lint", defaults: {}, presets: {}, options: ->(*) {})
    RUBY
    lib = File.expand_path("../../lib", __dir__)
    output, status = Open3.capture2e(RbConfig.ruby, "-I", lib, "-e", script)
    assert_equal ["Created .graphql-demo-lint.yml.\n", true], [output, status.success?]
  end

  def test_rules_leaves_out_presets_that_turn_a_rule_off
    presets = { "off" => { "severity" => "off" }, "options" => { "options" => {} }, "error" => { "severity" => "error" }, "name" => "off", "false" => false }
      .transform_values { |value| { "rules" => { "no-ints" => value } } }
    assert_equal "no-ints\terror\toptions, error\n", cli("rules", presets: presets)[1].lines.first
  end

  def test_rules_lists_each_rule_with_its_presets
    assert_equal [0, "no-ints\terror\tstrict, ints\nno-long-names\tstyle\twarning\trecommended, strict\n", ""], cli("rules")
    assert_equal "no-ints\terror\nno-long-names\tstyle\twarning\n", cli("rules", presets: {})[1]

    File.write("extension.rb", "DemoLint::Core::Config::EXTENSIONS = [:loaded]\n")
    assert_equal 0, cli("rules", "-r", "./extension.rb").first
    assert_equal [:loaded], Core::Config::EXTENSIONS
  ensure
    Core::Config.send(:remove_const, :EXTENSIONS) if Core::Config.const_defined?(:EXTENSIONS)
  end

  def test_explain_prints_the_options_and_examples_of_a_rule
    assert_equal [0, <<~TEXT, ""], cli("explain", "no-long-names")
      no-long-names (warning)
      Keep the names of fields short.
        max: integer (default: 6)
        except: string_list (default: [])
    TEXT
    text = "no-ints (error)\nUse a more specific type than Int.\n"
    assert_equal [0, <<~TEXT, ""], cli("explain", "no-ints")
      #{text}
      Invalid:
      type Query { a: Int }

      Valid:
      type Query { a: ID }
    TEXT

    product = Recorder.new
    product.define_singleton_method(:rules) { DemoLint.rules }
    assert_equal [0, text, ""], cli("explain", "no-ints", product: product)
  end

  def test_a_baseline_hides_the_known_problems
    assert_equal [0, "Updated #{path(".graphql-demo-lint-baseline.json")}.\n", ""], cli("baseline", "update")
    File.write("schema.graphql", SCHEMA.sub("}", "  biography: String\n}"))
    assert_equal ["Query.biography"], coordinates("--fail-level", "warning")
    assert_equal %w[Query.nickname Query.biography], coordinates("--no-baseline")

    2.times { assert_equal 0, cli("baseline", "update").first }
    assert_empty coordinates

    File.write("schema.graphql", "type Query {\n  organization: String\n  nickname: String\n}\n")
    assert_equal [0, "Updated #{path(".graphql-demo-lint-baseline.json")}.\n", ""], cli("baseline", "prune")
    assert_equal ["Query.nickname"], JSON.parse(File.read(".graphql-demo-lint-baseline.json"))["entries"].map { |entry| entry["coordinate"] }
    assert_equal ["Query.organization"], coordinates
  end

  def test_the_baseline_is_next_to_the_configuration
    Dir.mkdir("nested")
    File.write("nested/custom.yml", "version: 1\nschema: {sources: [../schema.graphql]}\n")
    cli("baseline", "update", "-c", "nested/custom.yml")
    assert_path_exists "nested/.graphql-demo-lint-baseline.json"

    File.write(".graphql-demo-lint.yml", "version: 1\nschema: {sources: schema.graphql}\n")
    Dir.chdir("nested") { cli("baseline", "update") }
    assert_path_exists ".graphql-demo-lint-baseline.json"

    assert_equal [0, "Updated known.json.\n", ""], cli("baseline", "update", "--baseline", "known.json")
    assert_path_exists "known.json"
  end

  def test_a_check_that_stops_does_not_write_a_baseline
    File.write("schema.graphql", "type Query { a: Missing }\n")
    status, output, errors = cli("baseline", "update")
    assert_equal [2, "Unknown type `Missing`.\n"], [status, errors]
    assert_match(/\Aschema\.graphql:1:14: error /, output)
    refute_path_exists ".graphql-demo-lint-baseline.json"

    File.write("schema.graphql", "type Query { crash: Int }\n")
    assert_equal 3, cli("baseline", "update", "-c", strict).first
    File.write("schema.graphql", "type Query { count: Int }\n")
    assert_equal 1, cli("-c", strict).first
    assert_equal 0, cli("baseline", "update", "-c", strict).first
    assert_equal 0, cli("-c", strict).first
  end

  private

  def cli(*arguments, frozen: nil, product: DemoLint, presets: DemoLint::PRESETS, defaults: DemoLint::DEFAULTS, options: method(:add_options), stdout: StringIO.new)
    stderr = StringIO.new
    status = Core::CLI.run(product, frozen || arguments, name: "graphql-demo-lint", defaults: defaults, presets: presets,
      options: options, stdout: stdout, stderr: stderr)
    [status, stdout.string, stderr.string]
  end

  def add_options(parser, overrides, _arguments)
    sources = []
    parser.on("--schema SOURCE", "Read a schema source") { |source| sources << source }
    lambda do |arguments|
      sources.concat(arguments)
      arguments.clear
      overrides["schema"] = { "sources" => sources } unless sources.empty?
    end
  end

  def strict
    File.write("strict.yml", "version: 1\nextends: strict\n")
    "strict.yml"
  end

  def coordinates(*arguments) = cli(*arguments)[1].scan(/\((Query\.\w+)\)$/).flatten

  def path(name) = File.join(Dir.pwd, name)

  def diagnostic(id, severity, **attributes)
    Core::Diagnostic.new(rule_id: id, severity: severity, message: "#{id} problem", **attributes)
  end
end
