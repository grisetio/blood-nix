{
  lib,
  boundBlood ? null,
  cacert,
  callPackage,
  curl,
  libarchive,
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
  target ? null,
  depsHash ? null,
  env ? {},
  ...
} @ args: let
  inherit (stdenvNoCC.hostPlatform) isDarwin;
  inherit (import ../lock.nix {inherit lib;}) projectManifests readLocalNativeArchives readLock;
  inherit (import ./archive-target.nix {inherit lib;}) hostArchiveTarget normalizeArchiveTarget;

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
  targetSuffix = lib.optionalString (target != null) "-${lib.strings.sanitizeDerivationName target}";
  depsAttrs = {name = "${pname}-${version}-blood-${compiler.version}${targetSuffix}-deps";} // import ./deps-attrs.nix env // sourceAttrs;

  certificates = "${cacert}/etc/ssl/certs/ca-bundle.crt";
  archiveTarget =
    if target == null
    then null
    else normalizeArchiveTarget target;
  isCrossTarget = archiveTarget != null && archiveTarget != hostArchiveTarget stdenvNoCC.hostPlatform;

  fetchedDeps = stdenvNoCC.mkDerivation (depsAttrs
    // {
      inherit src;
      nativeBuildInputs = [compiler curl] ++ lib.optional (!isDarwin) libarchive;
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
        ${lib.optionalString isDarwin ''export PATH="${callPackage ../bsdtar.nix {}}/bin:$PATH"''}
        fetchPackages() {
          fetchStatus=0
          env BLOOD_PKG_CACHE="$out" "$@" blood pkg fetch || fetchStatus=$?
          if ! cmp -s package.lock "$TMPDIR/blood-package.lock"; then
            echo "fetchBloodDeps: blood pkg fetch changed package.lock. Run blood pkg lock and commit or patch in the updated lock." >&2
            exit 1
          fi
          if [ "$fetchStatus" != 0 ]; then
            exit "$fetchStatus"
          fi
        }
        fetchPackages
        ${lib.optionalString isCrossTarget "fetchPackages ${lib.escapeShellArg "BLOOD_NATIVE_TARGET=${target}"}"}
        rm -rf "$out/git" "$out"/native/.install-*.lock
        runHook postInstall
      '';
      env =
        depsAttrs.env
        // {
          CURL_CA_BUNDLE = certificates;
          GIT_SSL_CAINFO = certificates;
          SSL_CERT_FILE = certificates;
        };
      impureEnvVars = lib.fetchers.proxyImpureEnvVars;
      outputHashMode = "recursive";
      outputHashAlgo =
        if depsHash == ""
        then "sha256"
        else null;
      outputHash = depsHash;
    });

  lock = readLock {inherit lockFile src;};
  localNativeArchives = readLocalNativeArchives src;
  installLock = lib.optionalString (lockFile != null) ''
    install -m644 ${writeText "package.lock" (builtins.readFile lock.file)} package.lock
  '';
in
  if depsHash != null
  then fetchedDeps
  else if (lock == null || lock.deps == []) && localNativeArchives == []
  then null
  else
    offlineDeps (depsAttrs
      // {
        inherit compiler installLock localNativeArchives lock target;
        src =
          if sourceAttrs == {}
          then projectManifests src
          else src;
      })
