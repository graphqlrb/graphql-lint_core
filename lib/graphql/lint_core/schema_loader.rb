# frozen_string_literal: true

require "open3"

module GraphQL
  module LintCore
    # @api public
    LoadedSchema = Struct.new(:schema, :document, :sources, :index, :origin, :diagnostics, keyword_init: true) do
      alias source_files sources

      def fatal_diagnostics = diagnostics.select(&:fatal?)
      def fatal? = diagnostics.any?(&:fatal?)
      def generated? = %i[ruby introspection].include?(origin)
    end

    # @api public
    class SchemaLoader
      Nodes = GraphQL::Language::Nodes
      SOURCE_KINDS = %w[sdl git ruby introspection stdin].freeze
      EXTENSIONS = [
        Nodes::SchemaExtension, Nodes::ScalarTypeExtension, Nodes::ObjectTypeExtension, Nodes::InterfaceTypeExtension,
        Nodes::UnionTypeExtension, Nodes::EnumTypeExtension, Nodes::InputObjectTypeExtension
      ].freeze
      # Unless they are off, graphql-ruby prints a warning to standard output for these errors and accepts the operation.
      LEGACY_RULES = %i[
        allow_legacy_invalid_empty_selections_on_union allow_legacy_invalid_field_conflicts
        allow_legacy_invalid_return_type_conflicts allow_legacy_invalid_variable_usages
      ].freeze
      NULL_RESOLVER = ->(*) { raise InputError, "An SDL schema is for static validation only." }

      def self.load(input, **options)
        new(**options).load(input)
      end

      def initialize(prelude: [], stdin: $stdin, skip_checks: [], emit_generated_sdl: nil,
        base_dir: Dir.pwd, repository: nil)
        @prelude, @stdin = Array(prelude), stdin
        @skip_checks, @emit = skip_checks, emit_generated_sdl
        @base_dir, @repository = base_dir, repository || base_dir
        @diagnostics = []
      end

      def load(input)
        entries = input.is_a?(Array) ? input : [input]
        specs = entries.map { |entry| specification(entry) }
        kinds = specs.map(&:first)
        if specs.empty? || (specs.size > 1 && (kinds - %w[sdl git]).any?)
          raise InputError, "A schema requires SDL/git files or one Ruby, introspection, or stdin source."
        end
        origin = kinds.first.to_sym
        preludes = @prelude.flat_map { |pattern| read_glob(pattern, prelude: true) }
        sources = (preludes + specs.flat_map { |kind, value| read_source(kind, value) }).compact.uniq(&:path)
        definitions = sources.flat_map { |source| parse(source) }
        document = Nodes::Document.new(definitions: definitions)
        loaded = LoadedSchema.new(document: document, sources: sources, origin: origin, diagnostics: @diagnostics)
        return loaded if loaded.fatal?

        index = SchemaIndex.new(document, sources)
        loaded.index = index
        Array(@skip_checks).each do |check|
          diagnostic("skipped-schema-check", "Schema check #{check} was skipped.", severity: :warning, fatal: false)
        end
        @diagnostics.concat(TypeSystem.new(document, index, skip: @skip_checks).validate)
        return loaded if loaded.fatal?

        loaded.schema = index.schema = build(without_deprecated_inputs(builder_document(document, index)))
        loaded
      rescue InputError, SystemCallError, IOError => error
        diagnostic("input-error", error.message)
        LoadedSchema.new(sources: [], diagnostics: @diagnostics)
      end

      private

      def specification(entry)
        if entry.is_a?(Class) && entry < GraphQL::Schema
          ["ruby", entry]
        elsif entry.is_a?(Hash)
          kind, value = entry.first
          kind = kind.to_s
          raise InputError, "Invalid schema source #{entry.inspect}." unless entry.size == 1 && SOURCE_KINDS.include?(kind)

          [kind, value]
        elsif entry == "-"
          ["stdin", nil]
        elsif entry.is_a?(String) && !entry.empty?
          prefix, rest = entry.split(":", 2)
          if SOURCE_KINDS.include?(prefix) && rest
            [prefix, rest]
          else
            [entry.end_with?(".json") ? "introspection" : "sdl", entry]
          end
        else
          raise InputError, "A schema source is required."
        end
      end

      def read_source(kind, value)
        case kind
        when "sdl" then read_glob(value)
        when "git" then read_git(value)
        when "stdin" then [source("-", @stdin.read, :stdin)]
        when "ruby"
          [generated_source(ruby_schema(value), :ruby, value)]
        when "introspection"
          data = JSON.parse(File.binread(File.expand_path(value, @base_dir)))
          if data.is_a?(Hash) && data.key?("__schema")
            data = { "data" => data }
          end
          schema = GraphQL::Schema.from_introspection(without_deprecated_input_values(data))
          diagnostic("limited-input", "Introspection omits most applied directives.", severity: :info, fatal: false)
          [generated_source(schema.to_definition, :introspection, value)]
        end
      rescue JSON::ParserError, KeyError, ArgumentError, TypeError, NoMethodError, GraphQL::Error => error
        raise InputError, "Cannot read #{kind} schema: #{error.message}"
      end

      def read_glob(pattern, prelude: false)
        raise InputError, "SDL path must be a string." unless pattern.is_a?(String) && !pattern.empty?
        paths = Dir.glob(pattern, base: @base_dir).select { |path| File.file?(File.expand_path(path, @base_dir)) }.sort
        raise InputError, "No SDL files match #{pattern.inspect}." if paths.empty?

        paths.map { |path| source(path, File.binread(File.expand_path(path, @base_dir)), :sdl, prelude: prelude) }
      end

      def read_git(spec)
        ref, pattern = if spec.is_a?(Hash)
          values = spec.transform_keys(&:to_s)
          values.values_at("ref", "path")
        else
          spec.to_s.split(":", 2)
        end
        if !ref.is_a?(String) || ref.empty? || ref.start_with?("-") || !pattern.is_a?(String) || pattern.empty?
          raise InputError, "Git input must use git:<ref>:<path or glob>."
        end
        commit = git("rev-parse", "--verify", "--quiet", "--end-of-options", "#{ref}^{commit}",
          silent_error: "this clone does not have the revision #{ref.inspect}. If it exists, fetch it first; " \
            "actions/checkout fetches only one commit unless `fetch-depth` is 0.").strip
        flags = File::FNM_PATHNAME | File::FNM_EXTGLOB
        files = git("ls-tree", "-r", "-z", "--name-only", commit).split("\0")
        matches = files.select { |path| File.fnmatch?(pattern, path, flags) }.sort
        raise InputError, "No paths at #{ref.inspect} match #{pattern.inspect}." if matches.empty?

        matches.map { |path| source("#{path}@#{ref}", git("show", "#{commit}:#{path}"), :git) }
      end

      def git(*args, silent_error: nil)
        text, error, status = Open3.capture3({ "GIT_NO_LAZY_FETCH" => "1" }, "git", "-C", @repository, *args, binmode: true)
        unless status.success?
          error = error.strip.force_encoding(Encoding::UTF_8).scrub
          error = silent_error if error.empty?
          error += ". This partial clone lacks the file; run `git #{args.join(" ")}` to download it." if error.include?("bad object")
          raise InputError, "Git input failed: #{error}"
        end

        text.force_encoding(Encoding::UTF_8)
      end

      def ruby_schema(spec)

        options = spec.is_a?(Hash) ? spec.transform_keys(&:to_s) : { "class" => spec }
        Array(options["require"]).each { |file| require File.expand_path(file, @base_dir) }
        schema = options["class"]
        schema = Object.const_get(schema) if schema.is_a?(String)
        unless schema.is_a?(Class) && schema < GraphQL::Schema
          raise InputError, "Ruby schema must be a GraphQL::Schema subclass."
        end

        schema.to_definition(context: options.fetch("context", {}).transform_keys(&:to_sym))
      rescue LoadError, StandardError => error
        raise InputError, "Cannot load Ruby schema: #{error.message}"
      end

      def generated_source(text, kind, value)
        label = value.is_a?(Hash) ? value["class"] || value[:class] : value
        if @emit
          File.binwrite(File.expand_path(@emit, @base_dir), text)
          source(@emit, text, kind)
        else
          source("(generated:#{label})", text, kind, generated: true)
        end
      end

      def source(path, text, kind, **options)
        SourceFile.new(path: path, text: text, kind: kind, **options)
      rescue InputError => error
        diagnostic("syntax-error", error.message, location: Location.new(path: path, line: 1, column: 1))
        nil
      end

      def parse(source)
        Parser.parse(source.parse_text, filename: source.path).definitions.reject do |node|
          case node
          when Nodes::DirectiveDefinition then standard_directive?(node)
          when Nodes::ScalarTypeDefinition then SchemaIndex::SCALARS.include?(node.name) && node.directives.empty?
          end
        end.tap do |definitions|
          stack = definitions.dup
          until stack.empty?
            node = stack.pop
            if (node.is_a?(Nodes::FieldDefinition) || node.is_a?(Nodes::InputValueDefinition)) && node.type.nil?
              diagnostic("syntax-error", "Definition `#{node.name}` requires a type.", location: source.location(node))
            end
            stack.concat(node.children)
          end
        end
      rescue GraphQL::ParseError => error
        diagnostic("syntax-error", error.message, location: source.location(error.line, error.col))
        []
      end

      # Some tools print the built-in scalars and directives. An older printer omits the locations that were added later.
      def standard_directive?(node)
        standard = SchemaIndex::STANDARD_DIRECTIVES.find { |directive| directive.name == node.name }
        standard && !node.repeatable && node.locations.any? &&
          (node.locations.map(&:name) - standard.locations.map(&:name)).empty? &&
          argument_types(node) == argument_types(standard)
      end

      def argument_types(directive)
        directive.arguments.to_h { |argument| [argument.name, argument.type&.to_query_string&.delete_suffix("!")] }
      end

      def build(document)
        schema = begin
          from_document(document)
        rescue StandardError, SystemStackError
          build_without_values(document)
        end
        LEGACY_RULES.each { |rule| schema.public_send(rule, false) if schema.respond_to?(rule) }
        schema.did_you_mean(remembered_suggestions) if schema.did_you_mean
        schema
      rescue StandardError, SystemStackError => error
        diagnostic("schema-build-error", "Cannot build schema: #{error.message}")
        nil
      end

      def from_document(document)
        GraphQL::Schema::BuildFromDefinition.from_document(GraphQL::Schema, document, default_resolve: NULL_RESOLVER)
      end

      # graphql-ruby cannot build some values that the specification allows, such as the default `[Int] = 1`. The
      # validation of operations only needs to know which inputs have a default, and none of the custom directives.
      def build_without_values(document)
        with_default = {}.compare_by_identity
        schema = from_document(without_values(document, with_default))
        fields = schema.types.values.select { |type| type.kind.fields? }.flat_map { |type| type.fields.values }
        inputs = schema.types.values.select { |type| type.kind.input_object? }
        [*fields, *inputs, *schema.directives.values].each do |owner|
          owner.arguments.each_value { |argument| argument.default_value(nil) if with_default[argument.ast_node] }
        end
        schema
      end

      def without_values(node, with_default)
        members = %i[definitions fields arguments values].select { |member| node.respond_to?(member) }
        changes = members.to_h { |member| [member, node.public_send(member).map { |child| without_values(child, with_default) }] }
        if node.respond_to?(:directives)
          changes[:directives] = node.directives.select { |applied| SchemaIndex::STANDARD_DIRECTIVES.any? { |standard| standard.name == applied.name } }
        end
        return node.merge(changes) unless node.is_a?(Nodes::InputValueDefinition)

        node.merge(**changes, default_value: nil).tap { |copy| with_default[copy] = !node.default_value.nil? }
      end

      # One removed field makes the same suggestion in every operation that selects it, and each search is slow.
      def remembered_suggestions
        found = {}
        checker = Class.new(DidYouMean::SpellChecker) do
          define_method(:initialize) do |dictionary:|
            super(dictionary: dictionary)
            @names = dictionary
          end
          # graphql-ruby changes the array that it gets.
          define_method(:correct) { |name| (found[[name, @names]] ||= super(name)).dup }
        end
        Module.new.tap { |namespace| namespace.const_set(:SpellChecker, checker) }
      end

      # graphql-ruby 2.5 ignores schema extensions, and does not find a built-in type that only an extension uses.
      def builder_document(document, index)
        definitions = document.definitions
        extensions, definitions = definitions.partition { |node| EXTENSIONS.any? { |type| node.is_a?(type) } }
        return document if extensions.empty?

        schema_extensions, type_extensions = extensions.partition { |node| node.is_a?(Nodes::SchemaExtension) }
        added = type_extensions.group_by(&:name)
        roots, definitions = definitions.partition { |node| node.is_a?(Nodes::SchemaDefinition) }
        schema_definition = Nodes::SchemaDefinition.new(
          **index.roots.transform_keys(&:to_sym), directives: (roots + schema_extensions).flat_map(&:directives)
        )
        definitions = definitions.map do |node|
          node.is_a?(Nodes::DirectiveDefinition) ? node : added.fetch(node.name, []).reduce(node) { |base, extension| extend_node(base, extension) }
        end
        Nodes::Document.new(definitions: [schema_definition, *definitions])
      end

      # graphql-ruby refuses `@deprecated` on every non-null input, also with a default value, which makes it optional.
      def without_deprecated_inputs(node)
        if node.is_a?(Nodes::InputValueDefinition)
          return node unless node.type.is_a?(Nodes::NonNullType)

          return node.merge(directives: node.directives.reject { |directive| directive.name == "deprecated" })
        end

        members = %i[definitions fields arguments].select { |member| node.respond_to?(member) }
        node.merge(members.to_h { |member| [member, node.public_send(member).map { |child| without_deprecated_inputs(child) }] })
      end

      def without_deprecated_input_values(data)
        case data
        when Array then data.map { |item| without_deprecated_input_values(item) }
        when Hash
          data = data.except("deprecationReason") if data.key?("defaultValue") && data.dig("type", "kind") == "NON_NULL"
          data.transform_values { |value| without_deprecated_input_values(value) }
        else data
        end
      end

      def extend_node(node, extension)
        members = %i[directives interfaces fields values types].select { |member| node.respond_to?(member) }
        node.merge(members.to_h { |member| [member, node.public_send(member) + extension.public_send(member)] })
      end

      def diagnostic(key, message, severity: :error, location: nil, fatal: true)
        @diagnostics << Diagnostic.new(rule_id: "core/#{key}", severity: severity,
          message: message, location: location, fatal: fatal)
      end
    end
  end
end
