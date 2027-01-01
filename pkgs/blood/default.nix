{
  lib,
  apple-sdk,
  blood-skill,
  callPackage,
  clang,
  curl,
  git,
  gnutar,
  gzip,
  libarchive,
  lld,
  offlineDeps,
  release,
  runtimeShell,
  selectBlood,
  stdenvNoCC,
  allowSelfUpdate ? false,
  updateHint ? "update your blood-nix flake input",
}: let
  inherit (stdenvNoCC.hostPlatform) isDarwin isLinux;
  cc = callPackage ./cc.nix {inherit clang;};
  linker = callPackage ../lld.nix {inherit lld;};
  bsdtar = callPackage ../bsdtar.nix {};
  buildTools = [git linker] ++ lib.optionals isLinux [cc];
  archiveTools =
    [curl gzip]
    ++ (
      if isDarwin
      then [bsdtar]
      else [gnutar libarchive]
    );
  fallbackPath = lib.makeBinPath (buildTools ++ archiveTools);
  unwrapped = callPackage ./unwrapped.nix {
    inherit blood-skill release;
    fallbackPath = lib.makeBinPath buildTools;
  };
  defaultCC = "${cc}/bin/clang";
  defaultSDK = lib.optionalString isDarwin apple-sdk.sdkroot;
  wasmCC =
    if isLinux
    then defaultCC
    else "${clang.cc}/bin/clang";
  llvmVersion = lib.getVersion clang.cc;
  loadsInProcess = lib.versionAtLeast llvmVersion "18";
  miscompilesLoops = lib.versionAtLeast llvmVersion "23" && lib.versionOlder llvmVersion "23.1.7";
  libllvm =
    if (isLinux || isDarwin) && loadsInProcess && !miscompilesLoops
    then clang.cc.libllvm or null
    else null;
  defaultLibLLVM = lib.optionalString (libllvm != null) "${lib.getLib libllvm}/lib/libLLVM${stdenvNoCC.hostPlatform.extensions.sharedLibrary}";
  libllvmModes =
    if isLinux
    then "BLOOD_DEV_CC BLOOD_RELEASE_CC BLOOD_TEST_CC"
    else lib.optionalString isDarwin "BLOOD_RELEASE_CC";
  hostOS =
    if isLinux
    then "linux"
    else lib.optionalString isDarwin "darwin";
  selfUpdate =
    if allowSelfUpdate
    then "allowed"
    else "refused";
in
  stdenvNoCC.mkDerivation (finalAttrs: {
    pname = "blood";
    inherit (release) version;

    dontUnpack = true;
    dontBuild = true;
    dontFixup = true;

    installPhase = ''
      runHook preInstall
      ${lib.optionalString (defaultLibLLVM != "") "test -s '${defaultLibLLVM}'"}
      mkdir -p "$out/bin"
      ln -s ${unwrapped}/libexec "$out/libexec"
      for program in blood blood-dev; do
        substitute ${./wrapper.sh} "$out/bin/$program" \
          --replace-fail '#!/usr/bin/env bash' '#!${runtimeShell}' \
          --replace-fail '@program@' "$program" \
          --replace-fail '@selfUpdate@' '${selfUpdate}' \
          --replace-fail '@updateHint@' ${lib.escapeShellArg (lib.escapeShellArg updateHint)} \
          --replace-fail '@fallbackPath@' '${fallbackPath}' \
          --replace-fail '@git@' '${git}/bin/git' \
          --replace-fail '@defaultCC@' '${defaultCC}' \
          --replace-fail '@defaultSDK@' '${defaultSDK}' \
          --replace-fail '@wasmCC@' '${wasmCC}' \
          --replace-fail '@defaultLibLLVM@' '${defaultLibLLVM}' \
          --replace-fail '@libllvmModes@' '${libllvmModes}' \
          --replace-fail '@hostOS@' '${hostOS}' \
          --replace-fail '@libexec@' '${unwrapped}/libexec/blood'
        chmod 0555 "$out/bin/$program"
      done
      runHook postInstall
    '';

    passthru = {
      inherit cc libllvm unwrapped;
      lld = linker;
      stdStore = "${unwrapped}/libexec/blood/std-store";
      inherit (release) commit commitObject nativeArchives oldestPin seed source;
      linuxArchive = release.archive "x86_64-linux";
      rawSkill = blood-skill;
      skill = callPackage ../blood-skill/nix-managed.nix {
        inherit blood-skill;
        readme = ../../README.md;
      };
      buildBloodPackage = callPackage ../build-blood-package {
        inherit offlineDeps selectBlood;
        boundBlood = finalAttrs.finalPackage;
      };
      fetchBloodDeps = callPackage ../build-blood-package/fetch-deps.nix {
        inherit offlineDeps selectBlood;
        boundBlood = finalAttrs.finalPackage;
      };
    };

    meta = {
      description = "Compiler and tools for the Blood programming language";
      homepage = "https://github.com/anomalyco/blood";
      changelog = "https://github.com/anomalyco/blood/releases/tag/v${finalAttrs.version}";
      license = lib.licenses.mit;
      mainProgram = "blood";
      platforms = release.systems;
      sourceProvenance = [lib.sourceTypes.binaryNativeCode];
    };
  })
