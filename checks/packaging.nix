{
  lib,
  apple-sdk,
  blood,
  clang,
  coreutils,
  lld,
  runCommand,
  stdenv,
  writeShellScript,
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
  modes = release:
    if isLinux
    then "dev=libllvm release=${release} test=libllvm"
    else "dev= release=${release} test=";
  inProcess = "libllvm=${llvmLibrary} ${modes "libllvm"}";
  outOfProcess = "libllvm= dev= release= test=";
  inProcessWhen = isHost:
    if isHost
    then inProcess
    else outOfProcess;
  defaultsToLibLLVM = version: (blood.override {clang = clang // {cc = clang.cc // {inherit version;};};}).libllvm != null;
  libllvm =
    assert lib.assertMsg (blood.libllvm != null) "blood has no libLLVM, so native builds run one clang per object";
    assert lib.assertMsg (lib.all defaultsToLibLLVM ["18.1.8" "22.1.0" "23.1.7"]) "blood refuses a libLLVM that it can use";
    assert lib.assertMsg (!lib.any defaultsToLibLLVM ["17.0.6" "23.1.0" "23.1.6"]) "blood defaults to a libLLVM that is too old or miscompiles loops"; blood.libllvm;
  llvmLibrary = "${lib.getLib libllvm}/lib/libLLVM${stdenv.hostPlatform.extensions.sharedLibrary}";
  probe = writeShellScript "blood-probe" ''
    if [ "$1" = nest ]; then
      shift 2
      exec ${coreutils}/bin/env "$@"
    fi
    echo "cc=''${BLOOD_CC-} sdk=''${SDKROOT-} hardening=''${NIX_HARDENING_ENABLE-default} libllvm=''${BLOOD_LIBLLVM-} dev=''${BLOOD_DEV_CC-} release=''${BLOOD_RELEASE_CC-} test=''${BLOOD_TEST_CC-}"
  '';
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
    ln -s ${probe} "$TMPDIR/probe/blood"
    substitute "$TMPDIR/probe/wrapper" "$TMPDIR/probe/wrapper-without-libllvm" --replace-fail ${llvmLibrary} ""
    chmod +x "$TMPDIR/probe/wrapper" "$TMPDIR/probe/wrapper-without-libllvm"
    toolchain() {
      expected="$1"
      shift
      capture env -i "$@"
      if [ "$(cat "$TMPDIR/log")" != "$expected" ]; then
        fail "expected '$expected': $*"
      fi
    }
    wrapper="$TMPDIR/probe/wrapper"
    host="cc=${cc}/bin/clang sdk=${nativeSDK} hardening=default"
    my_clang="cc=/my/clang sdk=${nativeSDK} hardening=default"
    wasm="cc=${wasmCC}/bin/clang sdk=${nativeSDK} hardening= ${outOfProcess}"
    app="cc= sdk= hardening=default ${outOfProcess}"
    library="libllvm=${llvmLibrary}"

    provides() {
      succeeds env -i "$wrapper" nest -- "$1" --version
      if ! grep -Fq "$2" "$TMPDIR/log"; then
        fail "expected the wrapper's fallback $1 to be $2"
      fi
    }
    provides curl "curl "
    provides gzip "gzip "
    provides tar "${
      if isDarwin
      then "bsdtar"
      else "GNU tar"
    }"
    ${lib.optionalString isLinux "provides bsdtar bsdtar"}

    toolchain "$host ${inProcess}" "$wrapper" build
    toolchain "$host ${outOfProcess}" "$TMPDIR/probe/wrapper-without-libllvm" build
    toolchain "cc=${cc}/bin/clang sdk=/my/sdk hardening=default ${inProcess}" SDKROOT=/my/sdk "$wrapper" build
    toolchain "cc=${cc}/bin/clang sdk= hardening=default ${inProcess}" DEVELOPER_DIR=/my/xcode "$wrapper" build

    toolchain "$my_clang $library dev= release= test=" BLOOD_CC=/my/clang "$wrapper" build
    toolchain "$my_clang $library dev= release=libllvm test=" BLOOD_CC=/my/clang BLOOD_RELEASE_CC=libllvm "$wrapper" build
    toolchain "$host $library ${modes "clang"}" BLOOD_RELEASE_CC=clang "$wrapper" build
    toolchain "$host libllvm=/my/libLLVM ${modes "libllvm"}" BLOOD_LIBLLVM=/my/libLLVM "$wrapper" build
    toolchain "$host libllvm= ${modes "libllvm"}" BLOOD_LLVM_DLL=/my/libLLVM.so "$wrapper" build

    for target in wasm32 wasm32-unknown-unknown wasi " wasm32 "; do
      toolchain "$wasm" "$wrapper" build --target "$target"
      toolchain "$wasm" BLOOD_NATIVE_TARGET="$target" "$wrapper" build
    done
    toolchain "cc=/my/clang sdk=${nativeSDK} hardening= ${outOfProcess}" BLOOD_CC=/my/clang "$wrapper" build --target=wasm32
    for target in android-arm64 aarch64-unknown-linux-android28 ios-arm64 maccatalyst-arm64 tvos-arm64 visionos-sim-arm64 arm64-apple-xros1.0 watchos-arm64; do
      toolchain "$app" "$wrapper" build --target "$target"
      toolchain "$app" "$wrapper" build --target="$target"
      toolchain "$app" BLOOD_NATIVE_TARGET="$target" "$wrapper" build
    done
    for target in linux-x64 linux-arm64 x86_64-linux aarch64-linux-gnu x86_64-unknown-linux-musl x86_64-helios-linux-gnu; do
      toolchain "$host ${inProcessWhen isLinux}" "$wrapper" build --target "$target"
      toolchain "$host ${inProcessWhen isLinux}" BLOOD_NATIVE_TARGET="$target" "$wrapper" build
    done
    for target in macos-arm64 arm64-darwin aarch64-apple-darwin arm64-apple-darwin24.0.0 arm64-apple-macosx15.0 aarch64-unknown-macos; do
      toolchain "$host ${inProcessWhen isDarwin}" "$wrapper" build --target "$target"
      toolchain "$host ${inProcessWhen isDarwin}" BLOOD_NATIVE_TARGET="$target" "$wrapper" build
    done
    for target in macos-x64 x86_64-apple-darwin windows-x64 aarch64-pc-windows-msvc unknown; do
      toolchain "$host ${outOfProcess}" "$wrapper" build --target "$target"
    done
    toolchain "$host ${inProcess}" BLOOD_NATIVE_TARGET=" " "$wrapper" build
    toolchain "$wasm" BLOOD_NATIVE_TARGET=android-arm64 "$wrapper" build --target=wasm32
    toolchain "$app" BLOOD_NATIVE_TARGET=wasm32 "$wrapper" build --target android-arm64

    for script in foo.blood ./foo.🩸; do
      toolchain "$host ${inProcess}" "$wrapper" "$script" --target=android-arm64
      toolchain "$wasm" BLOOD_NATIVE_TARGET=wasm32 "$wrapper" "$script" --target=android-arm64
      toolchain "$host ${inProcess}" "$wrapper" run "$script" -- --target=android-arm64
      toolchain "$app" "$wrapper" run "$script" --target=android-arm64
    done

    nested() {
      expected="$1"
      shift
      toolchain "$expected" "$wrapper" nest -- "$@"
    }
    nested "$host ${inProcess}" "$wrapper" build
    nested "$host ${inProcess}" "$wrapper" nest -- "$wrapper" build
    nested "$my_clang $library dev= release= test=" BLOOD_CC=/my/clang "$wrapper" build
    nested "$my_clang $library dev= release=libllvm test=" BLOOD_CC=/my/clang "$wrapper" nest -- BLOOD_RELEASE_CC=libllvm "$wrapper" build
    nested "$host $library ${modes "clang"}" BLOOD_RELEASE_CC=clang "$wrapper" build
    nested "$host libllvm= ${modes "libllvm"}" BLOOD_LLVM_DLL=/my/libLLVM "$wrapper" build
    nested "cc=${cc}/bin/clang sdk= hardening=default ${inProcess}" DEVELOPER_DIR=/my/xcode "$wrapper" build
    nested "$app" "$wrapper" build --target=android-arm64
    nested "$app" "$wrapper" build --target=ios-arm64
    nested "$wasm" "$wrapper" build --target=wasm32
    toolchain "$my_clang $library dev= release= test=" BLOOD_CC=/my/clang "$wrapper" nest -- "$wrapper" build
    toolchain "$host ${inProcess}" "$wrapper" nest --target=android-arm64 "$wrapper" build

    outer=(BLOOD_LIBLLVM=/outer/libLLVM BLOOD_DEV_CC=libllvm BLOOD_RELEASE_CC=libllvm BLOOD_TEST_CC=libllvm BLOOD_CC=/outer/clang SDKROOT=/outer/sdk)
    toolchain "$host ${inProcess}" "''${outer[@]}" BLOOD_NIX_DEFAULTS="''${outer[*]}" "$wrapper" build
    toolchain "$app" "''${outer[@]}" BLOOD_NIX_DEFAULTS="''${outer[*]}" "$wrapper" build --target=android-arm64
    toolchain "$my_clang $library dev= release= test=" "''${outer[@]}" BLOOD_NIX_DEFAULTS="''${outer[*]}" BLOOD_CC=/my/clang "$wrapper" build
    toolchain "cc=/outer/clang sdk=/outer/sdk hardening=default libllvm=/outer/libLLVM dev=libllvm release=libllvm test=libllvm" "''${outer[@]}" "$wrapper" build
    toolchain "$host ${inProcess}" BLOOD_NIX_DEFAULTS='= a[0]=x BLOOD_CC' "$wrapper" build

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
    in_process() {
      uncached BLOOD_LIBLLVM_TRACE=1 "$@"
      if ! grep -Fq "libllvm trace:" "$TMPDIR/log"; then
        fail "expected libLLVM to compile in process: $*"
      fi
    }
    out_of_process() {
      uncached BLOOD_LIBLLVM_TRACE=1 "$@"
      if grep -Fq "libllvm trace:" "$TMPDIR/log"; then
        fail "expected clang to compile: $*"
      fi
    }
    quiet() {
      "$@" -o "$TMPDIR/uncached-bin"
      test "$("$TMPDIR/uncached-bin")" = "hello from hello"
      if grep -Eq 'nix-wrapped compiler|overriding' "$TMPDIR/log"; then
        fail "expected the default compiler to accept Blood's target quietly: $*"
      fi
    }
    quiet in_process blood build
    quiet out_of_process BLOOD_RELEASE_CC=clang blood build
    quiet ${
      if isLinux
      then "in_process"
      else "out_of_process"
    } blood build --dev
    quiet out_of_process BLOOD_DEV_CC=clang blood build --dev
    ${lib.optionalString isLinux "in_process blood test"}
    out_of_process BLOOD_TEST_CC=clang blood test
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
