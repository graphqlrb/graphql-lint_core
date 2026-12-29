# frozen_string_literal: true

require "strscan"

module GraphQL
  module LintCore
    # Finds the documents in JavaScript and TypeScript, such as gql`query { id }`.
    module TemplateLiterals
      EXTENSIONS = %w[.js .jsx .mjs .cjs .ts .tsx .mts .cts .vue .svelte].freeze
      INTERPOLATION = /\$\{(?<code>(?:[^{}]|\{\g<code>\})*+)\}/
      # Comments and strings come first, so that a template in them does not count. Strings end with the line, because the
      # apostrophe of a text in JSX starts none. A slash starts a regular expression only where a value is due.
      TOKEN = %r{
        //[^\n]* | /\*(?!\s*GraphQL\s*\*/).*?\*/ | "(?:\\.|[^"\\\n])*+" | '(?:\\.|[^'\\\n])*+' |
        [(\[,=:!&|?][ \t]*/(?![/*])(?:\\.|\[(?:\\.|[^\]\\\n])*+\]|[^/\\\[\n])++/ |
        (?:(?<![\w$.])(?:gql|graphql)\s*(?:\(\s*)?(?:/\*.*?\*/\s*)?+ | /\*\s*GraphQL\s*\*/\s*)
        `(?<document>(?:\\.|#{INTERPOLATION}|[^`\\])*+)`
      }mx

      # Returns the text with spaces for all that is not GraphQL, and each document alone, at its line and column.
      def self.extract(text)
        scanner = StringScanner.new(text)
        masked = +""
        documents = []
        while (chunk = scanner.scan_until(TOKEN))
          document = scanner[:document]
          next masked << blank(chunk) unless document

          masked << blank(chunk.delete_suffix("#{document}`"))
          indent = masked.length - (masked.rindex("\n") || -1) - 1
          document = document.gsub(INTERPOLATION) { |code| blank(code) }
          documents << "#{"\n" * masked.count("\n")}#{" " * indent}#{document}\n" if document.match?(/\S/)
          masked << document << " "
        end
        [masked << blank(scanner.rest), documents]
      end

      def self.blank(text) = text.gsub(/[^\r\n]/, " ")
      private_class_method :blank
    end
  end
end
