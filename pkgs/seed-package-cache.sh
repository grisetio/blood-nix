#!/usr/bin/env bash
set -euo pipefail
shopt -s nullglob

seed="$1"
refusal="$2"
layout="$3"

trim_slashes() {
  local path="$1"
  while [[ "$path" != "/" && "$path" == */ ]]; do
    path="${path%/}"
  done
  printf '%s' "$path"
}

valid_v1_path() {
  local LC_ALL=C path="$1" trimmed
  [[ -n "$path" && "$path" == /* && "$path" != //* ]] || return 1
  [[ "$path" != *[[:cntrl:]]* ]] || return 1
  [[ "$path" != [[:space:]]* && "$path" != *[[:space:]] ]] || return 1
  trimmed="$(trim_slashes "$path")"
  [[ "$trimmed" != *[[:space:]] ]] || return 1
  [[ "/$trimmed/" != */./* && "/$trimmed/" != */../* ]] || return 1
}

usable_v1_dir() {
  local dir parent
  dir="$(trim_slashes "$1")"
  if [[ ! -e "$dir" && ! -L "$dir" ]]; then
    parent="$dir"
    while [[ ! -e "$parent" && ! -L "$parent" && "$parent" != "/" ]]; do
      parent="${parent%/*}"
      parent="${parent:-/}"
    done
    [[ -d "$parent" && -w "$parent" && -x "$parent" ]]
    return
  fi
  [[ ! -L "$dir" && -d "$dir" && -O "$dir" && -w "$dir" ]] || return 1
  [[ "$(ls -ld -- "$dir")" == d????-??-* ]]
}

usable_v1_tree() {
  local root
  root="$(trim_slashes "$1")"
  usable_v1_dir "$root" && usable_v1_dir "$root/v1" && usable_v1_dir "$root/v1/pkgs"
}

case "$layout" in
  flat)
    if [[ "${XDG_CACHE_HOME:-}" == /* ]]; then
      user_cache="$XDG_CACHE_HOME/blood"
    else
      user_cache="${HOME:-.}/.cache/blood"
    fi
    cache="${BLOOD_PKG_CACHE:-$user_cache/pkgs}"
    ;;
  v1)
    if [[ -n "${BLOOD_PKG_CACHE:-}" ]]; then
      if ! valid_v1_path "$BLOOD_PKG_CACHE" || ! usable_v1_dir "$BLOOD_PKG_CACHE"; then
        echo "mkDevShell: BLOOD_PKG_CACHE is not a usable absolute cache path." >&2
        exit 1
      fi
      cache="$(trim_slashes "$BLOOD_PKG_CACHE")"
    elif [[ -n "${BLOOD_CACHE_DIR:-}" ]]; then
      if ! valid_v1_path "$BLOOD_CACHE_DIR" || ! usable_v1_tree "$BLOOD_CACHE_DIR"; then
        echo "mkDevShell: BLOOD_CACHE_DIR is not a usable absolute cache path." >&2
        exit 1
      fi
      cache="$(trim_slashes "$BLOOD_CACHE_DIR")/v1/pkgs"
    else
      root=""
      if [[ "${XDG_CACHE_HOME:-}" == /* ]]; then
        if valid_v1_path "$XDG_CACHE_HOME"; then
          root="$(trim_slashes "$XDG_CACHE_HOME")/blood"
        fi
      elif [[ -n "${HOME:-}" ]]; then
        if valid_v1_path "$HOME"; then
          root="$(trim_slashes "$HOME")/.cache/blood"
        fi
      fi
      if [[ -z "$root" ]] || ! usable_v1_dir "$root"; then
        root="/tmp/blood-cache-$(id -u)"
      fi
      if ! usable_v1_tree "$root"; then
        echo "mkDevShell: $root/v1/pkgs is not a usable cache path." >&2
        exit 1
      fi
      cache="$root/v1/pkgs"
    fi
    ;;
  *)
    echo "mkDevShell: unknown cache layout $layout." >&2
    exit 1
    ;;
esac

package_trees=("$seed"/[!.]*)
receipts=("$seed"/.[!.]*)
missing=()
for entry in "${package_trees[@]}" "${receipts[@]}"; do
  if [[ ! -e "$cache/${entry##*/}" && ! -L "$cache/${entry##*/}" ]]; then
    missing+=("$entry")
  fi
done

if ((${#missing[@]})); then
  (umask 077 && mkdir -p "$cache")
  staged="$(mktemp -d "$cache/.seed.XXXXXX")"
  trap 'chmod -R u+w "$staged" && rm -rf "$staged"' EXIT
  cp -R "${missing[@]}" "$staged"
  find "$staged" -type d -exec chmod 0755 {} +
  for entry in "${missing[@]}"; do
    name="${entry##*/}"
    if ! problem="$(mv -T -n "$staged/$name" "$cache/$name" 2>&1)" && [[ ! -e "$cache/$name" && ! -L "$cache/$name" ]]; then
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
