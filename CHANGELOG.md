# Changelog

This project follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## Unreleased

## 0.11.0 - 2027-01-01

### Added

- Blood packages expose `libllvm` for Nix's `libLLVM` from the same LLVM toolchain as `blood.cc`, and `nativeArchives` for the release's official `Ffi.archives` metadata.
- Offline and hash-free support for prebuilt `Ffi.archives` (including Blood's official `crypto.awslc` and `tls.awslc` packages and local workspace manifests) in `buildBloodPackage`, `fetchBloodDeps`, and `mkDevShell`, including host and cross-target archive staging.
- `fetchBloodDeps` accepts `target` and fetches both host and cross-target `Ffi.archives` in `depsHash` mode using `BLOOD_NATIVE_TARGET`, with `curl`, CA bundles, and `bsdtar` wired in.

### Changed

- The default release is Blood `v0.0.30`. It raises Blood's security floor from `v0.0.29` to `v0.0.30`, so a project that pins an older release must upgrade or set `allowOldToolchain = true`.
- The `blood` wrapper appends `curl`, `gzip`, and `tar`/`bsdtar` (`libarchive`) as `PATH` fallbacks so Blood can download and unpack `Ffi.archives` in minimal environments.
- `just bump` records official `pkg/**/package.blood` `Ffi.archives` metadata into `pkgs/releases.json` from the attested release source (backfilled for Blood `v0.0.28` and `v0.0.29`).

### Fixed

- `mkDevShell`'s cache seeding merges individual `native/<sha256>/` slots into an existing `native/` cache directory while validating that the `native/` parent directory is safe and not a symlink.

### Changed

- Native builds compile Blood IR in process with Nix's `libLLVM` from the same LLVM toolchain as `blood.cc`, which adds no extra store paths. On Linux (`x86_64-linux` and `aarch64-linux`), the wrapper points `BLOOD_LIBLLVM` at Nix's `libLLVM.so` and defaults `BLOOD_RELEASE_CC`, `BLOOD_DEV_CC`, and `BLOOD_TEST_CC` to `libllvm` for Linux targets. On macOS (`aarch64-darwin`), it points `BLOOD_LIBLLVM` at Nix's `libLLVM.dylib` and defaults `BLOOD_RELEASE_CC` to `libllvm` for native Apple Silicon targets, while dev and test builds keep upstream defaults.
- `BLOOD_CC` still defaults to Nix's wrapped `clang` for C sources, linking, LTO, PGO, sanitizers, and modes or targets that do not use `libLLVM`. Setting `BLOOD_CC` uses your compiler without forcing `libllvm` unless you also set a per-mode variable. Set `BLOOD_RELEASE_CC`, `BLOOD_DEV_CC`, or `BLOOD_TEST_CC` to `clang` to opt out per mode, or set `BLOOD_LIBLLVM` or `BLOOD_LLVM_DLL` to use another library. If `blood` is overridden with an LLVM version below 18 or from `23.0` through `23.1.6`, the wrapper falls back to Clang.
- The wrapper reads `BLOOD_NATIVE_TARGET` alongside `--target` and tracks which defaults it supplied itself, so nested `blood` invocations for Android, iOS, WebAssembly, or a custom `BLOOD_CC` do not inherit defaults from an outer wrapper.

## 0.10.0 - 2026-12-31

### Added

- `mkDevShell` includes `perf` on Linux so `blood profile --sample`, `--lines`, and `--callers` find it without per-project setup.
- `fetchBloodDeps` builds a Blood project's locked dependency cache on its own (exported from `lib`, `overlays.default`, `default.nix`, and each release's `blood.fetchBloodDeps`).
- Blood packages expose `stdStore` pointing at the sealed standard library directory.

### Changed

- The default release is Blood `v0.0.29`. It raises Blood's security floor from `v0.0.26` to `v0.0.29`, so a project that pins an older release must upgrade or set `allowOldToolchain = true`.

### Fixed

- Fixed-output and offline dependency fetches create `$out` before running `blood pkg fetch`, preventing macOS failures when Blood checks `/nix/store` writability and guaranteeing `$out` exists when recording offline refusals.
- Fixed-output dependency fetches fail when `package.lock` is missing after patches or modified by `blood pkg fetch`.
- `mkDevShell`'s cache seeding preserves existing dangling symlinks and avoids clobbering concurrent entries.

## 0.9.0 - 2026-12-30

### Changed

- The default release is Blood `v0.0.28`.

## 0.8.0 - 2026-12-30

### Changed

- The default release is Blood `v0.0.27`.

## 0.7.0 - 2026-12-28

### Changed

- The default release is Blood `v0.0.26`. It raises Blood's security floor from `v0.0.24` to `v0.0.26`, so a project that pins an older release must upgrade or set `allowOldToolchain = true`.

## 0.6.0 - 2026-12-27

### Changed

- The default release is Blood `v0.0.25`.

## 0.5.0 - 2026-12-26

### Changed

- The default release is Blood `v0.0.24`. It raises Blood's security floor from `v0.0.23` to `v0.0.24`, so a project that pins an older release must upgrade or set `allowOldToolchain = true`.

