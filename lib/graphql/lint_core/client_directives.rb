# frozen_string_literal: true

module GraphQL
  module LintCore
    # What Apollo Client or Relay sends of an operation: without the parts marked with @client, which Apollo Client resolves
    # itself, and without the other directives of the client. Follows removeDirectivesFromDocument of Apollo Client.
    class ClientDirectives
      Nodes = GraphQL::Language::Nodes
      NAMES = %w[client connection nonreactive unmask].freeze
      # Those in relay-extensions.graphql of the Relay compiler. RelayArguments takes care of the last two.
      RELAY_NAMES = %w[
        alias appendEdge appendNode assignable catch connection dangerously_unaliased_fixme deleteEdge deleteRecord
        DEPRECATED__relay_ignore_unused_variables_error exec_time_resolvers inline match module no_inline preloadable
        prependEdge prependNode raw_response_type refetchable relay relay_test_operation required stream_connection
        throwOnFieldError updatable waterfall argumentDefinitions arguments
      ].freeze
      RELAY_FIELD = "__id" # of every type, in the store of Relay
      CONDITIONS = { "include" => false, "skip" => true }.freeze # with which the Relay compiler leaves out a selection
      private_constant :Nodes, :RELAY_FIELD, :CONDITIONS

      # The names are those of the directives that the schema does not define.
      def initialize(document, names)
        @names = names
        @relay = names.include?("relay")
        @definition, *fragments = document.definitions
        @fragments = fragments.to_h { |fragment| [fragment.name, fragment] }
        @sent = {}
      end

      # Nothing when all of the operation stays in the client.
      def document
        definition = strip(@definition)
        return if definition.nil?

        definitions = [definition, *reachable(definition)]
        if definition.is_a?(Nodes::OperationDefinition)
          dropped = variables([@definition, *@fragments.values]) - variables(definitions)
          definitions[0] = definition.merge(variables: definition.variables.reject { |variable| dropped.include?(variable.name) })
        end
        Nodes::Document.new(definitions: definitions)
      end

      private

      def strip(node)
        directives = node.directives.reject { |directive| @names.include?(directive.name) }
        return node.merge(directives: directives) if node.is_a?(Nodes::FragmentSpread)

        kept = node.selections.reject { |selection| client?(selection) }
        return if node.is_a?(Nodes::FragmentDefinition) && kept.size < node.selections.size && kept.all? { |item| typename?(item) }

        selections = kept.filter_map { |selection| strip(selection) unless dropped?(selection) }
        if selections.empty? && !node.selections.empty?
          return if node.is_a?(Nodes::OperationDefinition)

          selections = [Nodes::Field.new(name: "__typename", line: node.line, col: node.col)] # which Apollo Client adds
        end
        node.merge(selections: selections, directives: directives)
      end

      def client?(selection) = @names.include?("client") && selection.directives.any? { |directive| directive.name == "client" }
      def typename?(selection) = selection.is_a?(Nodes::Field) && selection.name == "__typename"

      def dropped?(selection)
        return true if @relay && (never?(selection) || (selection.is_a?(Nodes::Field) && selection.name == RELAY_FIELD))

        selection.is_a?(Nodes::FragmentSpread) && @fragments.key?(selection.name) && fragment(selection.name).nil?
      end

      def never?(selection)
        selection.directives.any? do |directive|
          CONDITIONS.key?(directive.name) && directive.arguments.any? { |argument| argument.value == CONDITIONS[directive.name] }
        end
      end

      def fragment(name)
        @sent.fetch(name) do
          @sent[name] = @fragments.fetch(name) # for a cycle
          @sent[name] = strip(@fragments.fetch(name))
        end
      end

      def reachable(definition)
        names = spreads(definition)
        names.each { |name| names.concat(spreads(fragment(name)) - names) }
        names.map { |name| fragment(name) }
      end

      def spreads(node) = descendants(node).grep(Nodes::FragmentSpread).map(&:name).uniq & @fragments.keys

      def variables(nodes) = nodes.flat_map { |node| descendants(node) }.grep(Nodes::VariableIdentifier).map(&:name).uniq

      def descendants(node)
        nodes = [node]
        nodes.each { |parent| nodes.concat(parent.children) }
      end
    end
  end
end
