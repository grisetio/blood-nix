{
  lib,
  callPackage,
  clang,
  git,
  mkShellNoCC,
  selectBlood,
  stdenvNoCC,
}: {
  src ? null,
  blood ? null,
  lockFile ? null,
  toolchain ? null,
  allowOldToolchain ? false,
  packages ? [],
  passthru ? {},
  ...
} @ args: let
  compiler = selectBlood {inherit allowOldToolchain blood lockFile src toolchain;};
in
  mkShellNoCC (
    {BLOOD_NIX_SKILL = compiler.skill;}
    // removeAttrs args ["allowOldToolchain" "blood" "lockFile" "src" "toolchain"]
    // {
      packages =
        [compiler git (callPackage ./lld.nix {})]
        ++ lib.optionals stdenvNoCC.hostPlatform.isLinux [clang]
        ++ packages;
      passthru = {blood = compiler;} // passthru;
    }
  )
