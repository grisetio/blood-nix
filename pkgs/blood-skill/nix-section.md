## Nix

Blood comes from `github:grisetio/blood-nix`. Use it in every repository instead of bare `blood new`, an install script, or a custom fetcher.

- **New repository:** run `git init`, then `nix flake init -t github:grisetio/blood-nix#app` (or `#lib`, `#workspace`), and rename `app`.
- **Existing `flake.nix`:** add `inputs.blood-nix = { url = "github:grisetio/blood-nix"; inputs.nixpkgs.follows = "nixpkgs"; };`, build with `blood-nix.lib.${system}.buildBloodPackage`, and extend your shell with `inputsFrom = [blood-nix.devShells.${system}.default];`.

Run `blood` as `nix develop -c blood` so the project's pinned compiler wins on `PATH`, and finish with `nix flake check`. Update the version via `nix flake update blood-nix`; the wrapper refuses `blood update`, `blood toolchain install`, and `blood toolchain default` (`BLOOD_TOOLCHAIN` defaults to `local`). Workspaces, C libraries, WebAssembly, and `depsHash`: [nix.md](references/nix.md).
