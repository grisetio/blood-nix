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
in {
  inherit version systems;
  inherit (pins) oldestPin;
  inherit (release) commit commitObject;
  seed = release.seed or null;

  source = fetchFromGitHub {
    owner = "anomalyco";
    repo = "blood";
    rev = release.commit;
    hash = release.sourceHash;
  };

  archive = system: let
    platform =
      release.platforms.${system}
      or (throw "Blood ${version} has no release archive for ${system}; it supports ${lib.concatStringsSep ", " systems}");
  in
    fetchurl {
      url = "https://github.com/anomalyco/blood/releases/download/v${version}/${platform.asset}";
      inherit (platform) hash;
    };
}
