# frozen_string_literal: true

module GraphQL
  module LintCore
    class OperationValidator
      CODE_MAP = {
        "undefinedField" => "fields-on-correct-type",
        "argumentNotAccepted" => "known-argument-names",
        "argumentNotUnique" => "unique-argument-names",
        "argumentLiteralsIncompatible" => "value-literals-of-correct-type",
        "missingRequiredInputObjectAttribute" => "value-literals-of-correct-type",
        "defaultValueInvalidType" => "value-literals-of-correct-type",
        "defaultValueInvalidOnNonNullVariable" => "value-literals-of-correct-type",
        "missingRequiredArguments" => "provided-required-arguments",
        "undefinedDirective" => "known-directives",
        "directiveCannotBeApplied" => "known-directives",
        "directiveNotUniqueForLocation" => "unique-directives-per-location",
        "selectionMismatch" => "scalar-leafs",
        "fieldConflict" => "overlapping-fields-can-be-merged",
        "cannotSpreadFragment" => "possible-fragment-spread",
        "undefinedType" => "known-type-names",
        "infiniteLoop" => "no-fragment-cycles",
        "anonymousFragment" => "executable-definitions",
        "fragmentOnNonCompositeType" => "fragments-on-composite-type",
        "inputFieldNotUnique" => "unique-input-field-names",
        "missingQueryConfiguration" => "known-operation-types",
        "missingMutationConfiguration" => "known-operation-types",
        "missingSubscriptionConfiguration" => "known-operation-types",
        "queryContainsSchemaDefinitions" => "executable-definitions",
        "notSingleSubscription" => "one-field-subscriptions",
        "invalidOneOfInputObject" => "one-of-input-objects",
        "uniquelyNamedOperations" => "lone-anonymous-operation",
        "variableNotUnique" => "unique-variable-names",
        "variableMismatch" => "variables-in-allowed-position",
        "variableRequiresValidType" => "variables-are-input-types",
        "variableNotUsed" => "no-unused-variables",
        "variableNotDefined" => "no-undefined-variables"
      }.freeze
      DOCUMENT_RULES = %w[spec/known-fragment-names spec/no-fragment-cycles spec/executable-definitions spec/lone-anonymous-operation].freeze
      RULE_IDS = ((CODE_MAP.values.uniq + ["other"]).map { |name| "spec/#{name}" } | DOCUMENT_RULES).freeze

      EXCLUDED_RULES = [
        GraphQL::StaticValidation::FragmentNamesAreUnique,
        GraphQL::StaticValidation::FragmentsAreUsed,
        GraphQL::StaticValidation::FragmentsAreFinite
      ].freeze

      module OneOfVariableGuard
        include GraphQL::StaticValidation::OneOfInputObjectsAreValid

        private

        def validate_one_of_input_object(ast_node, context, parent_type)
          value = ast_node.arguments.first.value if ast_node.arguments.one?
          if value.is_a?(GraphQL::Language::Nodes::VariableIdentifier) && !@declared_variables.key?(value.name)
            # Older graphql-ruby dereferences the missing variable before the variable rule can report it.
            return
          end

          super
        end
      end

      # GraphQL-Ruby accepts the spread of a fragment on a union anywhere.
      module UnionSpreadsArePossible
        include GraphQL::StaticValidation::FragmentSpreadsArePossible

        Union = Data.define(:unwrap) do
          def kind = GraphQL::TypeKinds::INTERFACE
          def graphql_name = unwrap.graphql_name
        end

        private

        def validate_fragment_in_scope(parent_type, child_type, *)
          super(parent_type, child_type.kind.union? ? Union.new(child_type) : child_type, *)
        end
      end

      # The default warden hides types that no root type leads to, and validation then says that they do not exist. The
      # specification also has the built-in scalars in every schema, but GraphQL-Ruby only in those that use them.
      class AllTypes < GraphQL::Schema::Warden::NullWarden
        def get_type(name) = super || GraphQL::Schema::BUILT_IN_TYPES[name]
      end

      VALIDATION_RULES = (GraphQL::StaticValidation::ALL_RULES - EXCLUDED_RULES).map do |rule|
        if rule == GraphQL::StaticValidation::FragmentSpreadsArePossible
          UnionSpreadsArePossible
        elsif rule == GraphQL::StaticValidation::OneOfInputObjectsAreValid &&
            Gem::Version.new(GraphQL::VERSION) < Gem::Version.new("2.6.16")
          OneOfVariableGuard
        else
          rule
        end
      end.freeze

      def initialize(loaded_schema, timeout: 5, max_errors: 100)
        @schema = loaded_schema.schema
        @timeout = timeout
        @max_errors = max_errors
        @warden = AllTypes.new(context: GraphQL::Query::NullContext.instance, schema: @schema)
        # A schema that defines them describes what the client resolves, too.
        @client_directives = ClientDirectives::NAMES - @schema.directives.keys
        @relay_directives = (ClientDirectives::NAMES | ClientDirectives::RELAY_NAMES) - @schema.directives.keys
        @client_directive = /@(?:#{Regexp.union(@client_directives)})\b/
        @client_sources = {}.compare_by_identity
        @validator = GraphQL::StaticValidation::Validator.new(schema: @schema,
          rules: VALIDATION_RULES)
        @merge_validator = GraphQL::StaticValidation::Validator.new(schema: @schema,
          rules: [GraphQL::StaticValidation::FieldsWillMerge])
      end

      def validate(document_set)
        groups = document_set.units.flat_map { |unit| validate_unit(unit) }.group_by do |diagnostic|
          [diagnostic.rule_id, diagnostic.location&.path, diagnostic.location&.line,
            diagnostic.location&.column, diagnostic.message]
        end
        groups.values.map do |diagnostics|
          first = diagnostics.first
          Diagnostic.new(rule_id: first.rule_id, severity: first.severity, message: first.message,
            message_key: first.message_key, location: first.location, related: first.related,
            operations: diagnostics.flat_map(&:operations).uniq, data: first.data, suggestion: first.suggestion)
        end.sort_by(&:sort_key)
      end

      def validate_unit(unit)
        document, aliases = sent_document(unit)
        return [] unless document

        errors = run(@validator, document)
        errors = run(@merge_validator, in_operation(document)) if errors.empty? && !unit.operation
        unused, others = errors.partition { |error| error.dig("extensions", "code") == "variableNotUsed" }
        unused = unit.dynamic ? [] : really_unused(unused, unit.document) if unused.any?
        found = (others + unused).map { |error| diagnostic(error, unit, aliases) }
        found.uniq { |item| [item.rule_id, item.message, item.location] } # The same fragment, with other arguments
      end

      private

      def run(validator, document)
        query = GraphQL::Query.new(@schema, document: document, warden: @warden)
        validator.validate(query, timeout: @timeout, max_errors: @max_errors).fetch(:errors).map(&:to_h)
      end

      # GraphQL-Ruby compares the fields that operations select, and not those of a fragment that no operation uses.
      def in_operation(document)
        fragment = document.definitions.first
        nodes = GraphQL::Language::Nodes
        selection = nodes::InlineFragment.new(type: fragment.type, selections: fragment.selections)
        operation = nodes::OperationDefinition.new(operation_type: "query", selections: [selection])
        document.merge(definitions: [operation, *document.definitions])
      end

      # The document, and the names of the fragments that are renamed in it.
      def sent_document(unit)
        if unit.relay?
          filled = RelayArguments.new(unit.document)
          aliases = filled.aliases.transform_values { |name| unit.fragment_aliases.fetch(name, name) }
          return [ClientDirectives.new(filled.document, @relay_directives).document, unit.fragment_aliases.merge(aliases)]
        end

        marked = [unit.definition, *unit.fragments].any? do |definition|
          @client_sources.fetch(definition.source) { |source| @client_sources[source] = source.text.match?(@client_directive) }
        end
        [marked ? ClientDirectives.new(unit.document, @client_directives).document : unit.document, unit.fragment_aliases]
      end

      # The validator skips what is below an unknown field, and calls the variables there unused. An unknown fragment may use any,
      # and so may an expression in a template.
      def really_unused(errors, document)
        nodes = [document]
        nodes.each { |node| nodes.concat(node.children) }
        fragments = nodes.grep(GraphQL::Language::Nodes::FragmentDefinition).map(&:name)
        return [] if nodes.grep(GraphQL::Language::Nodes::FragmentSpread).any? { |spread| !fragments.include?(spread.name) }

        used = nodes.grep(GraphQL::Language::Nodes::VariableIdentifier).map(&:name)
        errors.reject { |error| used.include?(error.dig("extensions", "variableName")) }
      end

      def restore_fragment_names(value, matcher, aliases)
        case value
        when String then value.gsub(matcher) { |label| aliases.fetch(label) }
        when Array then value.map { |item| restore_fragment_names(item, matcher, aliases) }
        when Hash then value.transform_values { |item| restore_fragment_names(item, matcher, aliases) }
        else value
        end
      end

      def diagnostic(error, unit, aliases)
        unless aliases.empty?
          matcher = /\b(?:#{Regexp.union(aliases.keys)})\b/
          error = restore_fragment_names(error, matcher, aliases)
        end
        extensions = error.fetch("extensions", {})
        code = extensions["code"]
        timeout = code == "validationTimeout"
        locations = error.fetch("locations", []).map do |position|
          filename = position["filename"] || unit.definition.path
          source = unit.sources[filename]
          source&.location(position["line"], position["column"]) ||
            Location.new(path: filename, line: position["line"], column: position["column"])
        end
        location, *related = locations.uniq
        Diagnostic.new(rule_id: timeout ? "core/validation-timeout" : "spec/#{CODE_MAP.fetch(code, 'other')}",
          severity: timeout ? :warning : :error, message: error.fetch("message"),
          message_key: code || "other", location: location || unit.definition.location,
          related: related.map { |other| { location: other, message: "Related document location" } },
          operations: unit.operation ? [unit.operation.display_name] : [],
          data: { code: code, path: error["path"], extensions: extensions },
          suggestion: timeout ? "Increase the validation timeout." : "Update the document to satisfy the GraphQL validation rule.")
      end
    end
  end
end
