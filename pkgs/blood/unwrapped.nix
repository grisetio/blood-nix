{
  lib,
  autoPatchelfHook,
  blood-skill,
  fallbackPath,
  release,
  stdenvNoCC,
}: let
  inherit (stdenvNoCC.hostPlatform) isDarwin isLinux system;
  extractSigned = ''
    tar -xzf "$src" -C "$libexec" --no-same-owner
    chmod 0555 "$libexec/blood" "$libexec/blood-dev"
  '';
  extractPatchedAndReseal = ''
    tar -xzf "$src" -C "$libexec" --no-same-owner --exclude=./std-store --exclude=std-store
    chmod 0755 "$libexec/blood" "$libexec/blood-dev"
    autoPatchelf "$libexec/blood" "$libexec/blood-dev"
    chmod 0555 "$libexec/blood" "$libexec/blood-dev"

    seal="$TMPDIR/seal"
    mkdir -p "$seal/home" "$seal/tmp"
    cp -R --no-preserve=mode ${release.source} "$seal/source"
    (
      cd "$seal/source"
      PATH="$PATH:${fallbackPath}" HOME="$seal/home" TMPDIR="$seal/tmp" \
        BLOOD_TOOLCHAIN=local BLOOD_STD_STORE=0 BLOOD_OBJ_CACHE=0 \
        "$libexec/blood" build --std-store "$libexec/std-store"
    )
  '';
in
  stdenvNoCC.mkDerivation {
    pname = "blood-unwrapped";
    inherit (release) version;
    src = release.archive system;

    dontUnpack = true;
    dontBuild = true;
    dontStrip = true;
    dontFixup = true;
    dontPatchELF = true;
    dontAutoPatchelf = true;

    nativeBuildInputs = lib.optionals isLinux [autoPatchelfHook];

    installPhase = ''
      runHook preInstall
      libexec="$out/libexec/blood"
      mkdir -p "$libexec"
      ${
        if isDarwin
        then extractSigned
        else extractPatchedAndReseal
      }
      test -s "$libexec/std-store/sysroot.k2"
      diff -ru "$libexec/share/skill" ${blood-skill}
      runHook postInstall
    '';
  }
