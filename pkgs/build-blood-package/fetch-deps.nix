{
  lib,
  boundBlood ? null,
  cacert,
  callPackage,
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
  depsHash ? null,
  env ? {},
  ...
} @ args: let
  inherit (import ../lock.nix {inherit lib;}) projectManifests readLock;

  compiler = selectBlood {inherit allowOldToolchain blood lockFile src toolchain;};

  sourceAttrs =
    builtins.intersectAttrs {
      patches = null;
      postPatch = null;
      postUnpack = null;
      prePatch = null;
      sourceRoot = null;
    }
    args;
  depsAttrs = {name = "${pname}-${version}-blood-${compiler.version}-deps";} // import ./deps-attrs.nix env // sourceAttrs;

  fetchedDeps = stdenvNoCC.mkDerivation (depsAttrs
    // {
      inherit src;
      nativeBuildInputs = [compiler];
      installPhase = ''
        runHook preInstall
        export HOME="$TMPDIR/blood-home"
        mkdir -p "$HOME" "$out"
        rm -rf .blood
        if [ ! -f package.lock ]; then
          echo "fetchBloodDeps: package.lock is missing. Run blood pkg lock and include it in the source after patches." >&2
          exit 1
        fi
        cp package.lock "$TMPDIR/blood-package.lock"
        fetchStatus=0
        BLOOD_PKG_CACHE="$out" blood pkg fetch || fetchStatus=$?
        if ! cmp -s package.lock "$TMPDIR/blood-package.lock"; then
          echo "fetchBloodDeps: blood pkg fetch changed package.lock. Run blood pkg lock and commit or patch in the updated lock." >&2
          exit 1
        fi
        if [ "$fetchStatus" != 0 ]; then
          exit "$fetchStatus"
        fi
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

  lock = readLock {inherit lockFile src;};
  installLock = lib.optionalString (lockFile != null) ''
    install -m644 ${writeText "package.lock" (builtins.readFile lock.file)} package.lock
  '';
in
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
      })
