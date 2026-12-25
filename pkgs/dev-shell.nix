{
  lib,
  callPackage,
  clang,
  git,
  mkShellNoCC,
  selectBlood,
  stdenvNoCC,
  writeText,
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
  inherit (import ./lock.nix {inherit lib;}) isLocal officialUrl projectManifests readLock;

  compiler = selectBlood {inherit allowOldToolchain blood lockFile src toolchain;};

  lock = readLock {inherit lockFile src;};
  fromAnotherRelease = dep: dep.url == officialUrl && lib.hasPrefix "refs/tags/v" dep.ref && dep.ref != "refs/tags/v${compiler.version}";
  isSeedable = isLocal src && lock != null && lock.deps != [] && !lib.any fromAnotherRelease lock.deps;
  lockedDeps = callPackage ./build-blood-package/offline-deps.nix {} (import ./build-blood-package/deps-attrs.nix (args // args.env or {})
    // {
      inherit compiler lock;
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
      builtins.addErrorContext "while getting the packages in ${toString lock.file} for mkDevShell. To open the shell without them, set `seedDeps = false`."
      (builtins.seq lockedDeps.drvPath lockedDeps)
    else null
  );
  bloodDeps =
    if seedDeps && attempt.success
    then attempt.value
    else null;
in
  mkShellNoCC (
    {BLOOD_NIX_SKILL = compiler.skill;}
    // removeAttrs args ["allowOldToolchain" "blood" "lockFile" "seedDeps" "src" "toolchain"]
    // {
      packages =
        [compiler (compiler.lld or (callPackage ./lld.nix {})) git]
        ++ lib.optionals stdenvNoCC.hostPlatform.isLinux [clang]
        ++ packages;
      shellHook =
        lib.optionalString (bloodDeps != null) ''
          bash ${./seed-package-cache.sh} ${bloodDeps} ${bloodDeps.refusal} || echo "mkDevShell: could not fill Blood's package cache. Run \`blood pkg fetch\`." >&2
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
