# Changelog

## 0.1.0 (unreleased)

- Initial release.
- Find the positions of names in time proportional to the size of a schema. Linting one of 750 KB takes 1.5 s of CPU time instead of 3.8 s.
- Read a schema file whose name ends in `.json` as introspection JSON, without the `introspection:` prefix.
- When several files define a fragment of the same name, use the one that the file imports with a `#import "path"` comment.
- Validate operations faster when some of them are invalid. The 1,127 documents of GitLab's frontend take 5 s of CPU time instead of 8 s.
- Report operations that the specification forbids but GraphQL-Ruby accepts, such as fields of different types under one name. GraphQL-Ruby printed a warning to standard output, which also broke the JSON format.
- Accept a schema that defines built-in directives, such as `directive @oneOf on INPUT_OBJECT`, in the way the specification does. Some tools print them, and Linear's public schema could not be loaded.
- Accept fragments on types that no root type leads to, such as the payload of a webhook. The message said that the type did not exist.
- Say which revision of a `git:` source is missing and how to fetch it. In a CI job that fetches one commit, the message was `fatal: Needed a single revision`.
- Render SARIF without a warning about an obsolete URI method on Ruby 3.4 and later.
- Search for a "Did you mean" suggestion once per name instead of once per operation. Checking 3,000 operations against the removal of a field that most of them select takes 9 s of CPU time instead of 17 s.
- Accept a schema that adds optional arguments to `@deprecated`, such as `deletionDate: String`.
- Accept `severity: off` and `report_unused: off` without quotes. YAML reads `off` as false, and the message asked for `off`.
- Resolve `documents: path`, `emit_generated_sdl`, and `exclude` paths of rules against the directory of the configuration file. They did not match from another directory.
- Keep the other rules disabled on the line of a comment that enables one rule.
- Build a schema with GraphQL-Ruby 2.5 when only an extension uses a built-in type such as `Int`.
- Match absolute `ignore` paths on Windows.
- List presets in `rules` without those that turn the rule off with `severity: off`.
- Use the `fingerprint_keys` of the parent in a derived rule.
- Print a type, field, or schema index of a rule by its name in `p` and in the message of a failed assertion. It printed the whole schema many times over, 135 MB of text for eight types.
- Read the documents in JavaScript, TypeScript, Vue, and Svelte files, such as ``gql`query { id }` ``.
- Accept `@deprecated` on a non-null argument or input field with a default value, which the specification allows. Open Collective's public schema could not be read.
- Accept a schema that defines the built-in scalars, such as `scalar Int`. Some tools print them.
- Show how to fix a finding in the `github`, `sarif`, and `markdown` formats too. An annotation said that a connection is invalid, but not which field it lacks.
- Compare names regardless of how acronyms are written with `Naming.equivalent?`, for rules that derive one name from another.
- Report the line of a definition instead of the first line of its description. An annotation could be far from the changed line, where GitHub does not show it in the diff.
- Apply `graphql-lint-disable-next-line` above a description to the definition too. It did not suppress rules about names.
- Leave out templates that hold only type definitions, such as the `typeDefs` of Apollo Server and Apollo Client. They were errors of `spec/executable-definitions`.
- Leave out regular expressions such as ``/gql`(.*)`/`` in JavaScript and TypeScript files. They were syntax errors.
- Name the files that define a fragment when a spread fits several of them.
- Do not call a variable unused that an unknown field takes, or that a fragment without a clear definition may take.
- Read files with many templates faster. The TypeScript files of a large frontend, with a generated file of 1,200 templates, take 4 s of CPU time instead of 15 s to lint.
- Report the right lines with GraphQL-Ruby 2.5.0 to 2.6.11 below comments, descriptions, and strings that are not ASCII. A schema with Japanese descriptions stopped the tool with a `NoMethodError`. Loading the public schema of GitHub with 2.5.26 takes 0.9 s of CPU time instead of 16 s.
- Skip JavaScript and TypeScript files without a GraphQL template sooner. Finding the templates in the 7,338 files of two apps takes 0.95 s of CPU time instead of 2.7 s.
- List errors before warnings in Markdown reports. A report with many warnings left out the errors.
- Accept `aliases:` for documents, the directories that aliases in `#import "~/user.fragment.graphql"` stand for. They select one of several fragments of a name.
