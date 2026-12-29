# frozen_string_literal: true

require "strscan"

module GraphQL
  module LintCore
    # Finds the documents in JavaScript and TypeScript, such as gql`query { id }`.
    module TemplateLiterals
      EXTENSIONS = %w[.js .jsx .mjs .cjs .ts .tsx .mts .cts .vue .svelte].freeze
      INTERPOLATION = /\$\{(?<code>(?:[^{}]|\{\g<code>\})*+)\}/
      TAG = %r{(?:(?<![\w$.])(?:gql|graphql)\s*(?:\(\s*)?(?:/\*.*?\*/\s*)?+ | /\*\s*GraphQL\s*\*/\s*)`}mx
      # Comments and strings come first, so that a template in them does not count. Strings end with the line, because the
      # apostrophe of a text in JSX starts none. A slash starts a regular expression only where a value is due.
      TOKEN = %r{
        //[^\n]* | /\*(?!\s*GraphQL\s*\*/).*?\*/ | "(?:\\.|[^"\\\n])*+" | '(?:\\.|[^'\\\n])*+' |
        [(\[,=:!&|?][ \t]*/(?![/*])(?:\\.|\[(?:\\.|[^\]\\\n])*+\]|[^/\\\[\n])++/ |
        #{TAG}(?<document>(?:\\.|#{INTERPOLATION}|[^`\\])*+)`
      }mx

      Template = Data.define(:line, :column, :text) do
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

          document = document.gsub(INTERPOLATION) { |expression| blank(expression) }
          column = masked.length - (masked.rindex("\n") || -1)
          templates << Template.new(line: line, column: column, text: document) if document.match?(/\S/)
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
