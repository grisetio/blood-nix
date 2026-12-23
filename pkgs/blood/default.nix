{
  lib,
  blood-skill,
  callPackage,
  clang,
  git,
  lld,
  release,
  runtimeShell,
  stdenvNoCC,
  allowSelfUpdate ? false,
  updateHint ? "update your blood-nix flake input",
}: let
  inherit (stdenvNoCC.hostPlatform) isLinux;
  fallbackPath = lib.makeBinPath ([git lld] ++ lib.optionals isLinux [clang]);
  unwrapped = callPackage ./unwrapped.nix {inherit blood-skill fallbackPath release;};
  defaultCC = lib.optionalString isLinux "clang";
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
          --replace-fail '@wasmCC@' '${wasmCC}' \
          --replace-fail '@libexec@' '${unwrapped}/libexec/blood'
        chmod 0555 "$out/bin/$program"
      done
      runHook postInstall
    '';

    passthru = {
      inherit unwrapped;
      inherit (release) source;
      rawSkill = blood-skill;
      skill = callPackage ../blood-skill/nix-managed.nix {
        inherit blood-skill;
        readme = ../../README.md;
      };
      buildBloodPackage = callPackage ../build-blood-package {blood = finalAttrs.finalPackage;};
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
