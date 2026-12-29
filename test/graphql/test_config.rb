# frozen_string_literal: true

require_relative "../test_helper"
require "tmpdir"

class TestConfig < Minitest::Test
  Core = GraphQL::LintCore
  FILE = ".product.yml"

  def setup
    @start = Dir.pwd
    @directory = Dir.mktmpdir
    Dir.chdir(@directory)
    @root = Dir.pwd
  end

  def teardown
    Dir.chdir(@start)
    FileUtils.remove_entry(@directory)
  end

  def test_the_common_defaults
    assert_equal({
      "version" => 1, "require" => [], "fail_level" => "error", "rules" => {}, "ignore" => [],
      "suppression" => { "require_reason" => false, "report_unused" => "off" }, "schema" => nil
    }, load(nil, defaults: { schema: nil }))
  end

  def test_accepts_each_documented_setting
    [
      { version: 1, max_warnings: 0, fail_level: "info", baseline: "known.json", require: ["set"] },
      { max_warnings: 3, git: { repository: "." } }, { git: {} }, { format: "json" }, { format: ["json", "text:a", "sarif:b:c"] },
      { suppression: { require_reason: true, report_unused: "info" } }, { suppression: { report_unused: "warning" } },
      { rules: { a: true, b: false, c: "off", d: "info", e: :error, f: {} } },
      { rules: { a: { severity: "off", options: { max: 1 }, exclude: ["Old.*"] }, b: { severity: "error" }, c: { exclude: [] } } },
      { ignore: [{ rule: "a", reason: "Old.", path: "b" }, { rule: "a", reason: "Old.", coordinate: "b", operation: "c" }] }
    ].each do |settings|
      expected = Core::Config.stringify(settings)
      assert_equal expected.reject { |key, _| key == "suppression" }, load(settings).slice(*(expected.keys - ["suppression"]))
      assert_equal expected.fetch("suppression", {}), load(settings)["suppression"].slice(*expected.fetch("suppression", {}).keys)
    end
  end

  def test_names_the_setting_that_is_wrong
    entry = { rule: "a", reason: "Old.", path: "b" }
    {
      { version: 2 } => "version must be 1.",
      { require: "a.rb" } => "require must be a list of strings.",
      { require: [1] } => "require must be a list of strings.",
      { baseline: 1 } => "baseline must be a string.",
      { fail_level: "off" } => "fail_level must be one of error, warning, info.",
      { max_warnings: -1 } => "max_warnings must be a non-negative integer.",
      { max_warnings: 1.0 } => "max_warnings must be a non-negative integer.",
      { format: [1] } => "format must be a list of strings.",
      { format: "xml:a" } => "format must be one of text, compact, json, github, sarif, markdown.",
      { rules: [] } => "rules must be a mapping.",
      { rules: { a: "fatal" } } => "rules.a must be one of error, warning, info, off.",
      { rules: { a: { severity: "fatal" } } } => "rules.a.severity must be one of error, warning, info, off.",
      { rules: { a: { level: "info" } } } => "Unknown setting rules.a.level.",
      { rules: { a: { options: [] } } } => "rules.a.options must be a mapping.",
      { rules: { a: { exclude: "b" } } } => "rules.a.exclude must be a list of strings.",
      { ignore: {} } => "ignore must be an array.",
      { ignore: ["a"] } => "ignore.0 must be a mapping.",
      { ignore: [entry, entry.merge(file: "b")] } => "Unknown setting ignore.1.file.",
      { ignore: [entry.merge(rule: " ")] } => "ignore.0.rule must be a non-empty string.",
      { ignore: [entry.merge(reason: nil)] } => "ignore.0.reason must be a non-empty string.",
      { ignore: [entry.reject { |key, _| key == :path }] } => "ignore.0 requires path, coordinate, or operation.",
      { ignore: [entry.merge(operation: 1)] } => "ignore.0.operation must be a non-empty string.",
      { ignore: [entry.merge(coordinate: "")] } => "ignore.0.coordinate must be a non-empty string.",
      { suppression: "off" } => "suppression must be a mapping.",
      { suppression: { reason: true } } => "Unknown setting suppression.reason.",
      { suppression: { require_reason: "yes" } } => "suppression.require_reason must be one of true, false.",
      { suppression: { report_unused: "error" } } => "suppression.report_unused must be one of off, info, warning.",
      { git: "." } => "git must be a mapping.",
      { git: { path: "." } } => "Unknown setting git.path.",
      { git: { repository: 1 } } => "git.repository must be a string.",
      { extends: { a: 1 } } => "extends must be a preset name, path, or list.",
      { extends: [1] } => "extends must be a list of strings.",
      { max_warning: 1 } => 'Unknown setting max_warning. Did you mean "max_warnings"?',
      { zzz: 1 } => "Unknown setting zzz."
    }.each do |settings, message|
      assert_equal "Configuration: #{message}", error { load(settings) }, settings.inspect
      next if settings.key?(:extends)

      assert_equal "Configuration: #{message}", error { load(nil, overrides: settings) }, settings.inspect
    end
    assert_equal "Configuration: Unknown setting typo.", error { load(nil, presets: { "recommended" => { "typo" => 1 } }) }
  end

  def test_a_product_can_disallow_common_settings
    [{ input: { "rules" => {} } }, { input: {}, overrides: { "rules" => {} } }, { input: "file.yml" }].each do |options|
      write("base.yml", "version: 1\nrules: {}\n")
      write("file.yml", "version: 1\nextends: base.yml\n")
      message = error { load(options.fetch(:input), overrides: options.fetch(:overrides, {}), disallow: %w[rules baseline]) }
      assert_match(/\A(Configuration|file\.yml): Unknown setting rules\.\z/, message)
    end

    write(".product-baseline.json", "{}")
    refute load({}, filename: FILE, disallow: ["baseline"]).key?("baseline")
  end

  def test_file_errors_start_with_the_file
    write("base.yml", "- a\n")
    {
      "- a\n" => /\Afile\.yml: Expected a YAML mapping\.\z/,
      "a: [\n" => /\Afile\.yml: \(file\.yml\): did not find/,
      "version: 1\nrules: &a {}\nignore: *a\n" => /\Afile\.yml: Alias parsing was not enabled/,
      "version: 1\nrules: !ruby/object:Object {}\n" => /\Afile\.yml: Tried to load unspecified class: Object/,
      "rules: {}\n" => /\Afile\.yml: version is required\. Add "version: 1"\.\z/,
      "version: 1\nextend: a\n" => /\Afile\.yml: Unknown setting extend\. Did you mean "extends"\?\z/,
      "version: 1\nextends: base.yml\n" => /\Afile\.yml: Expected a YAML mapping\.\z/,
      "version: 1\nextends: file.yml\n" => /\Afile\.yml: Circular extends at #{Regexp.escape(at("file.yml"))}\.\z/
    }.each do |text, message|
      write("file.yml", text)
      assert_match message, error { load("file.yml") }
    end
    assert_match(/\Amissing\.yml: No such file/, error { load("missing.yml") })
    assert_match(/\Amissing\.yml: No such file/, error { load(Pathname("missing.yml")) })

    write(FILE, "version: 2\n")
    assert_equal "#{at(FILE)}: version must be 1.", error { load(nil, filename: FILE) }
  end

  def test_files_and_presets_that_extend_each_other
    write("one.yml", "version: 1\nextends: two.yml\n")
    write("two.yml", "version: 1\nextends: three.yml\n")
    write("three.yml", "version: 1\nextends: two.yml\n")
    assert_equal "one.yml: Circular extends at #{at("two.yml")}.", error { load("one.yml") }

    presets = { "a" => { "extends" => "b" }, "b" => { "extends" => ["a"] } }
    assert_equal 'Configuration: Circular preset extends at "a".', error { load({ extends: "a" }, presets: presets) }
  end

  def test_later_entries_win
    presets = {
      "recommended" => { rules: { a: "warning", b: "warning" } },
      "strict" => { "extends" => "recommended", "rules" => { "b" => "error", "c" => { "severity" => "info", "options" => { "max" => 1 } } } }
    }
    rules = ->(input, **options) { load(input, presets: presets, **options)["rules"] }
    assert_equal({ "a" => "warning", "b" => "warning" }, rules.call(nil))
    assert_equal({}, rules.call(nil, defaults: { extends: [] }))
    assert_equal({}, rules.call({ extends: [] }))

    nested = { "severity" => "info", "options" => { "max" => 1 } }
    assert_equal({ "a" => "warning", "b" => "error", "c" => nested }, rules.call({ extends: "strict" }))
    assert_equal({ "a" => "warning", "b" => "warning", "c" => nested }, rules.call({ extends: %w[strict recommended] }))

    write("base.yml", "version: 1\nrules: {a: error, 404: info}\n")
    assert_equal({ "a" => "error", "b" => "error", "c" => nested, "404" => "info" }, rules.call({ extends: %w[strict base.yml] }))
    assert_equal({ "a" => "error", "404" => "info" }, rules.call({ extends: "base.yml" }))

    result = rules.call({ extends: "strict", rules: { a: { exclude: ["Old"] }, b: { severity: "info" }, c: "off" } })
    assert_equal({ "a" => { "exclude" => ["Old"], "severity" => "warning" }, "b" => { "severity" => "info" }, "c" => "off" }, result)
    assert_equal nested.merge("severity" => "error"), rules.call({ extends: "strict" }, overrides: { rules: { c: "error" } })["c"]
  end

  def test_searches_from_the_directory_up_to_the_git_root
    FileUtils.mkdir_p("repository/.git")
    FileUtils.mkdir_p("repository/app/models")
    write(FILE, "version: 1\nfail_level: info\n")
    level = ->(directory) { Dir.chdir(directory) { load(nil, filename: FILE)["fail_level"] } }
    assert_equal "info", level.call(".")
    assert_equal "error", level.call("repository/app/models")

    write("repository/#{FILE}", "version: 1\nfail_level: warning\n")
    assert_equal "warning", level.call("repository/app/models")
    assert_equal "warning", level.call("repository")
    assert_equal at("repository/#{FILE}"), Dir.chdir("repository/app") { Core::Config.find(FILE) }
    assert_equal "error", load({}, filename: FILE)["fail_level"]
    assert_equal "error", load(nil)["fail_level"]
  end

  def test_uses_the_baseline_next_to_the_file_when_there_is_one
    Dir.mkdir("app")
    write("app/file.yml", "version: 1\n")
    baseline = ->(input, **options) { load(input, filename: FILE, **options)["baseline"] }
    assert_nil baseline.call("app/file.yml")

    write("app/.product-baseline.json", "{}")
    assert_equal at("app/.product-baseline.json"), baseline.call("app/file.yml")
    assert_nil baseline.call({})
    assert_nil load("app/file.yml")["baseline"]

    write(".product-baseline.json", "{}")
    assert_equal at(".product-baseline.json"), baseline.call({})
    assert_equal at(".product-baseline.json"), baseline.call(nil)
    assert_equal "other.json", baseline.call({ baseline: "other.json" })
    assert_nil baseline.call(nil, overrides: { baseline: nil })
  end

  def test_paths_in_a_file_are_relative_to_its_directory
    Dir.mkdir("app")
    absolute = ->(path) { File.expand_path(path, at("app")) }
    {
      "schema: a.graphql" => absolute.("a.graphql"),
      "schema: sdl:a.graphql" => "sdl:#{absolute.("a.graphql")}",
      "schema: introspection:b:a.json" => "introspection:#{absolute.("b:a.json")}",
      "schema: other:a.graphql" => absolute.("other:a.graphql"),
      "schema: sdl" => absolute.("sdl"),
      "schema: '-'" => "-",
      "schema: stdin:a" => "stdin:a",
      "schema: ruby:App::Schema" => "ruby:App::Schema",
      "schema:" => nil,
      "schema: 1" => 1,
      "schema: [a.graphql, '-', {sdl: b.graphql}, {introspection: 1}]" =>
        [absolute.("a.graphql"), "-", { "sdl" => absolute.("b.graphql") }, { "introspection" => 1 }],
      "schema: {ruby: {class: App, require: [app.rb, lib/b.rb]}}" =>
        { "ruby" => { "class" => "App", "require" => [absolute.("app.rb"), absolute.("lib/b.rb")] } },
      "schema: {ruby: {class: App}}" => { "ruby" => { "class" => "App" } },
      "schema: {ruby: App}" => { "ruby" => "App" },
      "schema: {sources: [a.graphql, ruby:App], prelude: [b.graphql], skip_checks: [TS-01]}" =>
        { "sources" => [absolute.("a.graphql"), "ruby:App"], "prelude" => [absolute.("b.graphql")], "skip_checks" => ["TS-01"] },
      "schema: {sources: a.graphql}" => { "sources" => [absolute.("a.graphql")] },
      "schema: {prelude: b.graphql}" => { "prelude" => absolute.("b.graphql") },
      "schema: {skip_checks: [TS-01]}" => { "skip_checks" => ["TS-01"] },
      "documents: [a/*.gql, b.gql]" => [absolute.("a/*.gql"), absolute.("b.gql")],
      "documents: {include: [a.gql], exclude: [b.gql]}" => { "include" => [absolute.("a.gql")], "exclude" => [absolute.("b.gql")] },
      "documents: {include: [a.gql]}" => { "include" => [absolute.("a.gql")] },
      "documents: a.gql" => absolute.("a.gql"),
      "documents: 1" => 1,
      "schema: {sources: {sdl: a.graphql}}" => { "sources" => [{ "sdl" => absolute.("a.graphql") }] },
      "schema: {sources: , emit_generated_sdl: a.graphql}" => { "sources" => [], "emit_generated_sdl" => absolute.("a.graphql") },
      "emit_generated_sdl: a.graphql" => absolute.("a.graphql"),
      "emit_generated_sdl: " => nil,
      "rules: {a: {exclude: [legacy/**, Query.a, 'User.*']}, b: {severity: error}, c: warning}" =>
        { "a" => { "exclude" => [absolute.("legacy/**"), "Query.a", "User.*"] }, "b" => { "severity" => "error" }, "c" => "warning" },
      "baseline: a.json" => absolute.("a.json"),
      "require: [set, ./b, ../c.rb, d.rb]" => ["set", absolute.("b"), absolute.("../c.rb"), absolute.("d.rb")],
      "format: [json, 'text:a.txt', 'sarif:b:c.sarif']" => ["json", "text:#{absolute.("a.txt")}", "sarif:#{absolute.("b:c.sarif")}"],
      "format: json" => ["json"],
      "git: {repository: ../other}" => { "repository" => absolute.("../other") },
      "git: {}" => {}
    }.each do |text, expected|
      write("app/file.yml", "version: 1\n#{text}\n")
      actual = load("app/file.yml", defaults: { schema: nil, documents: nil, emit_generated_sdl: nil })
      expected.nil? ? assert_nil(actual[text[/\A\w+/]]) : assert_equal(expected, actual[text[/\A\w+/]], text)
      refute actual.key?("git"), text unless text.start_with?("git")

      Dir.chdir("app") do
        unchanged = Psych.safe_load(text).fetch(text[/\A\w+/])
        actual = load("file.yml", defaults: { schema: nil, documents: nil, emit_generated_sdl: nil })[text[/\A\w+/]]
        unchanged.nil? ? assert_nil(actual) : assert_equal(unchanged, actual, text)
      end
    end
  end

  def test_off_needs_no_quotes_in_a_file
    write("file.yml", "version: 1\nrules: {a: off, b: {severity: off}, c: {options: {}}, d: {severity: error}}\nsuppression: {report_unused: off}\n")
    settings = load("file.yml")
    assert_equal({ "a" => false, "b" => { "severity" => "off" }, "c" => { "options" => {} }, "d" => { "severity" => "error" } }, settings["rules"])
    assert_equal({ "require_reason" => false, "report_unused" => "off" }, settings["suppression"])

    write("file.yml", "version: 1\nsuppression: {report_unused: info}\n")
    assert_equal "info", load("file.yml").dig("suppression", "report_unused")
    write("file.yml", "version: 1\nsuppression: off\n")
    assert_equal "file.yml: suppression must be a mapping.", error { load("file.yml") }
  end

  def test_ignored_paths_are_relative_to_the_file
    Dir.mkdir("app")
    write("app/file.yml", <<~YAML)
      version: 1
      ignore:
        - {rule: a, reason: Old., path: "legacy/**"}
        - {rule: a, reason: Old., coordinate: Query.a}
    YAML
    assert_equal [at("app/legacy/**"), nil], load("app/file.yml")["ignore"].map { |entry| entry["path"] }
  end

  def test_wrong_types_in_another_directory_are_the_same_errors
    Dir.mkdir("app")
    {
      "ignore: [a]" => "ignore.0 must be a mapping.",
      "ignore: [{rule: a, reason: b, path: 1}]" => "ignore.0.path must be a non-empty string.",
      "rules: [a]" => "rules must be a mapping.",
      "rules: {a: {exclude: b/c}}" => "rules.a.exclude must be a list of strings.",
      "rules: {a: {exclude: [1]}}" => "rules.a.exclude must be a list of strings.",
      "require: a.rb" => "require must be a list of strings.",
      "require: [1]" => "require must be a list of strings.",
      "baseline: [a]" => "baseline must be a string.",
      "format: [1]" => "format must be a list of strings.",
      "git: a" => "git must be a mapping.",
      "git: {repository: [a]}" => "git.repository must be a string."
    }.each do |text, message|
      write("app/file.yml", "version: 1\n#{text}\n")
      assert_equal "app/file.yml: #{message}", error { load("app/file.yml") }, text
    end
  end

  def test_git_sources_read_the_repository_of_the_file
    Dir.mkdir("app")
    repository = ->(text) do
      write("app/file.yml", "version: 1\n#{text}\n")
      load("app/file.yml", defaults: { schema: nil, old: nil, new: nil }).slice("git", "schema")
    end
    assert_equal({ "git" => { "repository" => at("app") }, "schema" => "git:main:a.graphql" }, repository.("schema: git:main:a.graphql"))
    assert_equal({ "git" => { "repository" => at("app") }, "schema" => { "git" => { "ref" => "main", "path" => "a.graphql" } } },
      repository.("schema: {git: {ref: main, path: a.graphql}}"))
    assert_equal({ "git" => { "repository" => at("app") }, "schema" => { "git" => "main:a.graphql" } }, repository.("schema: {git: 'main:a.graphql'}"))
    assert_equal({ "repository" => at("app") }, repository.("old: git:main:a.graphql")["git"])
    assert_equal({ "repository" => at("app") }, repository.("new: git:main:a.graphql")["git"])
    assert_equal({ "repository" => at("app/other") }, repository.("schema: git:main:a.graphql\ngit: {repository: other}")["git"])
    assert_equal({}, repository.("schema: git:main:a.graphql\ngit: {}")["git"])
  end

  def test_loads_extensions_by_path_or_name
    write("./local.rb", "TestConfig.loaded << :local\n")
    write("dotted.rb", "TestConfig.loaded << :dotted\n")
    write("broken.rb", "raise 'no'\n")
    Core::Config.require_extensions("require" => ["local.rb", "./dotted", "set"])
    assert_equal %i[local dotted], self.class.loaded
    Core::Config.require_extensions({})

    assert_equal "Cannot load extension: no", error { Core::Config.require_extensions("require" => ["broken.rb"]) }
    assert_match(/\ACannot load extension: cannot load such file -- .*missing/, error { Core::Config.require_extensions("require" => ["./missing"]) })
  end

  def self.loaded = (@loaded ||= [])

  private

  def load(input, defaults: {}, **options) = Core::Config.load(input, defaults: defaults, **options)

  def error(&block) = assert_raises(Core::InputError, &block).message

  def at(path) = File.expand_path(path, @root)

  def write(path, text) = File.write(path, text)
end
