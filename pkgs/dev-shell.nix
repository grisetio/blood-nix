{
  lib,
  callPackage,
  clang,
  git,
  linuxPackages,
  mkShellNoCC,
  perf ? linuxPackages.perf,
  selectBlood,
  stdenvNoCC,
  writeText,
  offlineDeps ? callPackage ./build-blood-package/offline-deps.nix {},
}: {
  src ? null,
  blood ? null,
  lockFile ? null,
  toolchain ? null,
  allowOldToolchain ? false,
  seedDeps ? true,
  packages ? [],
  shellHook ? "",
  passthru ? {},
  ...
} @ args: let
  inherit (import ./lock.nix {inherit lib;}) isLocal officialUrl projectManifests readLocalNativeArchives readLock;

  compiler = selectBlood {inherit allowOldToolchain blood lockFile src toolchain;};

  lock = readLock {inherit lockFile src;};
  fromAnotherRelease = dep: dep.url == officialUrl && lib.hasPrefix "refs/tags/v" dep.ref && dep.ref != "refs/tags/v${compiler.version}";
  hasOtherRelease = lock != null && lib.any fromAnotherRelease lock.deps;
  hasLockedDeps = lock != null && lock.deps != [];
  localNativeArchives = readLocalNativeArchives src;
  isSeedable = isLocal src && !hasOtherRelease && (hasLockedDeps || localNativeArchives != []);
  packageList =
    if lock != null
    then toString lock.file
    else "local package manifests in ${toString src}";
  lockedDeps = offlineDeps (import ./build-blood-package/deps-attrs.nix (args // args.env or {})
    // {
      inherit compiler localNativeArchives lock;
      name = "blood-dev-shell-deps";
      src = projectManifests src;
      installLock = lib.optionalString (lockFile != null) ''
        install -m644 ${writeText "package.lock" (builtins.readFile lock.file)} package.lock
      '';
      allowRefusal = true;
    });
  attempt = builtins.tryEval (
    if isSeedable
    then
      builtins.addErrorContext "while getting the packages in ${packageList} for mkDevShell. To open the shell without them, set `seedDeps = false`."
      (builtins.seq lockedDeps.drvPath lockedDeps)
    else null
  );
  bloodDeps =
    if seedDeps && attempt.success
    then attempt.value
    else null;
  cacheLayout =
    if lib.versionAtLeast compiler.version "0.0.23"
    then "v1"
    else "flat";
in
  mkShellNoCC (
    {BLOOD_NIX_SKILL = compiler.skill;}
    // removeAttrs args ["allowOldToolchain" "blood" "lockFile" "seedDeps" "src" "toolchain"]
    // {
      packages =
        [compiler (compiler.lld or (callPackage ./lld.nix {})) git]
        ++ lib.optionals stdenvNoCC.hostPlatform.isLinux [clang perf]
        ++ packages;
      shellHook =
        lib.optionalString (bloodDeps != null) ''
          bash ${./seed-package-cache.sh} ${bloodDeps} ${bloodDeps.refusal} ${cacheLayout} || echo "mkDevShell: could not fill Blood's package cache. Run \`blood pkg fetch\`." >&2
        ''
        + shellHook;
      passthru =
        {
          inherit bloodDeps;
          blood = compiler;
        }
        // passthru;
    }
  )
