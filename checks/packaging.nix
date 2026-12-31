{
  lib,
  apple-sdk,
  blood,
  clang,
  lld,
  runCommand,
  runtimeShell,
  stdenv,
}: let
  inherit (stdenv.hostPlatform) isDarwin isLinux;
  inherit (blood) cc version;
  selfUpdating = blood.override {allowSelfUpdate = true;};
  customHint = blood.override {updateHint = "run it's-custom \"now\" & here";};
  nativeSDK = lib.optionalString isDarwin apple-sdk.sdkroot;
  wasmCC =
    if isDarwin
    then clang.cc
    else cc;
in
  runCommand "blood-packaging-check" {} ''
    export HOME="$TMPDIR/home" BLOOD_OFFLINE=1
    mkdir -p "$HOME"
    cd "$TMPDIR"
    PATH="${blood}/bin:$PATH"

    fail() {
      printf '%s: status %s\n' "$1" "$status" >&2
      cat "$TMPDIR/log" >&2
      exit 1
    }
    capture() {
      status=0
      "$@" >"$TMPDIR/log" 2>&1 || status=$?
    }
    refuses() {
      capture "$@"
      if [ "$status" -ne 2 ] || ! grep -Fq "is disabled in Nix-managed installs; $hint." "$TMPDIR/log"; then
        fail "expected the wrapper to refuse: $*"
      fi
    }
    expect_fail() {
      expected_status="$1"
      expected_text="$2"
      shift 2
      capture "$@"
      if [ "$status" -ne "$expected_status" ] || ! grep -Fq -- "$expected_text" "$TMPDIR/log" || grep -Fq Nix-managed "$TMPDIR/log"; then
        fail "expected status $expected_status with '$expected_text': $*"
      fi
    }
    succeeds() {
      capture "$@"
      if [ "$status" -ne 0 ] || grep -Fq Nix-managed "$TMPDIR/log"; then
        fail "expected success: $*"
      fi
    }

    succeeds blood --version
    grep -Fq "blood ${version} " "$TMPDIR/log"
    succeeds blood-dev --version
    test -s ${blood.stdStore}/sysroot.k2
    succeeds blood guide

    hint="update your blood-nix flake input"
    for program in blood blood-dev; do
      refuses "$program" update
      refuses "$program" toolchain install ${version}
      refuses "$program" toolchain default ${version}
    done
    refuses blood update --help
    refuses blood --json update
    refuses blood --db "$TMPDIR/x" update
    refuses blood --db="$TMPDIR/x" --color never update --check
    refuses blood toolchain --json install ${version}
    refuses blood toolchain --color never install ${version}
    refuses blood --json toolchain --format=json install ${version}
    refuses blood toolchain -- default ${version}
    succeeds blood check --help
    sed -n 's/^global: //p' "$TMPDIR/log" | sed 's/, /\n/g' >"$TMPDIR/global-flags"
    grep -Fxq -- '--db DIR' "$TMPDIR/global-flags"
    while read -r flag value; do
      capture blood "$flag" $value update
      if [ "$status" -ne 2 ] || ! grep -Eq 'is disabled in Nix-managed installs|cannot be used with `update`' "$TMPDIR/log"; then
        fail "expected no global flag to reach the updater: $flag"
      fi
    done <"$TMPDIR/global-flags"
    hint="run it's-custom \"now\" & here"
    refuses ${customHint}/bin/blood update
    refuses ${customHint}/bin/blood-dev update

    succeeds blood --db update --version
    succeeds blood toolchain list
    succeeds blood toolchain --help
    succeeds blood help update
    expect_fail 2 "usage: blood toolchain" blood toolchain
    expect_fail 2 "unknown toolchain subcommand '--'" blood toolchain -- -- install ${version}
    expect_fail 2 "unrecognized subcommand 'pkg'" blood-dev pkg update
    succeeds ${selfUpdating}/bin/blood update --help
    expect_fail 2 "toolchain 99.0.0 is not installed" ${selfUpdating}/bin/blood toolchain default 99.0.0
    expect_fail 2 "unrecognized subcommand 'update'" ${selfUpdating}/bin/blood-dev update

    mkdir "$TMPDIR/probe"
    substitute ${blood}/bin/blood "$TMPDIR/probe/wrapper" --replace-fail ${blood.unwrapped}/libexec/blood "$TMPDIR/probe"
    printf '#!%s\necho "cc=''${BLOOD_CC-} sdk=''${SDKROOT-} hardening=''${NIX_HARDENING_ENABLE-default}"\n' ${runtimeShell} >"$TMPDIR/probe/blood"
    chmod +x "$TMPDIR/probe/wrapper" "$TMPDIR/probe/blood"
    toolchain() {
      expected="$1"
      shift
      capture env -i "$@"
      if [ "$(cat "$TMPDIR/log")" != "$expected" ]; then
        fail "expected '$expected': $*"
      fi
    }
    wrapper="$TMPDIR/probe/wrapper"
    toolchain "cc=${cc}/bin/clang sdk=${nativeSDK} hardening=default" "$wrapper" build
    toolchain "cc=/my/clang sdk=${nativeSDK} hardening=default" BLOOD_CC=/my/clang "$wrapper" build
    toolchain "cc=${cc}/bin/clang sdk=/my/sdk hardening=default" SDKROOT=/my/sdk "$wrapper" build
    toolchain "cc=${cc}/bin/clang sdk= hardening=default" DEVELOPER_DIR=/my/xcode "$wrapper" build
    for target in wasm32 wasm32-unknown-unknown wasi; do
      toolchain "cc=${wasmCC}/bin/clang sdk=${nativeSDK} hardening=" "$wrapper" build --target "$target"
    done
    toolchain "cc=/my/clang sdk=${nativeSDK} hardening=" BLOOD_CC=/my/clang "$wrapper" build --target=wasm32
    for target in android-arm64 ios-arm64 maccatalyst-arm64 tvos-arm64 visionos-sim-arm64 arm64-apple-xros1.0 watchos-arm64; do
      toolchain "cc= sdk= hardening=default" "$wrapper" build --target "$target"
      toolchain "cc= sdk= hardening=default" "$wrapper" build --target="$target"
    done

    succeeds blood new hello
    cd hello
    succeeds blood check
    succeeds blood --db update check
    succeeds blood lint
    succeeds blood test
    succeeds blood build -o "$TMPDIR/hello-bin"
    test "$("$TMPDIR/hello-bin")" = "hello from hello"
    succeeds blood build --target wasm32 -o "$TMPDIR/hello.wasm"
    test "$(head -c 4 "$TMPDIR/hello.wasm" | od -An -tx1 | tr -d ' ')" = 0061736d
    uncached() {
      rm -rf .blood "$TMPDIR/uncached"
      mkdir "$TMPDIR/uncached"
      succeeds env -i HOME="$TMPDIR/uncached" TMPDIR="$TMPDIR" PATH="${blood}/bin" "$@"
    }
    uncached blood build -o "$TMPDIR/uncached-bin"
    test "$("$TMPDIR/uncached-bin")" = "hello from hello"
    if grep -Eq 'nix-wrapped compiler|overriding' "$TMPDIR/log"; then
      fail "expected the default compiler to accept Blood's target quietly"
    fi
    uncached_wasm() {
      uncached "$@" -o "$TMPDIR/uncached.wasm"
      cmp "$TMPDIR/hello.wasm" "$TMPDIR/uncached.wasm"
    }
    uncached_wasm blood build --target=wasm32
    uncached_wasm NIX_CC_WRAPPER_TARGET_HOST_${clang.suffixSalt}=1 NIX_HARDENING_ENABLE=zerocallusedregs blood build --target wasm32
    succeeds blood test --update
    succeeds blood pkg update
    succeeds blood toolchain use 99.0.0
    succeeds blood check
    expect_fail 2 "toolchain 99.0.0 is not installed" env BLOOD_TOOLCHAIN=99.0.0 blood check
    ${lib.optionalString isLinux ''
      succeeds env PATH="${blood}/bin:${lib.makeBinPath [clang clang.cc lld]}" blood build -o "$TMPDIR/hello-hook-bin"
      test "$("$TMPDIR/hello-hook-bin")" = "hello from hello"
      expect_fail 1 "no complete Android NDK found" env ANDROID_HOME="$TMPDIR/no-sdk" blood build --target android-arm64 -o "$TMPDIR/android-out"
      expect_fail 1 "no complete Android NDK found" env ANDROID_HOME="$TMPDIR/no-sdk" blood build --target=android-arm64 -o "$TMPDIR/android-out"
    ''}
    touch "$out"
  ''
