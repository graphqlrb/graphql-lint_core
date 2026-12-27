# Changelog

## 0.1.0 (unreleased)

- Initial release.
- Find the positions of names in time proportional to the size of a schema. Linting one of 750 KB takes 1.5 s of CPU time instead of 3.8 s.
- Read a schema file whose name ends in `.json` as introspection JSON, without the `introspection:` prefix.
- When several files define a fragment of the same name, use the one that the file imports with a `#import "path"` comment.
- Render SARIF without a warning about an obsolete URI method on Ruby 3.4 and later.
