# frozen_string_literal: true

module GraphQL
  module LintCore
    # GraphQL-Ruby before 2.6.12 takes byte offsets for characters, so that text such as Japanese moves the lines and
    # columns of all that follows. This parser counts them right.
    class Parser < GraphQL::Language::Parser
      module Lexer
        def line_number = place(@pos).first
        def column_number = place(@pos).last

        # Returns the line and column, in characters, of a byte offset.
        def place(offset)
          @breaks ||= [-1].concat(@string.b.enum_for(:scan, "\n").map { Regexp.last_match.begin(0) })
          line = @breaks.bsearch_index { |position| position >= offset } || @breaks.size
          start = @breaks[line - 1] + 1
          [line, @string.byteslice(start, offset - start).length + 1]
        end
      end

      PROBE = "# あいう\n\ntype Query { a: Int }\n"
      private_constant :Lexer, :PROBE

      def self.parse(text, filename:)
        @right = GraphQL.parse(PROBE).definitions.first.position == [3, 1] if @right.nil?
        @right ? GraphQL.parse(text, filename: filename) : new(text, filename: filename).parse
      end

      def initialize(...)
        super
        @lexer.extend(Lexer)
      end

      def line_at(offset) = @lexer.place(offset).first
      def column_at(offset) = @lexer.place(offset).last
    end
  end
end
