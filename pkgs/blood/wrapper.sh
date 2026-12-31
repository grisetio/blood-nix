#!/usr/bin/env bash
set -euo pipefail

program="@program@"
self_update="@selfUpdate@"
update_hint=@updateHint@
fallback_path="@fallbackPath@"
default_git="@git@"
default_cc="@defaultCC@"
default_sdk="@defaultSDK@"
wasm_cc="@wasmCC@"
default_libllvm="@defaultLibLLVM@"
libllvm_modes="@libllvmModes@"
host_os="@hostOS@"

drop_outer_defaults() {
  local outer_defaults entry name
  IFS=' ' read -ra outer_defaults <<<"${BLOOD_NIX_DEFAULTS:-}"
  unset BLOOD_NIX_DEFAULTS
  for entry in "${outer_defaults[@]}"; do
    name="${entry%%=*}"
    if [[ "$name" =~ ^[A-Z_]+$ && "$name=${!name-}" == "$entry" ]]; then
      unset "$name"
    fi
  done
}

set_default() {
  if [[ -z "${!1:-}" ]]; then
    export "$1=$2"
    export BLOOD_NIX_DEFAULTS="${BLOOD_NIX_DEFAULTS:+$BLOOD_NIX_DEFAULTS }$1=$2"
  fi
}

args=("$@")
position=0

seek_word() {
  while ((position < ${#args[@]})); do
    case "${args[position]}" in
      --db | --store-branch | --color | --format | --self-profile-trace)
        position=$((position + 2))
        ;;
      --db=* | --store-branch=* | --color=* | --format=* | --self-profile-trace=* | --json | --no-color | --frozen | --self-profile | --self-profile-json | --all-errors)
        position=$((position + 1))
        ;;
      *)
        return
        ;;
    esac
  done
}

refuse() {
  printf '%s %s is disabled in Nix-managed installs; %s.\n' "$program" "$1" "$update_hint" >&2
  exit 2
}

refuse_self_update() {
  seek_word
  case "${args[position]:-}" in
    update)
      refuse update
      ;;
    toolchain)
      position=$((position + 1))
      seek_word
      if [[ "${args[position]:-}" == -- ]]; then
        position=$((position + 1))
      fi
      case "${args[position]:-}" in
        install | default)
          refuse "toolchain ${args[position]}"
          ;;
      esac
      ;;
  esac
}

targets=()
add_target() {
  local target="${1#"${1%%[![:space:]]*}"}"
  targets+=("${target%"${target##*[![:space:]]}"}")
}

collect_targets() {
  local arg expect_target=0
  case "${1:-}" in
    -*) ;;
    *.blood | *.🩸)
      return
      ;;
  esac
  for arg in "$@"; do
    if ((expect_target)); then
      add_target "$arg"
      expect_target=0
      continue
    fi
    case "$arg" in
      --)
        return
        ;;
      --target)
        expect_target=1
        ;;
      --target=*)
        add_target "${arg#--target=}"
        ;;
    esac
  done
}

drop_outer_defaults
if [[ "$self_update" != allowed ]]; then
  refuse_self_update
fi

collect_targets "$@"
if ((${#targets[@]} == 0)) && [[ "${BLOOD_NATIVE_TARGET:-}" == *[![:space:]]* ]]; then
  add_target "$BLOOD_NATIVE_TARGET"
fi

cc="$default_cc"
use_libllvm=1
for target in "${targets[@]}"; do
  case "$target" in
    *android*)
      cc=
      use_libllvm=0
      ;;
    linux-* | *-linux | *-linux-*)
      if [[ "$host_os" != linux ]]; then
        use_libllvm=0
      fi
      ;;
    wasm* | wasi*)
      cc="$wasm_cc"
      use_libllvm=0
      export NIX_HARDENING_ENABLE=
      ;;
    *ios* | *maccatalyst* | *tvos* | *visionos* | *xros* | *watchos*)
      cc=
      use_libllvm=0
      ;;
    macos-arm64 | arm64-*darwin* | aarch64-*darwin* | arm64-*macos* | aarch64-*macos*)
      if [[ "$host_os" != darwin ]]; then
        use_libllvm=0
      fi
      ;;
    *)
      use_libllvm=0
      ;;
  esac
done

if ((use_libllvm)) && [[ -n "$default_libllvm" ]]; then
  if [[ -z "${BLOOD_LIBLLVM:-}${BLOOD_LLVM_DLL:-}" ]]; then
    set_default BLOOD_LIBLLVM "$default_libllvm"
  fi
  if [[ -z "${BLOOD_CC:-}" ]]; then
    IFS=' ' read -ra modes <<<"$libllvm_modes"
    for mode in "${modes[@]}"; do
      set_default "$mode" libllvm
    done
  fi
fi
if [[ -n "$cc" ]]; then
  set_default BLOOD_CC "$cc"
  if [[ -n "$default_sdk" && -z "${SDKROOT:-}${DEVELOPER_DIR:-}" ]]; then
    set_default SDKROOT "$default_sdk"
  fi
fi
export PATH="${PATH:+$PATH:}$fallback_path"
set_default BLOOD_GIT "$default_git"
set_default BLOOD_TOOLCHAIN local
exec "@libexec@/$program" "$@"
