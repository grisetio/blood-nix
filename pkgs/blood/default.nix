{
  lib,
  apple-sdk,
  blood-skill,
  callPackage,
  clang,
  git,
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
  fallbackPath = lib.makeBinPath ([git linker] ++ lib.optionals isLinux [cc]);
  unwrapped = callPackage ./unwrapped.nix {inherit blood-skill fallbackPath release;};
  defaultCC = "${cc}/bin/clang";
  defaultSDK = lib.optionalString isDarwin apple-sdk.sdkroot;
  wasmCC =
    if isLinux
    then defaultCC
    else "${clang.cc}/bin/clang";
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
          --replace-fail '@libexec@' '${unwrapped}/libexec/blood'
        chmod 0555 "$out/bin/$program"
      done
      runHook postInstall
    '';

    passthru = {
      inherit cc unwrapped;
      lld = linker;
      stdStore = "${unwrapped}/libexec/blood/std-store";
      inherit (release) commit commitObject oldestPin seed source;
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
