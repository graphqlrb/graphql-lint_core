# frozen_string_literal: true

module GraphQL
  module LintCore
    module Documents
      class DocumentSource
        def each_document
          raise NotImplementedError
        end
      end

      class FileSource < DocumentSource
        FLAGS = File::FNM_PATHNAME | File::FNM_EXTGLOB
        EXTENSIONS = [".graphql", ".gql", *TemplateLiterals::EXTENSIONS].freeze

        def initialize(include:, exclude: [])
          @included = Array(include)
          @excluded = Array(exclude)
        end

        def each_document
          paths = @included.flat_map { |pattern| Dir.glob(pattern) }
          paths.map { |path| path.tr("\\", "/") }.uniq.sort.each do |path|
            next unless EXTENSIONS.include?(File.extname(path)) && File.file?(path)
            next if @excluded.any? { |pattern| File.fnmatch?(pattern, path, FLAGS) }

            yield path, File.binread(path)
          end
        rescue SystemCallError => error
          raise InputError, error.message
        end
      end

      class Definition
        attr_reader :node, :source, :ordinal
        attr_accessor :display_name

        def initialize(node, source, ordinal)
          @node = node
          @source = source
          @ordinal = ordinal
        end

        def path = source.path
        def name = node.name
        def kind = operation? ? node.operation_type : "fragment"
        def operation? = node.is_a?(GraphQL::Language::Nodes::OperationDefinition)
        def fragment? = !operation?

        # Whether the Relay compiler reads the file.
        def relay? = source.relay?

        def location = source.location(node.line, node.col)
      end

      Document = Data.define(:source, :definitions) do
        def path = source.path
        def location = source.location(1, 1)
      end

      Unit = Data.define(:definition, :document, :fragments, :sources, :fragment_aliases, :dynamic) do
        def operation = definition.operation? ? definition : nil
        def relay? = [definition, *fragments].any?(&:relay?)
      end

      class DocumentSet
        IMPORT = /^[ \t]*#[ \t]*import[ \t]+["']([^"'\n]+)["']/
        CACHE_ACCESS = /\b(?:read|write|update|watch)Fragment\b/ # methods of Apollo Client that take a fragment
        # What the Relay compiler adds to operations: the id of every object, node(id:) for @refetchable, and the pages of @connection
        RELAY_ADDS = /\.(?:id|node|cursor|pageInfo)\b|\APageInfo\b/
        private_constant :IMPORT, :CACHE_ACCESS, :RELAY_ADDS

        attr_reader :documents, :operations, :fragments, :diagnostics, :sources, :units, :spreads

        def initialize(documents, fragment_resolution: "global", aliases: {})
          @resolution = fragment_resolution.to_s
          unless %w[global same_file].include?(@resolution)
            raise ConfigError, "documents.fragment_resolution must be global or same_file."
          end
          unless aliases.is_a?(Hash) && aliases.values.flatten.all?(String)
            raise ConfigError, "documents.aliases must map each name to a directory or a list of directories."
          end

          @aliases = aliases.sort_by { |name, _| -name.length }.map { |name, directories| [name, Array(directories)] }

          @sources = []
          @documents = []
          @operations = []
          @fragments = []
          @diagnostics = []
          @spreads = []
          @owners = {}.compare_by_identity
          @targets = {}.compare_by_identity
          @edges = {}
          @unresolved_names = {}
          @candidates = []
          @imports = {}
          @copies = {} # By the name of a fragment, whether its definitions are equal
          @dynamic = {} # The files with a template of which an expression makes a part
          @ordinals = Hash.new(0)
          @issues = []
          @uses = Hash.new { |hash, key| hash[key] = [] }
          collect(documents)
          name_operations
          resolve_spreads
          find_cycles
          build_units
          @relay = @sources.any?(&:relay?)
          @diagnostics.concat(@issues.map { |definition, attributes| Diagnostic.new(**attributes, operations: operations_for(definition)) })
          @diagnostics.sort_by!(&:sort_key)
        end

        # Whether operations may select this field although no document shows it.
        def adds?(coordinate) = @relay && coordinate.to_s.match?(RELAY_ADDS)

        def resolve(spread_node)
          @targets[spread_node]
        end

        def owner(node)
          @owners[node]
        end

        def operations_for(definition_or_node)
          definition = definition_or_node.is_a?(Definition) ? definition_or_node : owner(definition_or_node)
          return [] unless definition
          return [definition.display_name] if definition.operation?

          @uses.fetch(definition, [])
        end

        # Whether something may use this fragment that is not clear: a spread, or code that reads it from a cache.
        def candidate?(fragment)
          @reachable_candidates ||= @candidates.uniq.flat_map { |item| [item, *dependencies(item)] }.to_h { |item| [item, true] }
          @reachable_candidates.key?(fragment)
        end

        def diagnostics_for(unit)
          names = operations_for(unit.definition)
          diagnostics.select do |diagnostic|
            (!names.empty? && (diagnostic.operations & names).any?) ||
              (diagnostic.operations.empty? && diagnostic.location&.path == unit.definition.path)
          end
        end

        private

        def collect(input)
          entries = {}
          if input.respond_to?(:each_document)
            input.each_document { |path, text| entries[path.to_s.tr("\\", "/")] = text }
          elsif input.is_a?(Hash)
            input.each { |path, text| entries[path.to_s.tr("\\", "/")] = text }
          else
            raise InputError, "Documents must be a path-to-text mapping or a document source."
          end

          entries.sort.each { |path, text| parse(path, text) }
        end

        def parse(path, text)
          source = SourceFile.new(path: path, text: text)
          if TemplateLiterals::EXTENSIONS.include?(File.extname(path))
            text, templates = TemplateLiterals.extract(source.text)
            return if templates.empty?

            cached = source.text.match?(CACHE_ACCESS)
            @dynamic[path] = templates.any?(&:dynamic?)

            source = SourceFile.new(path: path, text: text, relay: templates.any?(&:relay))
          end
          @sources << source
          definitions = if templates
            parse_together(templates, source) || templates.filter_map { |template| parse_part(template.padded, source, template) }
          else
            [parse_part(source.parse_text, source)].compact
          end
          @documents << Document.new(source: source, definitions: definitions.flatten) if definitions.any?
          @candidates.concat(definitions.flatten.select(&:fragment?)) if cached
        rescue InputError => error
          @diagnostics << Diagnostic.new(rule_id: "core/syntax-error", severity: :error,
            message: error.message, location: Location.new(path: path, line: 1, column: 1))
        end

        # GraphQL-Ruby counts the lines before a template again for each one, which takes long in a file with a thousand.
        # Returns nothing unless every template starts with a definition, because one could end in the next template.
        def parse_together(templates, source)
          nodes = Parser.parse(source.parse_text, filename: source.path).definitions
          starts = templates.to_set(&:start)
          groups = nodes.slice_when { |_, node| starts.include?(source.location(node).to_a[1, 2]) }.to_a
          return unless groups.map { |group| source.location(group.first).to_a[1, 2] } == starts.to_a

          groups.filter_map { |group| definitions_of(group, source) }
        rescue GraphQL::ParseError
          nil
        end

        def parse_part(text, source, template = nil)
          definitions_of(Parser.parse(text, filename: source.path).definitions, source)
        rescue GraphQL::ParseError => error
          return unchecked(source.location(*template.start)) if template&.dynamic?

          location = source.location(error.line || 1, error.col || 1)
          @diagnostics << Diagnostic.new(rule_id: "core/syntax-error", severity: :error,
            message: error.message, location: location)
          nil
        end

        def unchecked(location)
          @diagnostics << Diagnostic.new(rule_id: "core/limited-input", severity: :info, location: location,
            message: "This template was not checked, because a `${...}` in it stands for a part of a definition.")
          nil
        end

        def definitions_of(nodes, source)
          # A template without operations is a schema, such as the type definitions of Apollo Server.
          return if TemplateLiterals::EXTENSIONS.include?(File.extname(source.path)) && nodes.none? { |node| executable?(node) }

          executable_definitions(nodes, source)
        end

        def executable?(node)
          case node
          when GraphQL::Language::Nodes::OperationDefinition, GraphQL::Language::Nodes::FragmentDefinition then true
          end
        end

        def executable_definitions(nodes, source)
          definitions = nodes.filter_map do |node|
            case node
            when GraphQL::Language::Nodes::OperationDefinition
              definition = Definition.new(node, source, @ordinals[source.path] += 1)
              @operations << definition
            when GraphQL::Language::Nodes::FragmentDefinition
              unless node.name
                next unchecked(source.location(node)) if @dynamic[source.path]

                executable_error(source, node, "An executable fragment must have a name.")
                next
              end

              definition = Definition.new(node, source, nil)
              definition.display_name = definition.name
              @fragments << definition
            else
              executable_error(source, node, "A schema definition cannot occur in an executable document.")
              next
            end
            @owners[node] = definition
            definition
          end
          if definitions.count(&:operation?) > 1
            definitions.select { |definition| definition.operation? && !definition.name }.each do |definition|
              @issues << [definition, { rule_id: "spec/lone-anonymous-operation", severity: :error,
                message: "An anonymous operation must be the only operation in its file.",
                location: definition.location }]
            end
          end
          definitions
        end

        def executable_error(source, node, message)
          @diagnostics << Diagnostic.new(rule_id: "spec/executable-definitions", severity: :error,
            message: message, location: source.location(node.line, node.col))
        end

        def name_operations
          names = @operations.group_by(&:name)
          names.each do |name, definitions|
            per_file = definitions.group_by(&:path)
            definitions.each do |definition|
              definition.display_name = if !name
                "<anonymous>@#{definition.path}##{definition.ordinal}"
              elsif definitions.size == 1
                name
              elsif per_file.fetch(definition.path).size == 1
                "#{name}@#{definition.path}"
              else
                "#{name}@#{definition.path}##{definition.ordinal}"
              end
            end
          end
        end

        def resolve_spreads
          candidates_by_name = @fragments.group_by(&:name)
          (@operations + @fragments).each do |definition|
            @edges[definition] = []
            @unresolved_names[definition] = []
            stack = definition.node.selections.reverse
            until stack.empty?
              node = stack.pop
              @owners[node] = definition
              if node.is_a?(GraphQL::Language::Nodes::FragmentSpread)
                @spreads << node
                candidates = candidates_by_name.fetch(node.name, [])
                local = candidates.select { |candidate| candidate.path == definition.path }
                candidates = local if !local.empty? || @resolution == "same_file"
                candidates = imported(definition.source, candidates) if candidates.size > 1
                candidates = one_copy(definition, candidates, candidates_by_name) if candidates.size > 1
                if candidates.size == 1
                  @edges[definition] << [node, candidates.first]
                  @targets[node] = candidates.first
                else
                  @unresolved_names[definition] << node.name
                  @candidates.concat(candidates)
                  @issues << [definition, { rule_id: "spec/known-fragment-names", severity: :error,
                    message: unresolved_message(node.name, candidates, definition.source),
                    location: definition.source.location(node.line, node.col),
                    data: { fragment: node.name },
                    related: candidates.map { |candidate| { location: candidate.location, message: "Candidate definition" } } }]
                end
              elsif node.respond_to?(:selections)
                stack.concat(node.selections.reverse)
              end
            end
          end
        end

        # Follows the `#import "path"` comments that bundlers read.
        def imported(source, candidates)
          paths = @imports[source.path] ||= source.parse_text.scan(IMPORT).flatten
          found = paths.flat_map do |path|
            if (targets = import_targets(path, source))
              first, *others = targets.map { |target| candidates.select { |candidate| File.expand_path(candidate.path) == target } }
                                      .reject(&:empty?)
              @candidates.concat(others.flatten) # A build without the first directory takes these.
              first || []
            else
              # The first segment may be an alias that the settings do not name.
              [path, path.split("/", 2).last].lazy.map do |suffix|
                candidates.select { |candidate| "/#{candidate.path}".end_with?("/#{suffix}") }
              end.find(&:any?) || []
            end
          end.uniq
          found.size == 1 ? found : candidates
        end

        # Copies in several files, as code generators write them, make no difference to the operation.
        def one_copy(definition, candidates, by_name)
          return candidates unless candidates.uniq(&:path).size == candidates.size && copies?(candidates.first.name, by_name)

          @candidates.concat(candidates)
          [candidates.find { |candidate| File.extname(candidate.path) == File.extname(definition.path) } || candidates.first]
        end

        # Whether all fragments of this name are equal, and all those that they spread.
        def copies?(name, by_name)
          @copies.fetch(name) do
            @copies[name] = true # for a cycle
            fragments = by_name.fetch(name, [])
            @copies[name] = fragments.map { |fragment| fragment.node.to_query_string }.uniq.size < 2 &&
              fragments.first(1).all? { |fragment| spread_names(fragment.node).all? { |spread| copies?(spread, by_name) } }
          end
        end

        def spread_names(node)
          node.selections.flat_map { |item| item.is_a?(GraphQL::Language::Nodes::FragmentSpread) ? [item.name] : spread_names(item) }
        end

        def import_targets(path, source)
          return [File.expand_path(path, File.dirname(source.path))] if path.start_with?(".")

          name, directories = @aliases.find { |key, _| path.start_with?("#{key}/") }
          directories&.map { |directory| File.expand_path(path.delete_prefix("#{name}/"), directory) }
        end

        def unresolved_message(name, candidates, source)
          return "Fragment `#{name}` could not be resolved." if candidates.empty?

          places = candidates.map { |candidate| "`#{candidate.path}`" }.uniq
          places = [*places.first(3), "and #{places.size - 3} more"] if places.size > 4
          message = "Fragment `#{name}` has #{candidates.size} definitions, and no `#import` comment selects one of them: #{places.join(", ")}."
          unnamed = @imports.fetch(source.path, []).find do |path|
            !import_targets(path, source) && candidates.any? { |candidate| candidate.path.end_with?("/#{path.split("/", 2).last}") }
          end
          unnamed ? "#{message} Set `documents.aliases` to the directory of `#{unnamed.split("/").first}`." : message
        end

        def find_cycles
          state = {}
          @fragments.each do |fragment|
            next if state.key?(fragment)

            state[fragment] = :active
            stack = [[fragment, @edges.fetch(fragment).each]]
            until stack.empty?
              definition, edges = stack.last
              begin
                node, target = edges.next
              rescue StopIteration
                state[definition] = :done
                stack.pop
                next
              end
              if state[target] == :active
                start = stack.index { |item, _| item.equal?(target) }
                names = stack.drop(start).map { |item, _| item.name } << target.name
                @issues << [definition, { rule_id: "spec/no-fragment-cycles", severity: :error,
                  message: "Fragment cycle: #{names.join(' -> ')}.",
                  location: definition.source.location(node.line, node.col),
                  data: { fragments: names } }]
              elsif !state.key?(target)
                state[target] = :active
                stack << [target, @edges.fetch(target).each]
              end
            end
          end
        end

        def build_units
          source_index = @sources.to_h { |source| [source.path, source] }
          @units = @operations.map do |operation|
            fragments = dependencies(operation)
            fragments.each { |fragment| @uses[fragment] << operation.display_name }
            build_unit(operation, fragments, source_index)
          end
          @fragments.each do |fragment|
            next if @uses.key?(fragment)

            @units << build_unit(fragment, dependencies(fragment), source_index)
          end
        end

        def dependencies(definition)
          visited = { definition => true }
          stack = @edges.fetch(definition).reverse.map(&:last)
          fragments = []
          until stack.empty?
            current = stack.pop
            next if visited[current]

            visited[current] = true
            fragments << current
            stack.concat(@edges.fetch(current).reverse.map(&:last))
          end
          fragments
        end

        def build_unit(definition, fragments, sources)
          definitions = [definition, *fragments]
          groups = definitions.select(&:fragment?).group_by(&:name)
          duplicated = groups.values.select { |items| items.length > 1 }.flatten
          unresolved = definitions.flat_map { |item| @unresolved_names.fetch(item) }.uniq & groups.keys
          aliases = {}

          if duplicated.empty? && unresolved.empty?
            nodes = definitions.map(&:node)
          else
            renamed = {}
            (duplicated.map { |item| [item, item.name] } + unresolved.map { |name| [name, name] }).each_with_index do |(key, name), index|
              label = "GraphqlLintFragment#{index + 1}"
              label += "_" while groups.key?(label) || aliases.key?(label)
              aliases[label] = name
              renamed[key] = label
            end

            # The validator resolves fragment names globally inside each synthetic document.
            nodes = definitions.map do |item|
              node = rewrite_spreads(item.node, renamed)
              renamed.key?(item) ? node.merge(name: renamed.fetch(item)) : node
            end
          end

          document = GraphQL::Language::Nodes::Document.new(definitions: nodes)
          Unit.new(definition: definition, document: document, fragments: fragments, sources: sources, fragment_aliases: aliases,
            dynamic: definitions.any? { |item| @dynamic[item.path] })
        end

        def rewrite_spreads(node, renamed)
          if node.is_a?(GraphQL::Language::Nodes::FragmentSpread)
            target = @targets[node] || node.name
            replacement = renamed[target]
            return replacement ? node.merge(name: replacement) : node
          end
          return node unless node.respond_to?(:selections) && !node.selections.empty?

          selections = node.selections.map { |selection| rewrite_spreads(selection, renamed) }
          selections.zip(node.selections).all? { |new, old| new.equal?(old) } ? node : node.merge(selections: selections)
        end
      end
    end
    DocumentSet = Documents::DocumentSet
  end
end
