# frozen_string_literal: true

module GraphQL
  module LintCore
    # Puts the arguments that Relay passes to a fragment in the place of its variables, as the Relay compiler does: every
    # set of arguments makes another fragment, and an argument without a value goes away.
    class RelayArguments
      Nodes = GraphQL::Language::Nodes
      PROVIDED = "__relay_internal__pv__" # which the Relay compiler puts before the variables that the app provides itself
      private_constant :Nodes, :PROVIDED

      # The names of the fragments by those in the new document.
      attr_reader :aliases, :document

      def initialize(document)
        @fragments = document.definitions.grep(Nodes::FragmentDefinition).to_h { |fragment| [fragment.name, fragment] }
        @parameters = @fragments.transform_values { |fragment| arguments(fragment, "argumentDefinitions") }
        @labels = {}
        @aliases = {}
        @made = {}
        @provided = {}
        @active = {}
        root = fill(document.definitions.first, {})
        root = root.merge(variables: root.variables + @provided.values) if root.is_a?(Nodes::OperationDefinition)
        @document = Nodes::Document.new(definitions: [root, *@made.values])
      end

      private

      def fill(node, values)
        changes = { directives: directives(node, values) }
        changes[:arguments] = filled(node.arguments, values) if node.is_a?(Nodes::Field)
        if node.is_a?(Nodes::FragmentSpread)
          changes[:name] = fragment(node, values)
        else
          changes[:selections] = node.selections.map { |selection| fill(selection, values) }
        end
        node.merge(changes)
      end

      def directives(node, values)
        kept = node.directives.reject { |directive| %w[arguments argumentDefinitions].include?(directive.name) }
        kept.map { |directive| directive.merge(arguments: filled(directive.arguments, values)) }
      end

      def filled(arguments, values)
        arguments.filter_map do |argument|
          value = value(argument.value, values)
          argument.merge(value: value) unless value.nil?
        end
      end

      # Nothing for a variable without a value.
      def value(node, values)
        case node
        when Nodes::VariableIdentifier then values.fetch(node.name, node)
        when Nodes::InputObject then node.merge(arguments: filled(node.arguments, values))
        when Array then node.filter_map { |item| value(item, values) }
        else node
        end
      end

      # The name of the fragment for the arguments of a spread.
      def fragment(spread, outer)
        name = spread.name
        return name unless @fragments.key?(name)
        return @active[name] if @active.key?(name) # A cycle, which could pass other arguments every time

        given = filled(arguments(spread, "arguments"), outer).to_h { |argument| [argument.name, argument.value] }
        values = @parameters[name].to_h do |parameter|
          value = given[parameter.name]
          [parameter.name, value.nil? || value.is_a?(Nodes::NullValue) ? default(parameter) : value]
        end
        @labels[[name, values.transform_values { |value| Nodes::Argument.new(name: "v", value: value).to_query_string }]] ||= make(name, values)
      end

      def make(name, values)
        label = name
        if values.any?
          label = "#{name}_#{@aliases.size + 1}"
          label += "_" while @fragments.key?(label)
          @aliases[label] = name
        end
        @active[name] = label
        @made[label] = nil # which keeps the order of the fragments
        @made[label] = fill(@fragments.fetch(name), values).merge(name: label)
        @active.delete(name)
        label
      end

      def default(parameter)
        options = parameter.value.is_a?(Nodes::InputObject) ? parameter.value.arguments.to_h { |option| [option.name, option.value] } : {}
        return options["defaultValue"] unless options["provider"].is_a?(String) && options["type"].is_a?(String)

        name = PROVIDED + File.basename(options["provider"]).gsub(/\W/, "")
        @provided[name] ||= GraphQL.parse("query($#{name}: #{options["type"]}) { __typename }").definitions.first.variables.first
          .merge(line: parameter.line, col: parameter.col)
        Nodes::VariableIdentifier.new(name: name)
      end

      def arguments(node, name) = node.directives.select { |directive| directive.name == name }.flat_map(&:arguments)
    end
  end
end
