#!/usr/bin/env bash
set -euo pipefail
shopt -s nullglob

seed="$1"
refusal="$2"

user_cache="${XDG_CACHE_HOME:-}"
if [[ "$user_cache" != /* ]]; then
  user_cache="${HOME:-.}/.cache"
fi
cache="${BLOOD_PKG_CACHE:-$user_cache/blood/pkgs}"

package_trees=("$seed"/[!.]*)
receipts=("$seed"/.[!.]*)
missing=()
for entry in "${package_trees[@]}" "${receipts[@]}"; do
  if [[ ! -e "$cache/${entry##*/}" ]]; then
    missing+=("$entry")
  fi
done

if ((${#missing[@]})); then
  mkdir -p "$cache"
  staged="$(mktemp -d "$cache/.seed.XXXXXX")"
  trap 'chmod -R u+w "$staged" && rm -rf "$staged"' EXIT
  cp -R "${missing[@]}" "$staged"
  find "$staged" -type d -exec chmod 0755 {} +
  for entry in "${missing[@]}"; do
    name="${entry##*/}"
    if ! problem="$(mv -T "$staged/$name" "$cache/$name" 2>&1)" && [[ ! -e "$cache/$name" ]]; then
      echo "$problem" >&2
      exit 1
    fi
  done
fi

if [[ -s "$refusal" ]]; then
  {
    echo "mkDevShell: Blood could not get every package in package.lock offline:"
    sed 's/^/  /' "$refusal"
    echo "If you changed package.blood, run \`blood pkg lock\`. Otherwise, run \`blood pkg fetch\`. To turn this step off, pass \`seedDeps = false\` to mkDevShell."
  } >&2
fi
