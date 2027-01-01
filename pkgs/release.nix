{
  lib,
  fetchFromGitHub,
  fetchurl,
  pins ? lib.importJSON ./releases.json,
  version ? pins.default,
}: let
  release =
    pins.releases.${version}
    or (throw "blood-nix does not pin Blood ${version}; it pins ${lib.concatStringsSep ", " (builtins.attrNames pins.releases)}");
  systems = builtins.attrNames release.platforms;
  seed = release.seed or null;

  platformFor = system:
    release.platforms.${system}
    or (throw "Blood ${version} has no release archive for ${system}; it supports ${lib.concatStringsSep ", " systems}");

  fetchArchive = tag: asset: hash:
    fetchurl {
      url = "https://github.com/anomalyco/blood/releases/download/v${tag}/${asset}";
      inherit hash;
    };
in {
  inherit seed version systems;
  inherit (pins) oldestPin;
  inherit (release) commit commitObject;
  nativeArchives = release.nativeArchives or {};

  source = fetchFromGitHub {
    owner = "anomalyco";
    repo = "blood";
    rev = release.commit;
    hash = release.sourceHash;
  };

  archive = system: let
    platform = platformFor system;
  in
    fetchArchive version platform.asset platform.hash;

  seedArchive = system:
    if seed == null
    then throw "Blood ${version} does not name the seed compiler that built it, so its source can't be verified"
    else
      fetchArchive seed.version
      (lib.replaceStrings ["blood-${version}-"] ["blood-${seed.version}-"] (platformFor system).asset)
      (seed.hashes.${system}
      or (throw "Blood ${version} pins no seed compiler for ${system}, so its source can't be verified there; Blood ${seed.version} is its seed on ${lib.concatStringsSep ", " (builtins.attrNames seed.hashes)}"));
}
