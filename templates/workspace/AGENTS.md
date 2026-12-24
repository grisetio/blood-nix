# AGENTS.md

This is a Blood workspace built with Nix. `workspace.blood` lists its packages.

- Run every command inside `nix develop`, or let direnv load it. The shell has the Blood compiler that this project pins, LLD, and the C headers. Do not install Blood another way.
- Read `$BLOOD_NIX_SKILL/SKILL.md` before you write Blood code or change the Nix build. The shell sets `BLOOD_NIX_SKILL` to the skill for this compiler.
- Before you finish, run `blood check`, `blood test`, `nix flake check`, and `nix build --no-link`.
- After `blood pkg add`, commit `package.lock`. The Nix build reads the packages from it offline, so there is no hash to update.
- Run `git add` on new files before a Nix command, because Nix ignores files that Git does not track.
