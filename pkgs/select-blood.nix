{
  lib,
  bloodReleases,
  pins,
}: let
  inherit (import ./lock.nix {inherit lib;}) officialUrl readLock readToolchain;

  available = lib.concatStringsSep ", " (builtins.attrNames bloodReleases);
  versionOfCommit = lib.mapAttrs' (version: release: lib.nameValuePair release.commit version) pins.releases;

  releaseTag = dep: let
    tag = builtins.match "refs/tags/v([0-9]+[.][0-9]+[.][0-9]+)" dep.ref;
  in
    if tag == null
    then null
    else lib.head tag;

  isOfficialRelease = dep:
    dep.url
    == officialUrl
    && (releaseTag dep != null || (dep.ref == "" && dep.commit != "" && versionOfCommit ? ${dep.commit}));

  lockedVersion = file: dep: let
    tagged = releaseTag dep;
    version =
      if dep.commit == ""
      then tagged
      else versionOfCommit.${dep.commit} or null;
    isRelease = version != null && bloodReleases ? ${version} && (tagged == null || tagged == version);
    source = lib.concatStringsSep " at commit " (lib.filter (part: part != "") [dep.ref dep.rev]);
  in
    if isRelease
    then version
    else throw "${toString file} locks ${dep.name} to Blood's own repository, ${source}, which matches no release that blood-nix pins (${available}). Update the blood-nix flake input, or choose a release with `toolchain`.";

  pinInLock = args: let
    lock = readLock args;
    official = lib.filter isOfficialRelease lock.deps;
    versions = lib.groupBy (lockedVersion lock.file) official;
    listed = lib.mapAttrsToList (version: deps: "${version} for ${lib.concatMapStringsSep ", " (dep: dep.name) deps}") versions;
  in
    if lock == null || official == []
    then null
    else if lib.length listed > 1
    then throw "${toString lock.file} locks packages from different Blood releases: ${lib.concatStringsSep "; " listed}. Run `blood pkg update` to lock one release, or choose one with `toolchain`."
    else {
      inherit (lock) file;
      version = lib.head (builtins.attrNames versions);
    };

  chosenVersion = {
    src,
    lockFile,
    toolchain,
    allowOldToolchain,
  }: let
    manifestPin = readToolchain src;
    lockPin = pinInLock {inherit lockFile src;};
    command = arguments: "run `blood ${arguments}` (without a dev shell: `nix run github:grisetio/blood-nix -- ${arguments}`)";
    pin =
      if toolchain != null
      then {
        version = toolchain;
        owner = "The `toolchain` argument";
        upgrade = "set it to \"${pins.default}\"";
      }
      else if manifestPin != null
      then {
        inherit (manifestPin) version;
        owner = toString manifestPin.file;
        upgrade = command "toolchain use ${pins.default}";
      }
      else if lockPin != null
      then {
        inherit (lockPin) version;
        owner = toString lockPin.file;
        upgrade = command "pkg update";
      }
      else {version = pins.default;};
  in
    if !bloodReleases ? ${pin.version}
    then throw "${pin.owner} asks for Blood ${pin.version}, which blood-nix does not pin. It pins ${available}. Update the blood-nix flake input, or choose one of those releases."
    else if lib.versionOlder pin.version pins.oldestPin && !allowOldToolchain
    then throw "${pin.owner} asks for Blood ${pin.version}, but releases before ${pins.oldestPin} are below Blood's security floor. To upgrade to ${pins.default}, ${pin.upgrade}. To accept the risk and keep ${pin.version}, pass `allowOldToolchain = true`."
    else pin.version;
in
  {
    src ? null,
    blood ? null,
    lockFile ? null,
    toolchain ? null,
    allowOldToolchain ? false,
  }:
    if blood == null
    then bloodReleases.${chosenVersion {inherit allowOldToolchain lockFile src toolchain;}}
    else if toolchain == null || toolchain == blood.version
    then blood
    else throw "This call already has Blood ${blood.version}, but `toolchain` asks for ${toolchain}. Drop one of them."
