{
  lib,
  fetchFromGitHub,
  fetchurl,
  pin ? lib.importJSON ./pin.json,
}: let
  systems = builtins.attrNames pin.platforms;
in {
  inherit (pin) version;
  inherit systems;

  source = fetchFromGitHub {
    owner = "anomalyco";
    repo = "blood";
    tag = "v${pin.version}";
    hash = pin.sourceHash;
  };

  archive = system: let
    platform =
      pin.platforms.${system}
      or (throw "Blood ${pin.version} has no release archive for ${system}; it supports ${lib.concatStringsSep ", " systems}");
  in
    fetchurl {
      url = "https://github.com/anomalyco/blood/releases/download/v${pin.version}/${platform.asset}";
      inherit (platform) hash;
    };
}
