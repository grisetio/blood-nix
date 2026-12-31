{
  lib,
  b3sum,
  callPackage,
  git,
  runCommand,
  stdenvNoCC,
  fetchGitSource ? callPackage ./fetch-git-source.nix {},
}: {
  compiler,
  lock,
  installLock ? "",
  allowRefusal ? false,
  ...
} @ args: let
  inherit (import ../lock.nix {inherit lib;}) officialUrl;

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
    {inherit commit tags url;}
    // (
      if isRelease
      then releaseSource
      else fetchGitSource {inherit commit tags url;}
    );

  sources = map sourceOf (lib.attrValues (lib.groupBy (dep: "${dep.url} ${dep.commit}") (map pinned lock.deps)));

  fetchPackages = ''
    mkdir -p "$out"
    ${lib.concatMapStringsSep "\n" (source: "bash ${./git-mirror.sh} ${lib.escapeShellArgs ([source.url source.commit source.tree source.commitObject] ++ source.tags)}") sources}
    blood pkg fetch --offline
  '';
  recordRefusal = ''
    mkdir -p "$out"
    status=0
    bash -euc ${lib.escapeShellArg fetchPackages} >"$refusal" 2>&1 || status=$?
    cat "$refusal"
    case "$status" in
      0) : >"$refusal" ;;
      1) ;;
      *) exit "$status" ;;
    esac
  '';
in
  stdenvNoCC.mkDerivation (removeAttrs args ["allowRefusal" "compiler" "lock" "installLock"]
    // lib.optionalAttrs allowRefusal {outputs = ["out" "refusal"];}
    // {
      nativeBuildInputs = [compiler b3sum git];
      installPhase = ''
        runHook preInstall
        export HOME="$TMPDIR/blood-home" BLOOD_PKG_CACHE="$out"
        mkdir -p "$HOME"
        rm -rf .blood
        ${installLock}
        ${
          if allowRefusal
          then recordRefusal
          else fetchPackages
        }
        rm -rf "$out/git"
        runHook postInstall
      '';
    })
