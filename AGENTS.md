# AGENTS.md

- Drive builds, checks, formatting and tests through the `Justfile`. Run `just ci` before you hand work back.
- Write flake URIs as `git+file://`, and build with `nix build --no-link`.
- Change `pkgs/releases.json` only with `just bump`.
- Encode invariants in code, names, types, lints and tests first, and put historical rationale in commit messages. Delete a rule here once a check enforces it.
- Keep public docs free of private hostnames and tools.
- Make one atomic commit per task.