### Fixed

- `lib.getExe` returns `bin/<name>.exe` for a Windows program from `buildBloodPackage`. It used to leave out `.exe`.
- `default.nix` has the `blood_0_0_23` style attributes, like the overlay. They used to be only in its `bloodByAttribute`.
- An overlay that defines `release`, `version` or `pins` no longer breaks `blood-nvim`, `blood-ui`, `blood-vscode`, `blood-zed` or `tree-sitter-blood`.

## 0.4.1 - 2026-12-25

### Added

- `blood-nvim` has all of upstream's Neovim files. It now indents Blood code, `gq` wraps `//` and `///` comments, and it has Tree-sitter queries for folds.
- The README of `blood-vscode` includes upstream's guide to debugging with breakpoints and CodeLLDB.
- Automatic releases of blood-nix. When the default Blood release changes and passes its rebuild from source, a new minor version is tagged and published to GitHub and FlakeHub.
- A workflow that opens an issue when a new default release changes its editor support, release assets, executables, native libraries or build targets. Run `just upstream-diff` for the same report.

### Changed

- `blood-nvim` uses upstream's filetype settings, which leave `tabstop` alone. It used to set `tabstop` to 4.

### Fixed

- `blood-nvim` no longer includes `indents.scm`, `brackets.scm` and `outline.scm`, which are for Zed.

## 0.4.0 - 2026-12-25

### Added

- Tagged releases on [FlakeHub](https://flakehub.com/flake/grisetio/blood-nix). A flake input can follow them with `https://flakehub.com/f/grisetio/blood-nix/0.*`.

### Changed

- The default release is Blood `v0.0.23`. It raises Blood's security floor from `v0.0.20` to `v0.0.23`, so a project that pins an older release must upgrade or set `allowOldToolchain = true`.
- With `depsHash`, `buildBloodPackage` downloads the packages again when the Blood release changes. It used to reuse the old download, which `v0.0.23` refuses with `missing or invalid package provenance receipt`. If you move a project to `v0.0.23`, replace its `depsHash` with the hash that Nix reports.

### Fixed

- `mkDevShell` puts packages where Blood `v0.0.23` reads them, in `~/.cache/blood/v1/pkgs`, and follows `BLOOD_CACHE_DIR`. Shells with an older compiler still use `~/.cache/blood/pkgs`.
- `mkDevShell` creates the package cache so that only you can write to it. Blood `v0.0.23` ignores a cache that your group can write to.

## 0.3.0 - 2026-12-25

### Added

- `lib.<system>.mkDevShell`, a dev shell with the compiler a project pins and the matching agent skill in `BLOOD_NIX_SKILL`.
- `mkDevShell` puts the packages in `package.lock` into Blood's package cache before the shell opens, so `blood check`, `blood build` and `blood test` work offline. Set `seedDeps = false` to turn this off, for example for a private repository.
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
- A workflow that runs `just verify-source` on `x86_64-linux` and `aarch64-linux` after `pkgs/releases.json` changes on `main`. It opens an issue if either system fails, and it never blocks an update.
- `lld` on the `blood` package, the LLD that `blood` uses.

### Changed

- `lib.<system>.buildBloodPackage` and the overlay's `buildBloodPackage` use the release that `workspace.blood`, `package.blood` or `package.lock` pins. They used to build every project with the default release. A pin that blood-nix does not have, or one below Blood's security floor, is now an error.
- The templates' dev shells use the compiler the project pins.
- The NixOS, nix-darwin and Home Manager modules install `blood.lld` on Linux instead of `pkgs.lld`. If you install `pkgs.lld` yourself, yours is used instead.

### Fixed

- On Linux, C sources built with `-Werror` compile in `blood test` and `blood build --dev`. They failed because Nix's `_FORTIFY_SOURCE` hardening needs an optimized build. Optimized builds keep it.
- On Linux, programs built in a plain `pkgs.mkShell` find the C libraries from `buildInputs` when they run. They used to stop with `cannot open shared object file`.
- `buildBloodPackage` builds native programs with `extraBuildFlags = ["--export-rt"]`. They failed with `--emit cannot combine with --export-rt`.

## 0.2.0 - 2026-12-24

### Added

- Every attested Blood release since `v0.0.19`, as `legacyPackages.<system>.blood_0_0_19` and so on, and by version in `legacyPackages.<system>.bloodReleases`. The overlay has both.
- `blood-nix-update --no-default`, which pins a release without making it the default.
- `commit`, `commitObject`, `oldestPin` and `seed` on the `blood` package.
- `.envrc` in every template.

### Changed

- The default release is Blood `v0.0.22`.
- `blood.skill` covers templates, builds and dev shells with Nix, and has this repository's README in `references/nix.md`.
- `blood-nix-update` pins only releases that pass `gh release verify`, and refuses to change a release that is already pinned. It now needs a signed-in GitHub CLI or `GH_TOKEN`.
- Sources come from the attested commit instead of the tag.
- `pkgs/releases.json` replaces `pkgs/pin.json` and keeps earlier releases.
- The update workflow runs every six hours instead of daily, and merges its pull request once CI passes.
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
