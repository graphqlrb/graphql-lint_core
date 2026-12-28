# frozen_string_literal: true

# A small product gem: it uses the core in the way that the real ones do.
module DemoLint
  Core = GraphQL::LintCore
  NAME = "graphql-demo_lint"
  VERSION = "1.2.3"
  CONFIG_FILE = ".graphql-demo-lint.yml"
  DEFAULTS = {
    "schema" => { "sources" => ["schema.graphql"], "prelude" => [], "skip_checks" => [] },
    "documents" => { "include" => ["*.gql"] }
  }.freeze
  PRESETS = {
    "recommended" => { "rules" => { "no-long-names" => "warning" } },
    "strict" => { "extends" => "recommended", "rules" => { "no-ints" => "error" } },
    "ints" => { "rules" => { "no-ints" => "info", "no-long-names" => "off" } }
  }.freeze

  class NoLongNames < Core::Rule
    id "no-long-names"
    category "style"
    default_severity :warning
    description "Keep the names of fields short."
    option :max, type: :integer, default: 6
    option :except, type: :string_list, default: []
    message :long, "`%{coordinate}` is longer than %{max} characters."

    def check(field)
      report(field, :long, max: options[:max]) if field.name.length > options[:max] && !options[:except].include?(field.name)
    end
  end

  class NoInts < Core::Rule
    id "no-ints"
    default_severity :error
    description "Use a more specific type than Int."
    docs_url "https://example.com/rules#no-ints"
    message :int, "`%{coordinate}` is an Int."
    suggestion :int, "Declare a scalar for %{coordinate}."

    def check(field)
      raise "the type is a crash" if field.name == "crash"

      report(field, :int) if field.type.named == "Int"
    end
  end

  RULES = { NoLongNames.id => NoLongNames, NoInts.id => NoInts }.freeze

  module_function

  def rules = RULES

  def examples(id) = { "no-ints" => { "invalid" => "type Query { a: Int }", "valid" => "type Query { a: ID }" } }[id]

  def run(config: nil, overrides: {})
    settings = Core::Config.load(config, defaults: DEFAULTS, presets: PRESETS, overrides: overrides, filename: CONFIG_FILE)
    Core::Config.require_extensions(settings)
    loaded = Core::SchemaLoader.load(settings["schema"]["sources"], skip_checks: settings["schema"]["skip_checks"])
    diagnostics = loaded.diagnostics.dup
    check(settings, loaded.index, diagnostics) unless loaded.fatal?
    Core::Result.new(diagnostics: diagnostics, tool: NAME, version: VERSION, config: settings, sources: loaded.sources)
  rescue Core::InputError => error
    failure("core/config-error", error, 2)
  rescue RuntimeError => error
    failure("core/internal-error", error, 3)
  end

  def check(settings, index, diagnostics)
    settings["rules"].each do |id, value|
      value = { "severity" => value } unless value.is_a?(Hash)
      next if value["severity"] == "off" || Array(settings["except"]).include?(id)

      rule = RULES.fetch(id).new(options: RULES.fetch(id).resolve_options(value.fetch("options", {})),
        severity: value["severity"], diagnostics: diagnostics)
      index.types.each_value { |type| type.fields.each_value { |field| rule.check(field) } unless type.builtin? }
    end
  end

  def failure(id, error, status)
    diagnostic = Core::Diagnostic.new(rule_id: id, severity: :error, message: error.message, fatal: status == 2)
    Core::Result.new(diagnostics: [diagnostic], tool: NAME, version: VERSION, exit_status: status)
  end
end
