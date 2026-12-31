# Contributing

## Set up

Install Nix with flakes enabled and [just](https://just.systems). Recipes fetch their other tools through `nix develop`. To stay in that shell, run:

```sh
nix develop "git+file://$PWD#ci"
```

Run `git add -N <file>` on new files, because Nix ignores files that Git does not track.

## Check your change

| Command | What it does |
|---|---|
| `just fmt` | Formats Nix files and the `Justfile` |
| `just fmt-check` | Fails on unformatted files |
| `just lint` | Runs deadnix, ShellCheck and actionlint |
| `just no-comments` | Fails on comments in code |
| `just test` | Runs the unit tests (`--verbose` lists each one) |
| `just check` | Evaluates every system, then builds this system's checks and packages (`--verbose` streams logs) |
| `just ci` | Runs all of the above except `just fmt` |
| `just check-platform` | Builds the packages and the checks that depend on the platform. CI runs it on each system, with `--all-systems` on `x86_64-linux`. |
| `just verify-source` | [Rebuilds the default release from source](README.md#rebuild-a-release-from-source) in about 30 minutes. `just ci` only evaluates it. Pass a version to rebuild another release. |
| `just upstream-diff` | Prints what the default release ships that the one pinned before it does not, and the reverse. Pass a version, and then an older one, to compare other releases. It needs `gh auth login` or `GH_TOKEN`. |

## Layout

| Path | Contents |
|---|---|
| `default.nix` | The packages and builders without flakes |
| `pkgs/releases.json` | Every pinned release and the default one. Change it with `just bump`. |
| `pkgs/blood/unwrapped.nix` | Unpacks the release and seals the standard library |
| `pkgs/blood/wrapper.sh` | Wrapper for `blood` and `blood-dev` |
| `pkgs/blood/cc.nix` | Clang with the system headers in its own directory, where Blood lets an external package's C sources read them. It turns off `_FORTIFY_SOURCE` for `-O0`, which `blood test` passes. |
| `pkgs/build-blood-package/` | `buildBloodPackage` |
| `pkgs/build-blood-package/fetch-deps.nix` | `fetchBloodDeps`, the dependency cache builder shared by `buildBloodPackage` |
| `pkgs/build-blood-package/offline-deps.nix` | Gets the packages in `package.lock` without a hash. It rebuilds the Git mirror that `blood pkg fetch --offline` reads. For `mkDevShell`, it reports a lock that Blood refuses instead of failing. |
| `pkgs/build-blood-package/deps-attrs.nix` | The settings that builds and dev shells share when they get those packages |
| `pkgs/build-blood-package/git-mirror.sh` | Adds one commit to that mirror and proves that the files match it |
| `pkgs/build-blood-package/fetch-git-source.nix` | Downloads the files and the commit object of a package that isn't Blood's own |
| `pkgs/dev-shell.nix` | `mkDevShell` |
| `pkgs/seed-package-cache.sh` | Copies the packages in `package.lock` into the user's Blood cache when a dev shell opens |
| `pkgs/select-blood.nix` | `selectBlood`, which decides the compiler version for a project |
| `pkgs/lock.nix` | Reads `package.lock` and `toolchain:` during evaluation, and never builds anything to do it |
| `pkgs/blood-data.nix` | Parser for Blood's data files |
| `pkgs/blood-ui/` | `blood-ui`. Its copy of `libwgpu_native.so` records where the Vulkan loader is, because a library does not use the search path of the program that loads it. Its setup hook sets `INCLUDE`, which Clang ignores on Linux but Blood adds to its object cache key. Without that, a dev shell would reuse objects built before you added `blood-ui`. |
| `pkgs/blood-nvim/` | The Neovim plugin. It is upstream's `editors/nvim` plus the files in `runtime/`. If both have a file, upstream's is used. |
| `pkgs/blood-vscode/` | The VS Code extension. `manifest.json` adds keys to upstream's `package.json`, and the build fails if upstream defines one of them. `language-server.md` replaces `## Install` in upstream's README. |
| `pkgs/blood-vscode/client/` | Its language client, bundled into one file. After you change `package.json`, run `npm install --package-lock-only` there. |
| `pkgs/blood-zed/` | The Zed extension, with upstream's language files and a WebAssembly build of the grammar |
| `pkgs/blood-zed/adapter/` | Its language server adapter in Rust. After you change the dependencies in `Cargo.toml`, run `cargo update --workspace` there and commit `Cargo.lock`, because the build runs Cargo with `--frozen`. |
| `pkgs/blood-skill/` | The agent skill. `compose_skill.py` replaces upstream's install section with `nix-section.md` and adds two sections of the README as `references/nix.md`. |
| `pkgs/tree-sitter-blood/` | The Tree-sitter grammar, which the Neovim plugin and the Zed extension also use |
| `pkgs/lld.nix` | `blood.lld`, the LLD for the compiler, builds, dev shells and modules. Its `ld.lld` records where each C library is, which plain LLD does not. |
| `modules/` | `system.nix` for NixOS and nix-darwin, and `home-manager.nix` |
| `templates/` | The `app`, `lib` and `workspace` flake templates |
| `pkgs/update/bump.py` | `blood-nix-update`, which `just bump` and the update workflow run |
| `pkgs/update/release.py` | Dates `CHANGELOG.md` and plans the tag for the [Release workflow](#release-blood-nix) |
| `checks/source.nix`, `checks/verify_source.py` | `tests.source`, which `just verify-source` builds |
| `checks/source_check_plan.py` | Decides whether the Verify source workflow can rebuild a release on a system |
| `checks/upstream_diff.py` | Chooses the releases that `just upstream-diff` compares and writes its report |
| `checks/` | Nix checks, the comment scanner and the lint tools CI downloads |
| `tests/` | Unit tests for the Python scripts, which `just test` runs |

## Pin a release

`just bump` verifies a release before it writes `pkgs/releases.json`. It runs `gh release verify`, which needs `gh auth login` or `GH_TOKEN`.

| Command | What it does |
|---|---|
| `just bump` | Pins the latest release and makes it the default |
| `just bump 0.0.21` | Pins that release and makes it the default |
| `just bump --no-default 0.0.21` | Pins that release and keeps the current default |

Each entry holds what the updater verified:

| Field | Source |
|---|---|
| `commit` | The commit that the release attestation names |
| `commitObject` | That commit as Git stores it, in base64. Its SHA-1 is `commit`. |
| `sourceHash` | Nix hash of the source archive for `commit` |
| `platforms` | Release archives, with hashes from the attestation that also match `SHA256SUMS.txt` |
| `seed` | The older compiler that built the release, from `.github/release/seed.json`. It lists only the platforms that upstream lists. |

`oldestPin` is `OLDEST_CHECKOUT_PIN` from the default release's compiler, the oldest version Blood lets a project pin. The updater keeps every earlier entry and refuses to change one, because a published release must stay the same.

`project-selector` compares the compiler that blood-nix chooses with the one that Blood itself would run for the same manifest.

The `releases` check evaluates every release, but it runs only the newest one that is older than the default. It also evaluates `tests.source` for every release that pins a seed for the system, and fails if `tests.source` evaluates without one.

When a new default release reaches `main`, the Upstream changes workflow compares it with the default it replaced. It opens an issue only if one of these changed:

- Files and directories in `editors/`, except tests and Markdown
- The names of the release's assets. `platforms` can't show a new one, because the updater pins a fixed list.
- Executables in the `x86_64-linux` archive, outside `std-store/`
- `libs` in each `package.blood` under `pkg/`
- The `--emit` kinds and `--target` names of `blood build`, and the flags that its usage lists as alternatives to `--emit`

The comparison fails if it can't read one of them, and the workflow then opens the issue with a link to the failed run.

## Release blood-nix

The [Release](.github/workflows/release.yml) workflow makes every release from `CHANGELOG.md`:

| Version | How it starts |
|---|---|
| Minor, such as `0.5.0` | The default Blood release on `main` is newer than the one in the latest tag, and Verify source passed for it. The workflow opens a pull request that moves the `Unreleased` changes under a dated heading, and it merges once CI passes. |
| Patch, such as `0.5.1` | You open a pull request that adds a heading like `## 0.5.1 - 2027-01-31` below `## Unreleased`. |

When a new dated heading reaches `main`, the workflow tags that commit and creates the GitHub Release with its notes. The tag starts the FlakeHub workflow. A tag never moves, and a version older than the latest tag is refused.

If `Unreleased` doesn't name the new default Blood release, the pull request adds that entry. To change the notes, push a commit to the pull request, and the workflow leaves it alone from then on.

To retry after a failure, run the workflow by hand on `main`. It does only what is missing. A run by hand also skips the wait for Verify source.

## Compiler and standard library

Blood records a hash of its own executable in `std-store/sysroot.k2` and rejects a store that another binary sealed. Linux builds patch the executable, so `unwrapped.nix` patches it first and then seals a new store. macOS builds keep the signed release as it is. Nothing may change `blood` or `std-store/` after that.

When Blood adds a global flag, add it to `seek_word` in `wrapper.sh`. Otherwise the update guard can miss a command that follows the flag.

## Repository settings

The update and release workflows authenticate with a repository-scoped GitHub App stored in `BUMP_APP_ID` and `BUMP_APP_PRIVATE_KEY` (`contents: write`, `pull_requests: write`). Pull requests from the App trigger `ci.yml` and merge automatically once all four required checks pass on `main`. Tags from the App trigger `flakehub.yml`, which tags pushed with `GITHUB_TOKEN` would not.
