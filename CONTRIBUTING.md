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

## Layout

| Path | Contents |
|---|---|
| `pkgs/pin.json` | The pinned release. Change it with `just bump`. |
| `pkgs/blood/unwrapped.nix` | Unpacks the release and seals the standard library |
| `pkgs/blood/wrapper.sh` | Wrapper for `blood` and `blood-dev` |
| `pkgs/blood/cc.nix` | Clang with the system headers in its own directory, where Blood lets an external package's C sources read them |
| `pkgs/build-blood-package/` | `buildBloodPackage` |
| `pkgs/lld.nix` | LLD for builds and dev shells. Its `ld.lld` records where each C library is, which plain LLD does not. |
| `modules/` | `system.nix` for NixOS and nix-darwin, and `home-manager.nix` |
| `checks/` | Nix checks, the comment scanner and the lint tools CI downloads |

Blood records a hash of its own executable in `std-store/sysroot.k2` and rejects a store that another binary sealed. Linux builds patch the executable, so `unwrapped.nix` patches it first and then seals a new store. macOS builds keep the signed release as it is. Nothing may change `blood` or `std-store/` after that.

When Blood adds a global flag, add it to `seek_word` in `wrapper.sh`. Otherwise the update guard can miss a command that follows the flag.

## Repository settings

The update workflow authenticates with a repository-scoped GitHub App stored in `BUMP_APP_ID` and `BUMP_APP_PRIVATE_KEY` (`contents: write`, `pull_requests: write`) so pull requests trigger `ci.yml` natively and enable auto-merge once all four required checks pass on `main`.
