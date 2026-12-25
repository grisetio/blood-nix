## Language server

The extension runs the `blood` on your `PATH`. Start the editor in a project's dev shell to use the compiler that the project pins. The language server starts only in a workspace you trust.

Reload the window after you change one of these settings:

| Setting | Default | Meaning |
| --- | --- | --- |
| `blood.lsp.enable` | `true` | Run the language server. Highlighting and breakpoints work without it. |
| `blood.lsp.path` | `"blood"` | Executable to run. A plain name is looked up on `PATH`. |
| `blood.lsp.arguments` | `["lsp"]` | Every argument for the executable. Put global flags such as `--db` before `lsp`. |
| `blood.lsp.env` | `{}` | Environment variables to add to the editor's own |

[blood-nix](https://github.com/grisetio/blood-nix) adds the language server client to upstream's extension.
