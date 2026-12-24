{
  lib,
  boundBlood ? null,
  cacert,
  callPackage,
  clangStdenv,
  selectBlood,
  stdenvNoCC,
  writeText,
  offlineDeps ? callPackage ./offline-deps.nix {},
}: {
  pname,
  version,
  src,
  blood ? boundBlood,
  lockFile ? null,
  toolchain ? null,
  allowOldToolchain ? false,
  entry ? null,
  binName ? pname,
  target ? null,
  emit ? "exe",
  release ? true,
  doCheck ? true,
  doLint ? false,
  extraBuildFlags ? [],
  extraTestFlags ? [],
  depsHash ? null,
  nativeBuildInputs ? [],
  buildInputs ? [],
  env ? {},
  passthru ? {},
  meta ? {},
  ...
} @ args: let
  inherit (import ../lock.nix {inherit lib;}) projectManifests readLock;

  compiler = selectBlood {inherit allowOldToolchain blood lockFile src toolchain;};
  lld = callPackage ../lld.nix {};

  targetStartsWith = lib.any (prefix: target != null && lib.hasPrefix prefix target);
  targetContains = text: target != null && lib.hasInfix text target;
  isWasm = targetStartsWith ["wasm" "wasi"];
  isWindows = targetContains "windows";
  isApple =
    if target == null
    then clangStdenv.hostPlatform.isDarwin
    else targetContains "apple" || targetStartsWith ["macos" "ios" "maccatalyst" "tvos" "visionos" "watchos"];

  sharedLibrary =
    if isWasm
    then "lib/${binName}.wasm"
    else if isWindows
    then "lib/${binName}.dll"
    else if isApple
    then "lib/lib${binName}.dylib"
    else "lib/lib${binName}.so";

  artifacts = {
    exe =
      if isWasm
      then "lib/${binName}.wasm"
      else if isWindows
      then "bin/${binName}.exe"
      else "bin/${binName}";
    cdylib = sharedLibrary;
    dylib = sharedLibrary;
    staticlib =
      if isWindows
      then "lib/${binName}.lib"
      else "lib/lib${binName}.a";
    source = "share/blood/${pname}";
  };
  artifact =
    artifacts.${emit}
    or (throw "buildBloodPackage: ${pname} sets emit = \"${emit}\"; use one of ${lib.concatStringsSep ", " (builtins.attrNames artifacts)}");
  isProgram = emit == "exe" && !isWasm;

  buildFlags =
    lib.optional (entry != null) entry
    ++ [
      (
        if release
        then "--release"
        else "--dev"
      )
      "--emit"
      emit
    ]
    ++ lib.optionals (target != null) ["--target" target]
    ++ extraBuildFlags;

  lock =
    if depsHash == null
    then readLock {inherit lockFile src;}
    else null;
  installLock = lib.optionalString (lock != null && lockFile != null) ''
    install -m644 ${writeText "package.lock" (builtins.readFile lock.file)} package.lock
  '';

  sourceAttrs =
    builtins.intersectAttrs {
      patches = null;
      postPatch = null;
      postUnpack = null;
      prePatch = null;
      sourceRoot = null;
    }
    args;
  depsAttrs =
    {
      name = "${pname}-${version}-blood-deps";
      dontConfigure = true;
      dontBuild = true;
      dontFixup = true;
      env =
        builtins.intersectAttrs {
          BLOOD_PKG_ALLOW_LOCAL = null;
          BLOOD_PKG_OFFICIAL_REPO = null;
          BLOOD_RELEASE_REPO = null;
          BLOOD_TOOLCHAIN_REPO = null;
        }
        env
        // {BLOOD_TOOLCHAIN = "local";};
    }
    // sourceAttrs;

  fetchedDeps = stdenvNoCC.mkDerivation (depsAttrs
    // {
      inherit src;
      nativeBuildInputs = [compiler];
      installPhase = ''
        runHook preInstall
        export HOME="$TMPDIR/blood-home"
        mkdir -p "$HOME"
        rm -rf .blood
        BLOOD_PKG_CACHE="$out" blood pkg fetch
        rm -rf "$out/git"
        runHook postInstall
      '';
      env = depsAttrs.env // {GIT_SSL_CAINFO = "${cacert}/etc/ssl/certs/ca-bundle.crt";};
      impureEnvVars = lib.fetchers.proxyImpureEnvVars;
      outputHashMode = "recursive";
      outputHashAlgo =
        if depsHash == ""
        then "sha256"
        else null;
      outputHash = depsHash;
    });

  bloodDeps =
    if depsHash != null
    then fetchedDeps
    else if lock == null || lock.deps == []
    then null
    else
      offlineDeps (depsAttrs
        // {
          inherit compiler lock installLock;
          src =
            if sourceAttrs == {}
            then projectManifests src
            else src;
        });
