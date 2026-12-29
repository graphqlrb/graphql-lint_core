# frozen_string_literal: true

module GraphQL
  module LintCore
    # @api public
    class SourceFile
      Comment = Struct.new(:line, :column, :text, keyword_init: true)
      PROBE = 'type Query { "あ" value: Int }'
      BYTE_COLUMNS = GraphQL.parse(PROBE).definitions.first.fields.first.type.col == PROBE.split("Int").first.bytesize + 1
      TOKEN = /"""(?:\\\x22\x22\x22|(?!""").)*"""|"(?:\\.|[^"\\])*"|#[^\r\n]*|[_A-Za-z][_0-9A-Za-z]*|[^\s,]/m
      CHUNK = /#{TOKEN}|[\s,]+/m

      attr_reader :path, :text, :kind, :lines

      def initialize(path:, text:, kind: :sdl, prelude: false, generated: false)
        @path, @kind, @prelude, @generated = path, kind, prelude, generated
        raise InputError, "Expected UTF-8 text in #{path}." unless text.is_a?(String)

        @text = text.dup.force_encoding(Encoding::UTF_8)
        raise InputError, "Invalid UTF-8 in #{path}." unless @text.valid_encoding?

        @text = @text.delete_prefix("\uFEFF").freeze
        @lines = @text.lines.freeze
      end

      def prelude? = @prelude
      def generated? = @generated

      # graphql-ruby 2.6.10 computes incorrect columns on an unterminated final line.
      def parse_text = text.end_with?("\n") ? text : text + "\n"

      def location(line, column = nil)
        line, column = line.position if line.respond_to?(:position)
        return if generated? || line.nil?
        column = codepoint_column(line, column)
        Location.new(path: path, line: line, column: column)
      end

      def codepoint_column(line, column)
        if BYTE_COLUMNS && column && lines[line - 1]
          lines[line - 1].byteslice(0, column - 1).to_s.scrub.length + 1
        else
          column
        end
      end

      def skip_description(start) = after_description(start, tokens_from(start, 2))

      def name_location(node) = locations(node).last

      # Where a node starts, where it starts without its description, and where its name is.
      def locations(node)
        start = location(node)
        return [] unless start

        tokens = tokens_from(start, 8)
        line, column = tokens.find { |_, _, token| token == node.name } if node.respond_to?(:name) && node.name
        [start, after_description(start, tokens), line ? Location.new(path: path, line: line, column: column) : start]
      end

      def description_style(node)
        return unless node.respond_to?(:description) && node.description
        start = location(node)
        return :block unless start

        lines[start.line - 1][start.column - 1, 3] == '"""' ? :block : :inline
      end

      def comments
        lexical_index.last
      end

      def schema_description(node)
        line, column = node.position
        column = codepoint_column(line, column)
        token = lexical_index.first.bsearch { |row, col, _| ([row, col] <=> [line, column]) >= 0 }&.last
        if token&.start_with?('"')
          GraphQL.parse("#{token} type Description { value: Int }").definitions.first.description
        end
      end

      private

      def after_description(start, tokens)
        first, second = tokens
        return start unless second && first.last.start_with?('"')

        Location.new(path: path, line: second[0], column: second[1])
      end

      def tokens_from(start, count)
        tokens, = lexical_index
        index = tokens.bsearch_index { |line, column, _| ([line, column] <=> [start.line, start.column]) >= 0 }
        tokens[index || tokens.length, count]
      end

      def lexical_index
        @lexical_index ||= begin
          line = column = 1
          tokens = []
          remarks = []
          # Counts along, because MatchData#begin counts from the start of the text every time.
          text.scan(CHUNK) do |chunk|
            if chunk.start_with?("#")
              remarks << Comment.new(line: line, column: column, text: chunk.delete_prefix("#").strip)
            elsif !chunk.match?(/\A[\s,]/)
              tokens << [line, column, chunk]
            end
            if (breaks = chunk.count("\n")).zero?
              column += chunk.length
            else
              line += breaks
              column = chunk.length - chunk.rindex("\n")
            end
          end
          [tokens.freeze, remarks.freeze]
        end
      end
    end
  end
end
