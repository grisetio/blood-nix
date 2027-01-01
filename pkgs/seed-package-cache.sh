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

usable_native_dir() {
  case "$layout" in
    v1) usable_v1_dir "$1" ;;
    flat) [[ ! -L "$1" ]] && { [[ ! -e "$1" ]] || [[ -d "$1" && -w "$1" && -x "$1" ]]; } ;;
  esac
}

stages=()
remove_stages() {
  local stage
  for stage in "${stages[@]}"; do
    chmod -R u+w "$stage" && rm -rf "$stage"
  done
}
trap remove_stages EXIT

add_missing() {
  local destination="$1" entry missing=() name problem staged
  shift
  for entry in "$@"; do
    if [[ ! -e "$destination/${entry##*/}" && ! -L "$destination/${entry##*/}" ]]; then
      missing+=("$entry")
    fi
  done
  if ((${#missing[@]} == 0)); then
    return
  fi
  (umask 077 && mkdir -p "$destination")
  staged="$(mktemp -d "$destination/.seed.XXXXXX")"
  stages+=("$staged")
  cp -R "${missing[@]}" "$staged"
  find "$staged" -type d -exec chmod 0755 {} +
  for entry in "${missing[@]}"; do
    name="${entry##*/}"
    if ! problem="$(mv -T -n "$staged/$name" "$destination/$name" 2>&1)" && [[ ! -e "$destination/$name" && ! -L "$destination/$name" ]]; then
      echo "$problem" >&2
      exit 1
    fi
  done
}

if [[ -d "$seed/native" ]] && ! usable_native_dir "$cache/native"; then
  echo "mkDevShell: $cache/native is not a usable directory for native archives." >&2
  exit 1
fi

packages=()
for entry in "$seed"/[!.]* "$seed"/.[!.]*; do
  if [[ "${entry##*/}" != native ]]; then
    packages+=("$entry")
  fi
done
add_missing "$cache" "${packages[@]}"
add_missing "$cache/native" "$seed"/native/[!.]*

if [[ -s "$refusal" ]]; then
  {
    echo "mkDevShell: Blood could not get every package in package.lock offline:"
    sed 's/^/  /' "$refusal"
    echo "If you changed package.blood, run \`blood pkg lock\`. Otherwise, run \`blood pkg fetch\`. To turn this step off, pass \`seedDeps = false\` to mkDevShell."
  } >&2
fi
