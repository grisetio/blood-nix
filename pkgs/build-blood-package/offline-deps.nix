{
  lib,
  b3sum,
  callPackage,
  fetchurl,
  git,
  python3,
  runCommand,
  stdenvNoCC,
  fetchGitSource ? callPackage ./fetch-git-source.nix {},
}: {
  compiler,
  lock ? null,
  localNativeArchives ? [],
  target ? null,
  fetchNativeArchive ? ({
    url,
    sha256,
    ...
  }:
    fetchurl {inherit url sha256;}),
  installLock ? "",
  allowRefusal ? false,
  ...
} @ args: let
  inherit (import ../lock.nix {inherit lib;}) officialUrl;
  inherit (import ./archive-target.nix {inherit lib;}) hostArchiveTarget normalizeArchiveTarget;

  lockedDeps =
    if lock == null
    then []
    else lock.deps;

  releaseSource = {
    tree = compiler.source;
    commitObject =
      runCommand "blood-${compiler.version}-commit" {
        inherit (compiler) commitObject;
        preferLocalBuild = true;
        outputHashMode = "flat";
        outputHashAlgo = "sha1";
        outputHash = compiler.commit;
      } ''
        printf %s "$commitObject" | base64 -d >body
        printf 'commit %s\0' "$(wc -c <body)" | cat - body >"$out"
      '';
  };

  pinned = dep: let
    refuse = problem: throw "${toString lock.file}: ${dep.name} ${problem}, or set `depsHash = lib.fakeHash` to let Blood fetch the packages.";
  in
    if dep.url == "" || dep.commit == ""
    then refuse "needs a `url` and a `commit`, or Nix cannot fetch it without a hash. Run `blood pkg lock` to record them"
    else if !lib.hasPrefix "https://" dep.url
    then refuse "comes from `${dep.url}`, and Nix fetches locked packages only from `https://` URLs. Use such a URL"
    else dep;

  nonEmpty = value:
    if value == null || value == ""
    then null
    else toString value;

  officialRepoUrl = let
    pkgRepo = nonEmpty (args.env.BLOOD_PKG_OFFICIAL_REPO or null);
    toolchainRepo = nonEmpty (args.env.BLOOD_TOOLCHAIN_REPO or null);
  in
    if pkgRepo != null
    then pkgRepo
    else if toolchainRepo != null
    then
      if lib.hasInfix "://" toolchainRepo || lib.hasPrefix "/" toolchainRepo
      then toolchainRepo
      else if lib.hasSuffix ".git" toolchainRepo
      then "https://github.com/${toolchainRepo}"
      else "https://github.com/${toolchainRepo}.git"
    else officialUrl;

  sourceOf = deps: let
    inherit (lib.head deps) commit;
    lockedUrl = (lib.head deps).url;
    isOfficial = lockedUrl == officialUrl;
    tags = lib.unique (lib.filter (lib.hasPrefix "refs/tags/") (map (dep: dep.ref) deps));
    isRelease = isOfficial && commit == compiler.commit or null && lib.all (tag: tag == "refs/tags/v${compiler.version}") tags;
    url =
      if isOfficial
      then officialRepoUrl
      else lockedUrl;
  in
    {inherit commit deps isRelease tags url;}
    // (
      if isRelease
      then releaseSource
      else fetchGitSource {inherit commit tags url;}
    );

  sources = map sourceOf (lib.attrValues (lib.groupBy (dep: "${dep.url} ${dep.commit}") (map pinned lockedDeps)));

  hostTarget = hostArchiveTarget stdenvNoCC.hostPlatform;
  crossTarget =
    if target == null
    then null
    else normalizeArchiveTarget target;
  wantedTargets = lib.unique (lib.filter (name: name != null) [hostTarget crossTarget]);
  officialArchives = dep:
    if dep.allowFfi or false
    then lib.mapAttrsToList (name: archive: archive // {target = name;}) ((compiler.nativeArchives or {}).${dep.path or ""} or {})
    else [];
  availableArchives = localNativeArchives ++ lib.concatMap (source: lib.optionals source.isRelease (lib.concatMap officialArchives source.deps)) sources;
  wantedArchives = lib.filter (archive: lib.elem archive.target wantedTargets) availableArchives;
  nativeArchives = map lib.head (lib.attrValues (lib.groupBy (archive: archive.sha256) wantedArchives));

  stageNativeArchive = archive: let
    format =
      if lib.hasSuffix ".zip" archive.url
      then "zip"
      else "tar.gz";
  in ''python3 -I -B ${./stage_native_archive.py} ${fetchNativeArchive archive} ${archive.sha256} ${format} "$out/native"'';
  stageNativeArchives = lib.concatMapStringsSep "\n" stageNativeArchive nativeArchives;

  fetchPackages = ''
    ${lib.concatMapStringsSep "\n" (source: "bash ${./git-mirror.sh} ${lib.escapeShellArgs ([source.url source.commit source.tree source.commitObject] ++ source.tags)}") sources}
    blood pkg fetch --offline
  '';
  recordRefusal = ''
    status=0
    bash -euc ${lib.escapeShellArg fetchPackages} >"$refusal" 2>&1 || status=$?
    cat "$refusal"
    case "$status" in
      0) : >"$refusal" ;;
      1) ;;
      *) exit "$status" ;;
    esac
  '';
  installPackages =
    if lock == null
    then lib.optionalString allowRefusal ": >\"$refusal\""
    else if allowRefusal
    then recordRefusal
    else fetchPackages;
in
  stdenvNoCC.mkDerivation (removeAttrs args ["allowRefusal" "compiler" "fetchNativeArchive" "installLock" "localNativeArchives" "lock" "target"]
    // lib.optionalAttrs allowRefusal {outputs = ["out" "refusal"];}
    // {
      nativeBuildInputs = [compiler b3sum git] ++ lib.optional (nativeArchives != []) python3;
      installPhase = ''
        runHook preInstall
        export HOME="$TMPDIR/blood-home" BLOOD_PKG_CACHE="$out"
        mkdir -p "$HOME" "$out"
        rm -rf .blood
        ${installLock}
        ${stageNativeArchives}
        ${installPackages}
        rm -rf "$out/git"
        runHook postInstall
      '';
    })
