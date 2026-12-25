set positional-arguments

flake := "git+file://" + justfile_directory() + "?shallow=1"
ci_shell := if env("BLOOD_NIX_CI_SHELL", "") == "" { "nix develop '" + flake + "#ci' --command" } else { "" }
files := "find . -name '.?*' ! -name .github -prune -o -type f"

[private]
default:
    @just --list

[doc("Format Nix files and this Justfile")]
fmt:
    @{{ files }} -name '*.nix' -print0 | {{ ci_shell }} xargs -0 alejandra --quiet
    @just --fmt

[doc("Fail if a Nix file or this Justfile is not formatted")]
fmt-check:
    @{{ files }} -name '*.nix' -print0 | {{ ci_shell }} xargs -0 alejandra --quiet --check
    @just --fmt --check

[doc("Run every linter")]
lint: deadnix shellcheck actionlint

[doc("Fail on unused Nix bindings")]
deadnix:
    @{{ files }} -name '*.nix' -print0 | {{ ci_shell }} xargs -0 deadnix --fail

[doc("Lint shell scripts")]
shellcheck:
    @{{ files }} -name '*.sh' -print0 | {{ ci_shell }} xargs -0 shellcheck

[doc("Lint GitHub Actions workflows")]
actionlint:
    @{{ files }} -path './.github/workflows/*.yml' -print0 | {{ ci_shell }} xargs -0 actionlint

[doc("Fail on comments in code")]
no-comments:
    @{{ ci_shell }} python3 -E -s -B checks/no_comments.py .

[doc("Run the unit tests (--verbose lists each test)")]
test *args:
    @{{ ci_shell }} python3 -E -s -B -m unittest discover -s tests --quiet "$@"

[doc("Verify and pin a Blood release: just bump, or just bump <version> (--no-default keeps the default)")]
bump *args:
    @nix run '{{ flake }}#update' -- "$@"

[doc("Evaluate every system, then build this system's checks and packages (--verbose streams build logs)")]
check *args:
    #!/usr/bin/env bash
    set -euo pipefail
    flags=(--no-link)
    for arg in "$@"; do
      case "$arg" in
        --verbose) flags+=(--print-build-logs) ;;
        *) echo "just check: unknown argument $arg" >&2; exit 2 ;;
      esac
    done
    nix flake check --no-build --all-systems --no-allow-import-from-derivation '{{ flake }}'
    system=$(nix config show system)
    targets=()
    for output in checks packages; do
      names=$(nix eval --raw "{{ flake }}#$output.$system" --apply 'set: toString (builtins.attrNames set)')
      for name in $names; do
        targets+=("{{ flake }}#$output.$system.$name")
      done
    done
    nix build "${flags[@]}" "${targets[@]}"
    echo "built ${#targets[@]} checks and packages for $system"

[doc("Build this system's packages and the checks that depend on it (--all-systems adds the checks CI runs once, --print-targets only lists them)")]
check-platform *args:
    #!/usr/bin/env bash
    set -euo pipefail
    linted=" actionlint deadnix fmt shellcheck "
    portable=" no-comments unit-tests "
    skipped="$linted$portable"
    flags=(--no-link)
    print_targets=false
    for arg in "$@"; do
      case "$arg" in
        --all-systems) skipped="$linted" ;;
        --print-targets) print_targets=true ;;
        --verbose) flags+=(--print-build-logs) ;;
        *) echo "just check-platform: unknown argument $arg" >&2; exit 2 ;;
      esac
    done
    if [ "$skipped" = "$linted" ] && ! "$print_targets"; then
      nix flake check --no-build --all-systems --no-allow-import-from-derivation '{{ flake }}'
    fi
    system=$(nix config show system)
    targets=()
    packages=$(nix eval --raw "{{ flake }}#packages.$system" --apply 'set: toString (builtins.attrNames set)')
    for package in $packages; do
      targets+=("{{ flake }}#packages.$system.$package")
    done
    checks=$(nix eval --raw "{{ flake }}#checks.$system" --apply 'set: toString (builtins.attrNames set)')
    for check in $checks; do
      case "$skipped" in
        *" $check "*) ;;
        *) targets+=("{{ flake }}#checks.$system.$check") ;;
      esac
    done
    if "$print_targets"; then
      printf '%s\n' "${targets[@]}"
      exit
    fi
    nix build "${flags[@]}" "${targets[@]}"
    printf 'built %s\n' "${targets[@]##*#}"

[doc("Rebuild a pinned release from source, about 30 minutes and 9 GiB of RAM (default: the default release)")]
verify-source version="":
    #!/usr/bin/env bash
    set -euo pipefail
    system=$(nix config show system)
    blood="packages.$system.blood"
    if [ -n "$1" ]; then
      blood="legacyPackages.$system.bloodReleases.\"${1#v}\""
    fi
    report=$(nix build --no-link --print-out-paths --print-build-logs "{{ flake }}#$blood.tests.source")
    cat "$report/summary.md"

[doc("Report what a pinned release ships that an older one does not (default: the default release and the one pinned before it)")]
upstream-diff version="" previous="":
    #!/usr/bin/env bash
    set -euo pipefail
    tools=(nix shell --inputs-from '{{ flake }}' nixpkgs#gh nixpkgs#python3 --command)
    system=$(nix config show system)
    releases=$("${tools[@]}" python3 -I -B checks/upstream_diff.py plan --version "$1" --previous "$2")
    read -r previous version <<<"$releases"
    metadata=$(mktemp -d)
    trap 'rm -rf "$metadata"' EXIT
    inputs=()
    for release in "$previous" "$version"; do
      blood="{{ flake }}#legacyPackages.$system.bloodReleases.\"$release\""
      source=$(nix build --no-link --print-out-paths "$blood.source")
      archive=$(nix build --no-link --print-out-paths "$blood.linuxArchive")
      "${tools[@]}" gh api "repos/anomalyco/blood/releases/tags/v$release" >"$metadata/$release.json"
      inputs+=("$release" "$source" "$archive" "$metadata/$release.json")
    done
    "${tools[@]}" python3 -I -B checks/upstream_diff.py report --previous "${inputs[@]:0:4}" --current "${inputs[@]:4}"

[doc("Run everything CI runs on this system")]
ci: fmt-check lint no-comments test check