in
  clangStdenv.mkDerivation (
    {
      strictDeps = true;
      dontStrip = target != null;
    }
    // removeAttrs args [
      "allowOldToolchain"
      "binName"
      "blood"
      "depsHash"
      "doLint"
      "emit"
      "entry"
      "extraBuildFlags"
      "extraTestFlags"
      "lockFile"
      "release"
      "target"
      "toolchain"
    ]
    // {
      inherit bloodDeps buildInputs;
      nativeBuildInputs = [compiler lld] ++ nativeBuildInputs;
      doCheck = doCheck || doLint;

      env =
        {
          BLOOD_OFFLINE = "1";
          BLOOD_TOOLCHAIN = "local";
        }
        // env;

      configurePhase = ''
        runHook preConfigure
        export HOME="$TMPDIR/blood-home" BLOOD_JOBS="''${BLOOD_JOBS:-$NIX_BUILD_CORES}"
        mkdir -p "$HOME"
        rm -rf .blood
        ${installLock}
        if [ -n "''${bloodDeps:-}" ]; then
          export BLOOD_PKG_CACHE="$TMPDIR/blood-deps"
          cp -r "$bloodDeps" "$BLOOD_PKG_CACHE"
          chmod -R u+w "$BLOOD_PKG_CACHE"
        elif [ -e package.lock ] && grep -Fq LockedDep package.lock; then
          echo "buildBloodPackage: package.lock pins external packages, but Nix could not read it before the build." >&2
          echo "Set lockFile = ./package.lock to use a copy in your repository. Or set depsHash = lib.fakeHash, build again, and replace it with the hash Nix reports." >&2
          exit 1
        fi
        runHook postConfigure
      '';

      buildPhase = ''
        runHook preBuild
        ${lib.optionalString (emit != "source") ''
          mkdir -p "$TMPDIR/blood-out/${builtins.dirOf artifact}"
          blood build ${lib.escapeShellArgs buildFlags} -o "$TMPDIR/blood-out/"${lib.escapeShellArg artifact}
        ''}
        runHook postBuild
      '';

      checkPhase = ''
        runHook preCheck
        ${lib.optionalString doCheck ''
          blood check
          blood test ${lib.escapeShellArgs extraTestFlags}
        ''}
        ${lib.optionalString doLint "blood lint"}
        runHook postCheck
      '';

      installPhase = ''
        runHook preInstall
        ${
          if emit == "source"
          then ''
            rm -rf .blood
            mkdir -p "$out/${artifact}"
            cp -r . "$out/${artifact}"
          ''
          else ''
            install -Dm${
              if isWasm || emit == "staticlib"
              then "0644"
              else "0755"
            } "$TMPDIR/blood-out/"${lib.escapeShellArg artifact} "$out/"${lib.escapeShellArg artifact}
          ''
        }
        runHook postInstall
      '';

      passthru = {blood = compiler;} // passthru;

      meta =
        {inherit (compiler.meta) platforms;}
        // lib.optionalAttrs isProgram {mainProgram = binName;}
        // meta;
    }
  )
