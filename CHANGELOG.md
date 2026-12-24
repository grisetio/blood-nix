# Changelog

This project follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## Unreleased

### Changed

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
