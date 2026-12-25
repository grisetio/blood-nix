# Changelog

This project follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## Unreleased

### Added

- Every attested Blood release since `v0.0.19`, as `legacyPackages.<system>.blood_0_0_19` and so on, and by version in `legacyPackages.<system>.bloodReleases`. The overlay has both.
- `blood-nix-update --no-default`, which pins a release without making it the default.
- `commit`, `commitObject`, `oldestPin` and `seed` on the `blood` package.
- `lib.<system>.mkDevShell`, a dev shell with the compiler a project pins and the matching agent skill in `BLOOD_NIX_SKILL`.
- `lib.<system>.selectBlood`, which returns the Blood package a project pins.
- `toolchain`, `lockFile`, `allowOldToolchain` and `blood` arguments for `buildBloodPackage`.
- `buildBloodPackage` gets external packages from `package.lock`, both Blood's own and public Git ones, so projects no longer need `depsHash`. A `depsHash` that is already set still works.
- `packages.<system>.blood-nvim`, a Neovim plugin with filetype detection, Tree-sitter highlighting and `blood lsp`.
- `packages.<system>.blood-vscode`, upstream's VS Code extension with a client for `blood lsp`. The `blood.lsp.enable`, `blood.lsp.path`, `blood.lsp.arguments` and `blood.lsp.env` settings control the language server.
- `packages.<system>.blood-zed`, upstream's Zed extension with a compiled WebAssembly Tree-sitter grammar and an adapter for `blood lsp`.
- `packages.<system>.blood-ui`, the libraries that programs built on Blood's `ui` package need. Add it to `buildInputs` in `buildBloodPackage` or `mkDevShell`.
- `packages.<system>.blood-skill-nix`, the agent skill that the Home Manager module installs. `blood-skill` is still upstream's original.
- `programs.blood.editors` in the Home Manager module, which adds Blood support to Neovim, VS Code, Zed and Helix. Each editor is off by default.
- `programs.blood.extraPackages` in the Home Manager module. The NixOS and nix-darwin modules already had it.
- `AGENTS.md` in every template.
- `default.nix`, which gives the same packages and builders without flakes.
- `just verify-source`, which rebuilds a release from its attested source and pinned seed. It checks that the compiler built from source reproduces itself byte for byte, and that the official compiler gives the same output for that source. The derivation is `tests.source` on every `blood` package.
- A workflow that runs `just verify-source` after `pkgs/releases.json` changes on `main`. It never blocks an update.

### Changed

- `lib.<system>.buildBloodPackage` and the overlay's `buildBloodPackage` use the release that `workspace.blood`, `package.blood` or `package.lock` pins. They used to build every project with the default release. A pin that blood-nix does not have, or one below Blood's security floor, is now an error.
- The templates' dev shells use the compiler the project pins.
- `blood-nix-update` pins only releases that pass `gh release verify`, and refuses to change a release that is already pinned. It now needs a signed-in GitHub CLI or `GH_TOKEN`.
- Sources come from the attested commit instead of the tag.
- `pkgs/releases.json` replaces `pkgs/pin.json` and keeps earlier releases.
- The update workflow runs every six hours instead of every hour.
- Native builds on macOS use Nix's Clang and Apple SDK by default, so programs link without Xcode. `BLOOD_CC`, `SDKROOT` and `DEVELOPER_DIR` still win.
- Native builds on Linux no longer use a `clang` from `PATH`. Set `BLOOD_CC` to choose another compiler.

### Fixed

- C sources in external packages can include glibc and Linux kernel headers.

## 0.1.0 - 2026-12-23

### Added

- Blood `v0.0.19` packages for `x86_64-linux`, `aarch64-linux` and `aarch64-darwin`, with a wrapper that leaves updates to Nix.
- `buildBloodPackage`, an offline builder for programs, libraries, workspaces and WebAssembly, with C libraries and pinned external dependencies.
- Packages for the agent skill and the Tree-sitter grammar.
- Modules for NixOS, nix-darwin and Home Manager.
- An overlay, dev shells, and `app`, `lib` and `workspace` templates.
- `blood-nix-update` and a daily workflow that proposes new Blood releases.
