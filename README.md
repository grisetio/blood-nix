<p align="center">
  <img src="https://raw.githubusercontent.com/grisetio/blood-nix/assets/blood-nix.gif" alt="Hollow glass Nix logo filling with blood" width="160">
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/grisetio/blood-nix/assets/blood-nix-wordmark-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/grisetio/blood-nix/assets/blood-nix-wordmark-light.svg">
    <img src="https://raw.githubusercontent.com/grisetio/blood-nix/assets/blood-nix-wordmark-dark.svg" alt="BLOOD-NIX" width="219">
  </picture>
</p>

<p align="center">
  Hermetic Nix packages, modules, templates, and an offline builder for the <a href="https://github.com/anomalyco/blood">Blood programming language</a>.
</p>

<p align="center">
  <a href="https://github.com/grisetio/blood-nix/actions/workflows/ci.yml"><img src="https://github.com/grisetio/blood-nix/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI status"></a>
  <a href="https://github.com/grisetio/blood-nix/actions/workflows/verify-source.yml"><img src="https://github.com/grisetio/blood-nix/actions/workflows/verify-source.yml/badge.svg?branch=main" alt="Verify source status"></a>
  <a href="pkgs/releases.json"><img src="https://img.shields.io/badge/blood-v0.0.30-dc1f3a?style=flat&labelColor=090909" alt="Pinned Blood release"></a>
  <a href="#platforms"><img src="https://img.shields.io/badge/systems-linux%20%C2%B7%20darwin-30363d?style=flat&labelColor=090909" alt="Supported systems: Linux and macOS"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-30363d?style=flat&labelColor=090909" alt="MIT license"></a>
</p>

---

## Quick start

Run Blood without installing it:

```sh
nix run github:grisetio/blood-nix -- --version
```

Start a project:

```sh
nix flake init -t github:grisetio/blood-nix#app
nix develop
blood test
```

The templates are `app` (the default), `lib`, and `workspace`. Each has a `flake.nix`, tests, a dev shell, and an `AGENTS.md` for coding agents.

Add it to a flake:

```nix
{
  inputs.blood-nix = {
    url = "github:grisetio/blood-nix";
    inputs.nixpkgs.follows = "nixpkgs";
  };
}
```

