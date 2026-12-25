#!/usr/bin/env bash
addToBloodObjectCacheKey() {
  export INCLUDE="$1${INCLUDE:+;$INCLUDE}"
}

if ((${hostOffset:-0} != 0)); then
  echo "blood-ui: put blood-ui in buildInputs, not in nativeBuildInputs or a dev shell's packages" >&2
  exit 1
fi

export NIX_CFLAGS_COMPILE+=" -isystem @harfbuzz@/include/harfbuzz -isystem @freetype@/include/freetype2"
export NIX_CFLAGS_COMPILE+=" -DUI_LINUX_HAS_SHELL=1 -DUI_LINUX_HAS_TEXT=1 -DUI_LINUX_HAS_WGPU=1"
addToBloodObjectCacheKey "@dev@/include"
unset -f addToBloodObjectCacheKey
