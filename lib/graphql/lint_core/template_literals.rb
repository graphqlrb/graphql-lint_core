# frozen_string_literal: true

require "strscan"

module GraphQL
  module LintCore
    # Finds the documents in JavaScript and TypeScript, such as gql`query { id }`.
    module TemplateLiterals
      EXTENSIONS = %w[.js .jsx .mjs .cjs .ts .tsx .mts .cts .vue .svelte].freeze
      INTERPOLATION = /\$\{(?<code>(?:[^{}]|\{\g<code>\})*+)\}/
      # After a slash, `graphql` ends the path of an ordinary template, unless the slash ends a comment.
      TAG = %r{(?:(?<![\w$.]|[^*]/)(?:gql|graphql)\s*(?:\(\s*)?(?:/\*.*?\*/\s*)?+ | /\*\s*GraphQL\s*\*/\s*)`}mx
      RELAY = /\bgraphql\s*`\z/ # Others call a function: graphql(`...`)
      # Comments and strings come first, so that a template in them does not count. Strings end with the line, because the
      # apostrophe of a text in JSX starts none. A slash starts a regular expression only where a value is due.
      TOKEN = %r{
        //[^\n]* | /\*(?!\s*GraphQL\s*\*/).*?\*/ | "(?:\\.|[^"\\\n])*+" | '(?:\\.|[^'\\\n])*+' |
        [(\[,=:!&|?][ \t]*/(?![/*])(?:\\.|\[(?:\\.|[^\]\\\n])*+\]|[^/\\\[\n])++/ |
        #{TAG}(?<document>(?:\\.|#{INTERPOLATION}|[^`\\])*+)`
      }mx

      Template = Data.define(:line, :column, :text, :code, :relay) do
        # Whether an expression stands for a part of a definition, and not for whole ones such as ${UserFields} at the end.
        # Without its closing brace, a template is wrong whatever the expressions are.
        def dynamic?
          return false unless code.include?("${")

          depth = 0
          last = "}"
          parts = false
          code.gsub(INTERPOLATION, "\0").gsub(/#.*/, "").scan(/[{}\0]|[^\s,{}\0]+/) do |token|
            if token == "\0"
              parts ||= depth.positive? || last != "}"
            else
              depth += { "{" => 1, "}" => -1 }.fetch(token, 0)
              last = token
            end
          end
          parts && depth.zero?
        end

        # The template alone, at its line and column.
        def padded = "#{"\n" * (line - 1)}#{" " * (column - 1)}#{text}\n"

        # The line and column of the first token.
        def start
          ignored = text[/\A(?:[\s,]|#.*)*+/]
          breaks = ignored.count("\n")
          [line + breaks, breaks.zero? ? column + ignored.length : ignored.length - ignored.rindex("\n")]
        end
      end

      # Returns the text with spaces for all that is not GraphQL, and the templates.
      def self.extract(text)
        return ["", []] unless text.match?(TAG)

        scanner = StringScanner.new(text)
        masked = +""
        templates = []
        line = 1
        while (chunk = scanner.scan_until(TOKEN))
          document = scanner[:document]
          code = document ? chunk.delete_suffix("#{document}`") : chunk
          masked << blank(code)
          line += code.count("\n")
          next unless document

          tag = code
          code = document
          document = document.gsub(INTERPOLATION) { |expression| blank(expression) }
          column = masked.length - (masked.rindex("\n") || -1)
          templates << Template.new(line: line, column: column, text: document, code: code, relay: tag.match?(RELAY)) if document.match?(/\S/)
          masked << document << " "
          line += document.count("\n")
        end
        [masked << blank(scanner.rest), templates]
      end

      def self.blank(text) = text.gsub(/[^\r\n]/, " ")
      private_class_method :blank
    end
  end
end