That URL follows `main`. To follow tagged releases instead, use [FlakeHub](https://flakehub.com/flake/grisetio/blood-nix):

```nix
url = "https://flakehub.com/f/grisetio/blood-nix/0.*";
```

### Without flakes

`default.nix` gives you the same packages and builders with your own nixpkgs:

```nix
{pkgs ? import <nixpkgs> {}}: let
  blood-nix = import (builtins.fetchTarball "https://github.com/grisetio/blood-nix/archive/main.tar.gz") {inherit pkgs;};
in
  blood-nix.buildBloodPackage {
    pname = "app";
    version = "0.1.0";
    src = ./.;
  }
```

To pin blood-nix, put a commit in place of `main` and give `fetchTarball` its `sha256`. `blood-nix` has every package below, plus `bloodReleases`, `buildBloodPackage`, `mkDevShell`, and `selectBlood`. In a checkout, `nix-build -A blood` builds the default release. The modules and templates need the flake.

## Platforms

| System | Compiler | Requirements |
|---|---|---|
| `x86_64-linux` | Upstream release, patched for Nix with bundled C headers | x86-64-v3 CPU |
| `aarch64-linux` | Upstream release, patched for Nix with bundled C headers | Any 64-bit Arm CPU for `blood` itself. Programs it compiles need Armv8.2 with dot product, unless you set `BLOOD_CPU=generic`. |
| `aarch64-darwin` | Upstream release, Nix Clang and Apple SDK defaults | macOS 15 or later; programs link without Xcode |

There is no binary cache to add or trust. On Linux, Nix patches the released compiler and then seals its standard library again on your machine, because Blood rejects a library that a different binary sealed. That is the only slow step in installing `blood`. It takes about two minutes of CPU time, spread over all cores, and runs once per release.

## Outputs

<details>
<summary>All flake outputs (packages, modules, overlays, templates)</summary>

| Output | What it provides |
|---|---|
| `packages.<system>.default`, `blood` | `blood`, `blood-dev`, and the precompiled standard library |
| `packages.<system>.blood-skill` | Upstream's agent skill, extracted from the release |
| `packages.<system>.blood-skill-nix` | The same skill, changed for Blood installed with Nix |
| `packages.<system>.blood-nvim` | Neovim plugin with filetype detection, indentation, Tree-sitter highlighting, and the language server |
| `packages.<system>.blood-vscode` | VS Code extension `anomalyco.blood`, with syntax highlighting, breakpoints, and the language server |
| `packages.<system>.blood-zed` | Zed extension with a WebAssembly Tree-sitter grammar and the language server |
| `packages.<system>.blood-ui` | Libraries for programs that use Blood's [`ui`](#native-ui) package |
| `packages.<system>.tree-sitter-blood` | Compiled grammar in `parser`, with `queries/*.scm` |
| `packages.<system>.update`, `apps.<system>.update` | `blood-nix-update`, which verifies and pins a release in a checkout of this repository |
| `legacyPackages.<system>.blood_0_0_30` | One pinned Blood release. Every release in `pkgs/releases.json` has such an attribute. |
| `legacyPackages.<system>.bloodReleases` | The same packages by version, such as `bloodReleases."0.0.30"` |
| `lib.<system>.buildBloodPackage` | Offline builder for Blood packages, with the compiler the project pins |
| `lib.<system>.fetchBloodDeps` | Offline dependency cache for a Blood project, for custom builders |
| `lib.<system>.mkDevShell` | Dev shell with the compiler the project pins |
| `lib.<system>.selectBlood` | The Blood package a project pins |
| `overlays.default` | `blood`, `blood-skill`, `blood-skill-nix`, `blood-nvim`, `blood-ui`, `blood-vscode`, `blood-zed`, `tree-sitter-blood`, `buildBloodPackage`, `fetchBloodDeps`, `bloodReleases`, and the `blood_0_0_30` style attributes |
| `nixosModules.default`, `darwinModules.default` | `programs.blood` for NixOS and nix-darwin |
| `homeManagerModules.default` | `programs.blood` for Home Manager, with the agent skill and editor support |
| `devShells.<system>.default` | The default Blood release, Git, and LLD, plus Clang and `perf` on Linux |
| `templates.{app,lib,workspace}` | Starter projects |

</details>

## Build a Blood package

```nix
blood-nix.lib.${system}.buildBloodPackage {
  pname = "app";
  version = "0.1.0";
  src = ./.;
}
```

This builds the `entry` from `package.blood` in release mode, runs `blood check` and `blood test`, and installs `$out/bin/app`.

<details>
<summary>Builder arguments and output layouts</summary>

| Argument | Default | Meaning |
|---|---|---|
| `entry` | `null` | Entry point, such as `"app.main"`. A workspace needs one, because its root has no `package.blood`. |
| `binName` | `pname` | Name of the installed file |
| `target` | `null` | Value for `--target`, such as `"wasm32"` |
| `emit` | `"exe"` | `"exe"`, `"cdylib"`, `"dylib"`, `"staticlib"`, or `"source"` |
| `release` | `true` | Build with `--release`, or `--dev` when `false` |
| `doCheck` | `true` | Run `blood check` and `blood test`. A package with no tests fails here. |
| `doLint` | `false` | Run `blood lint` |
| `extraBuildFlags` | `[]` | More `blood build` arguments |
| `extraTestFlags` | `[]` | More `blood test` arguments |
| `depsHash` | `null` | One hash for all external packages, if Nix can't use [`package.lock`](#external-dependencies) |
| `toolchain` | `null` | Blood version to use, as an `"X.Y.Z"` string. It wins over the version that the project [pins](#compiler-version). |
| `lockFile` | `null` | A `package.lock` to use instead of the one in `src`. With `depsHash`, only the version comes from it. |
| `allowOldToolchain` | `false` | Allow a version below Blood's security floor |
| `blood` | `null` | Blood package to use, whatever the project pins |

Other attributes, such as `nativeBuildInputs`, `buildInputs`, `env`, `postInstall`, `passthru`, and `meta`, go to `mkDerivation`.

| Build | Installed file |
|---|---|
| `emit = "exe"` | `bin/<binName>` |
| `emit = "cdylib"` or `"dylib"` | `lib/lib<binName>.so`, or `.dylib` on macOS |
| `emit = "staticlib"` | `lib/lib<binName>.a` |
| A WebAssembly target | `lib/<binName>.wasm` |
| `emit = "source"` | `share/blood/<pname>/`, for a library with no program or C exports |

</details>

### C libraries

Name the library and the symbols you call in `package.blood`, and put its Nix package in `buildInputs`:

```blood
Package {
    name: "app"
    entry: "app.main"
    ffi: Ffi {
        symbols: ["crc32_z"]
        common: Link { libs: ["z"] }
    }
}
```

```nix
blood-nix.lib.${system}.buildBloodPackage {
  pname = "app";
  version = "0.1.0";
  src = ./.;
  buildInputs = [pkgs.zlib];
}
```

The compiler then finds the library and its headers, and the program finds the library when it runs. Tools that run during the build go in `nativeBuildInputs`. `blood guide ffi` covers the Blood side.

To use the library in a dev shell on Linux, add it there too:

```nix
blood-nix.lib.${system}.mkDevShell {
  src = ./.;
  buildInputs = [pkgs.zlib];
}
```

A plain `pkgs.mkShell` with `blood` in `packages` works the same way.

### Native UI

`packages.<system>.blood-ui` has the libraries that Blood's `ui` package needs. Add it to `buildInputs`, here and in `mkDevShell`:

```nix
blood-nix.lib.${system}.buildBloodPackage {
  pname = "app";
  version = "0.1.0";
  src = ./.;
  entry = "app.main";
  extraTestFlags = ["app"];
  buildInputs = [blood-nix.packages.${system}.blood-ui];
}
```

On Linux, it brings wgpu-native, HarfBuzz, FreeType, Fontconfig, Wayland, xkbcommon and XCB. The program finds the Vulkan loader on its own, but the computer it runs on needs a Vulkan driver. On macOS, `ui` uses only Apple's frameworks, so `blood-ui` adds nothing.

Blood can't compile `ui` as a fetched dependency on Linux yet ([anomalyco/blood#229](https://github.com/anomalyco/blood/issues/229)), so keep a copy in your workspace. Take it from the Blood release that builds your project:

```sh
source=$(nix build --no-link --print-out-paths "git+file://$PWD#default.blood.source")
mkdir -p pkg
cp -r --no-preserve=mode "$source"/pkg/{abi,color,gpu,motion,ui,verify} pkg/
```

Replace `default` with your package attribute if needed. Then list the packages in `workspace.blood`. `extraTestFlags` above limits `blood test` to your own package.

```blood
Workspace {
    members: ["app", "pkg/abi", "pkg/color", "pkg/gpu", "pkg/motion", "pkg/ui", "pkg/ui/authority", "pkg/ui/doc", "pkg/ui/handoff", "pkg/ui/render_plan", "pkg/ui/tokens", "pkg/verify"]
}
```

### Dev shell

`mkDevShell` gives a project the same compiler as its build, plus Git and LLD, and Clang and `perf` on Linux:

```nix
devShells.default = blood-nix.lib.${system}.mkDevShell {
  src = ./.;
  packages = [pkgs.wasmtime];
};
```

On Linux, `perf` lets `blood profile --sample`, `--lines`, and `--callers` run without per-project setup. Hosts that restrict `kernel.perf_event_paranoid` or hide PMU counters still need host permission to sample.

It takes the same `toolchain`, `lockFile`, `allowOldToolchain` and `blood` arguments as `buildBloodPackage`. Other attributes, such as `buildInputs` and `shellHook`, go to `mkShellNoCC`. In the shell, `BLOOD_NIX_SKILL` is the directory of the agent skill for that compiler.

The packages in `package.lock`, along with any prebuilt `Ffi.archives` declared by your local manifests or official Blood dependencies, are ready when the shell opens, so `blood check`, `blood build`, and `blood test` work offline. Nix gets them [the same way as for a build](#external-dependencies). Before your `shellHook` runs, the shell copies any missing packages and native archive slots into Blood's package cache. On Linux and macOS, that is `~/.cache/blood/v1/pkgs` unless you set `BLOOD_PKG_CACHE`, `BLOOD_CACHE_DIR` or `XDG_CACHE_HOME`. Older releases read `~/.cache/blood/pkgs` and ignore `BLOOD_CACHE_DIR`, so shells with those releases do too. The shell never changes a package or native archive that is already there, so `blood pkg add` and `blood pkg update` work as usual.

The shell leaves the packages to `blood pkg fetch` in these cases:

- `src` is missing, or a derivation produces it.
- A package in the lock has no commit hash or no `https://` URL.
- The lock pins Blood's own packages to a different release than the shell's compiler. Run `blood pkg update` instead.

To turn this off, set `seedDeps = false`. You need that if a package comes from a private repository, because Nix can't download it and the shell won't open.

### Compiler version

`buildBloodPackage`, `mkDevShell` and `selectBlood` use the first version they find:

1. The `toolchain` argument.
2. `toolchain:` in `workspace.blood`. If there is no `workspace.blood`, `toolchain:` in `package.blood`.
3. The Blood release that `package.lock` pins for Blood's own packages, such as `md`. Blood refuses such a lock from any other release.
4. The default release.

A version that blood-nix does not have is an error. A version below Blood's security floor is one too, unless you set `allowOldToolchain = true` or pass an explicit `blood` package directly.

These files are read from the top of `src`, without import from derivation. If a derivation such as `fetchFromGitHub` produces `src`, they can't be read, so you get the default release, and a build that needs external packages stops. Point `lockFile` at a copy of `package.lock` in your repository, or set `toolchain` and `depsHash`. Do the same if you set `sourceRoot`.

### External dependencies

Run `blood pkg add` and commit `package.lock`. `buildBloodPackage` reads the packages from it, so there is no hash to copy or update:

- Blood's own packages, such as `md`, `crypto.awslc`, and `tls.awslc`, come from the source of the release that builds your project. Any pinned `Ffi.archives` declared by Blood's official packages (when `allow_ffi: true` is locked) or by your local workspace manifests are fetched by Nix and staged into `native/<sha256>/` for the host and requested `target`.
- For other Git packages, Nix downloads the locked commit. The repository must be public and have an `https://` URL.

The build itself has no network access. Git object IDs prove that the files belong to the locked commit, and that a locked tag points to it. Native archives are verified against their pinned SHA-256 digests and inspected before unpacking. Blood then checks each package against its hash in `package.lock`.

Use `depsHash` instead in these cases:

- A derivation produces `src`, and you have no copy of its `package.lock` for `lockFile`.
- A patch changes `package.lock` or a local `Ffi.archives` list.
- A package's repository has submodules.
- A third-party Git dependency declares its own `Ffi.archives`.
- You want one hash for all packages.

To set it:

1. Set `depsHash = nixpkgs.lib.fakeHash;` and build.
2. Copy the hash from the `got:` line into `depsHash`.

Repeat this when `package.lock` changes, or when Nix reports a hash mismatch after you move to another Blood release.

To build the dependency cache on its own, call `blood-nix.lib.${system}.fetchBloodDeps`. The overlay, `import blood-nix { inherit pkgs; }`, and each release's `blood.fetchBloodDeps` expose the same helper. Pass `pname`, `version`, and `src`, plus any compiler arguments (`blood`, `toolchain`, `allowOldToolchain`), dependency arguments (`lockFile`, `target`, `depsHash`, `env`), and patch or unpack arguments (`sourceRoot`, `postUnpack`, `prePatch`, `patches`, `postPatch`) that you would pass to `buildBloodPackage`.

`fetchBloodDeps` returns a derivation holding Blood's package cache and receipts, or `null` in automatic mode when Nix finds no locked external packages or local `Ffi.archives`. `buildBloodPackage` exposes the same result as `package.bloodDeps`. To use the cache in a custom builder, copy it to a writable directory and set `BLOOD_PKG_CACHE` to the copy. In `depsHash` mode, a fresh fetch requires `package.lock` to exist in the unpacked source after patches and fails if `blood pkg fetch` modifies it; when `target` differs from the host, it also fetches that target's `Ffi.archives` using `BLOOD_NATIVE_TARGET`. Once the fixed-output store path is cached, Nix reuses it without re-running the fetch, and `lockFile` is still used only for toolchain selection.

Each Blood package also exposes `blood.stdStore` for its sealed standard library directory, `blood.libllvm` for Nix's `libLLVM`, `blood.nativeArchives` for the release's official `Ffi.archives` metadata, and `blood.source` for the compiler's attested source tree.

## Pin a specific Blood release

`blood` is the default release. Every attested release stays available from `v0.0.19` on:

```sh
nix run github:grisetio/blood-nix#blood_0_0_30 -- --version
```

A project that pins a release [gets it automatically](#compiler-version). Each release is also a full package with its own `skill`, `stdStore`, `buildBloodPackage`, and `fetchBloodDeps` that ignore the project's pin, and the modules accept it as `package`:

```nix
blood-nix.legacyPackages.${system}.blood_0_0_30.buildBloodPackage {
  pname = "app";
  version = "0.1.0";
  src = ./.;
}
```

To choose by version string, use `blood-nix.legacyPackages.${system}.bloodReleases."0.0.30"`.

## Install with a module

NixOS and nix-darwin take the same options. Import `nixosModules.default` or `darwinModules.default`:

```nix
{
  imports = [blood-nix.nixosModules.default];
  programs.blood = {
    enable = true;
    extraPackages = [pkgs.wasmtime];
  };
}
```

The Home Manager module can also install the agent skill:

```nix
{
  imports = [blood-nix.homeManagerModules.default];
  programs.blood = {
    enable = true;
    skill = {
      enable = true;
      targets.opencode = false;
    };
  };
}
```

`skill.enable` installs the skill for every agent below. Set a target to `false` to skip it.

| `skill.targets` | Directory under `$HOME` |
|---|---|
| `claudeCode` | `.claude/skills/blood` |
| `codex` | `.codex/skills/blood` |
| `antigravity` | `.gemini/antigravity/skills/blood` |
| `opencode` | `.config/opencode/skills/blood` |

The module installs `blood.skill`, which removes upstream's `## Install` section, prepends a `## Nix` section pointing at `github:grisetio/blood-nix`, and adds `references/nix.md`. For the default release, that is `packages.<system>.blood-skill-nix`. `packages.<system>.blood-skill` holds the original.

Every module has `package` and `extraPackages` options. On Linux, each one also installs `blood.lld`, the LLD that `blood` uses. If you install `pkgs.lld` yourself, yours is used instead.

### Editors

The Home Manager module can add Blood support to editors that Home Manager manages:

```nix
{
  programs.neovim.enable = true;
  programs.blood = {
    enable = true;
    editors.neovim.enable = true;
  };
}
```

| `editors` | Needs | What it adds |
|---|---|---|
| `neovim` | `programs.neovim.enable` | Filetype detection, indentation, Tree-sitter highlighting, and the language server |
| `vscode` | `programs.vscode.enable` | Syntax highlighting, breakpoints, and the language server, in the profile that `editors.vscode.profile` names |
| `zed` | `programs.zed-editor.enable` | Tree-sitter highlighting, indentation, bracket matching, the outline, and the language server |
| `helix` | `programs.helix.enable` | Tree-sitter highlighting, indentation, and the language server |

Each editor runs `blood lsp` with the `blood` on your `PATH`. Start the editor in a project's dev shell to use the compiler that the project pins.

Highlighting and the language server need Neovim 0.11 or later. To turn the language server off in Neovim, set `vim.g.blood_lsp = false` in `init.lua`. Folds are off until you set `foldmethod` to `expr` and `foldexpr` to `v:lua.vim.treesitter.foldexpr()`.

The VS Code extension needs VS Code 1.91 or later, or an editor built on it, such as VSCodium, Cursor, or Windsurf. The language server starts only in a workspace you trust. These settings control it. Reload the window after you change one.

| Setting | Default | Meaning |
|---|---|---|
| `blood.lsp.enable` | `true` | Run the language server. Highlighting works without it. |
| `blood.lsp.path` | `"blood"` | Executable to run. A plain name is looked up on `PATH`. |
| `blood.lsp.arguments` | `["lsp"]` | Every argument for the executable. Put global flags such as `--db` before `lsp`. |
| `blood.lsp.env` | `{}` | Environment variables to add to the editor's own |

To debug a program with breakpoints, follow the guide on the extension's page in VS Code.

Without Home Manager, add `packages.<system>.blood-nvim` to your Neovim plugins, or `packages.<system>.blood-vscode` to your VS Code extensions.

#### Zed

Set `programs.blood.editors.zed.enable = true` to link the compiled extension into Zed's data directory. To keep the syntax features and turn off `blood lsp`, set `programs.zed-editor.userSettings.languages.Blood.language_servers = ["!blood" "..."];`.

Without Home Manager, link `packages.<system>.blood-zed` to `$XDG_DATA_HOME/zed/extensions/installed/blood` on Linux (`XDG_DATA_HOME` defaults to `~/.local/share`) or `~/Library/Application Support/Zed/extensions/installed/blood` on macOS. Restart Zed if it was running during installation.

Zed looks up `blood` on the project's `PATH`. To use a particular store and branch, set `lsp.blood` in the project's `.zed/settings.json` or configure it in Home Manager.

```nix
programs.zed-editor.userSettings.lsp.blood.binary.arguments = [
  "--db" ".blood/store"
  "--store-branch" "main"
  "lsp"
];
```

If you set `binary.path` or `binary.arguments`, supply the full argument list, including `"lsp"`. Set environment variables such as `BLOOD_DB` and `BLOOD_STD_STORE` in `binary.env`. Zed also sends `initialization_options` at startup and `settings` as workspace configuration. `blood lsp` ignores both JSON values until upstream adds support for them.

## How the wrapper behaves

- **Updates come from Nix.** `blood update`, `blood toolchain install`, and `blood toolchain default` exit with status 2 and say what to do instead.
- **The installed compiler runs.** `BLOOD_TOOLCHAIN` defaults to `local`, so a project's `toolchain:` pin does not download another compiler. `buildBloodPackage` and `mkDevShell` follow the pin instead. Set `BLOOD_TOOLCHAIN` to choose one yourself.
- **Tools are there when you need them.** LLD follows your own `PATH`, so your version wins. The LLD that comes with `blood` records where each Nix library is, so programs find their libraries when they run. Plain `pkgs.lld` doesn't. `BLOOD_GIT` defaults to Nix's `git` so `blood pkg` does not hit macOS's `/usr/bin/git` shim inside sandboxed builds; set `BLOOD_GIT` to an absolute path to use a different Git. The wrapper also appends `curl`, `gzip`, and `tar`/`bsdtar` (`libarchive`) to `PATH` as fallbacks so Blood can download and unpack `Ffi.archives` in minimal environments.
- **Native builds compile Blood IR in process with `libLLVM`.** The wrapper points `BLOOD_LIBLLVM` at Nix's `libLLVM.so` on Linux and `libLLVM.dylib` on macOS, which Blood packages also expose as `blood.libllvm`. That library comes from the same LLVM toolchain as `blood.cc`, so it adds no extra store paths. On Linux, `BLOOD_RELEASE_CC`, `BLOOD_DEV_CC`, and `BLOOD_TEST_CC` default to `libllvm` for Linux targets. On macOS, `BLOOD_RELEASE_CC` defaults to `libllvm` for native Apple Silicon targets, while dev and test builds keep upstream's defaults. Set `BLOOD_RELEASE_CC=clang`, `BLOOD_DEV_CC=clang`, or `BLOOD_TEST_CC=clang` to opt out per mode, or set `BLOOD_LIBLLVM` or `BLOOD_LLVM_DLL` to choose your own library. If you override `blood` with an LLVM version below 18 or an upstream LLVM 23 release with a known loop-vectorization miscompile, the wrapper falls back to Clang.
- **The right Clang is used.** `BLOOD_CC` defaults to Nix's wrapped `clang` for C sources, linking, LTO, PGO, sanitizers, and targets or modes that do not use `libLLVM`. A `clang` on your `PATH` is not used. If you set `BLOOD_CC` yourself, the wrapper uses your compiler and does not force `libllvm` unless you also set `BLOOD_RELEASE_CC`, `BLOOD_DEV_CC`, or `BLOOD_TEST_CC`. On Linux, Nix's `_FORTIFY_SOURCE` hardening stays on for optimized builds and is off for unoptimized ones such as `blood test`, because glibc warns about that combination and `-Werror` would turn the warning into an error.
- **macOS programs link without Xcode.** `SDKROOT` defaults to Nix's Apple SDK. If you set `SDKROOT` or `DEVELOPER_DIR`, your choice wins. Blood still calls Apple's own tools for static libraries, and for dynamic libraries built without LTO, so those need the Xcode command line tools.
- **C sources in external packages compile on Linux.** Blood lets an external package's C sources read only the package's own files and the headers beside the compiler. The default Clang therefore carries the glibc and Linux kernel headers.
- **WebAssembly builds work.** For WebAssembly targets on macOS, `BLOOD_CC` defaults to LLVM's unwrapped Clang, because the wrapped one is set up for macOS programs. Nix's hardening flags are off for these targets, because Clang rejects some of them.
- **Android and iOS builds use their own toolchains.** For Android, iOS, Mac Catalyst, tvOS, visionOS, and watchOS targets, the wrapper does not set `BLOOD_CC`, `SDKROOT`, or `libLLVM` defaults, so Blood finds the Android NDK or Xcode itself.
- **Nested `blood` commands choose their own defaults.** The wrapper reads the target from both `--target` and `BLOOD_NATIVE_TARGET`, and it tracks which defaults it supplied itself. If one `blood` command runs another for Android, iOS, WebAssembly, or with a custom `BLOOD_CC`, the child does not inherit defaults from the outer wrapper.

> [!NOTE]
> Blood still refuses headers from `buildInputs` inside external packages ([anomalyco/blood#1775](https://github.com/anomalyco/blood/issues/1775)). C sources in your own package can use them.

Override the package to change the update policy:

```nix
blood-nix.packages.${system}.blood.override {
  updateHint = "ask the platform team for a new version";
}
```

`allowSelfUpdate = true` lets the update commands through. Compilers they install go under `~/.blood` and run only when you set `BLOOD_TOOLCHAIN` to their version. On NixOS, they also need a dynamic linker such as nix-ld.

## Update Blood

An automated workflow checks for new releases every six hours, opens a pull request, and merges once CI passes on all three platforms. It fails if `main` is still missing a Blood release 24 hours after upstream published it. To pin a release by hand, run this in a checkout:

```sh
just bump
just bump 0.0.30
just bump --no-default 0.0.30
```

The first two also make the release the default and keep the version examples in `README.md` in sync. All of them need a signed-in [GitHub CLI](https://cli.github.com).

The updater pins only releases that pass `gh release verify`, which checks GitHub's signed attestation. The commit and the archive hashes come from that attestation, and the source comes from the attested commit instead of the tag. If a pinned release later changes upstream, the updater refuses it.

## Rebuild a release from source

blood-nix installs the compiler that upstream built. To check that compiler against its source, run this in a checkout:

```sh
just verify-source
```

This compiles Blood four times in one Nix build, which takes about 30 minutes and 9 GiB of memory. The source is the release's attested commit. The seed is the older official compiler that upstream builds the release with, pinned by a hash in that same source.

| Compiler | Built by |
|---|---|
| `stage1` | The seed |
| `stage2` | `stage1` |
| `stage3` | `stage2` |
| `official-rebuild` | The official compiler that blood-nix installs |

Two pairs must be the same, byte for byte:

- **`stage2` and `stage3`.** The compiler built from this source reproduces itself.
- **`stage2` and `official-rebuild`.** The official compiler turns this source into the same program as the compiler built from it.

The official file itself is different from `stage2`, because upstream builds it with other tools. For Linux, upstream uses Ubuntu's Clang 18, links against AlmaLinux 8 libraries, and turns on link-time optimization, plus profile-guided optimization on `x86_64`. This check uses Nix's Clang for every build. So a pass shows that both compilers give the same output for Blood's own source. It doesn't show that upstream built the official file from that source, and it can't find a flaw that the seed passes on to every compiler it builds.

The report has the SHA-256, build time, and peak memory of each compiler. To check another pinned release, add its version to the command. This works only on systems that have a pinned seed, and only while upstream still publishes that seed. The seed of `v0.0.19` is gone, so that release can't be checked.

`just ci` doesn't run this check. The [Verify source](.github/workflows/verify-source.yml) workflow runs it for the default release on `x86_64-linux` and `aarch64-linux` after a change to `pkgs/releases.json` reaches `main`, so it never holds up an update. A new minor version of blood-nix waits for it to pass. If either system fails, the workflow opens an issue, or comments on the one that is already open. You can also start it by hand with a version.

See [CONTRIBUTING.md](CONTRIBUTING.md) for development, [CHANGELOG.md](CHANGELOG.md) for changes, and [SECURITY.md](SECURITY.md) for reporting vulnerabilities. This repository is under the [MIT license](LICENSE).
