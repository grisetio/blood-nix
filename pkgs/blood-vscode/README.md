# Blood for VS Code

Support for the [Blood programming language](https://github.com/anomalyco/blood) in VS Code, VSCodium, Cursor, and Windsurf.

- Syntax highlighting, bracket matching, comment toggling, and indentation, from Blood's own TextMate grammar.
- Hover, go to definition, document and workspace symbols, folding, and diagnostics, from `blood lsp`.

The extension runs the `blood` on your `PATH`. Start the editor in a project's dev shell to use the compiler that the project pins.

The language server starts only in a workspace you trust. Set `blood.lsp.enable` to `false` to keep only the highlighting.

This build comes from [blood-nix](https://github.com/grisetio/blood-nix), which adds the language server client to upstream's extension.
