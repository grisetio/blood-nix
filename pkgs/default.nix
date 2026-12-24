{
  lib,
  pkgs,
}: let
  inherit (pkgs) callPackage;
  pins = lib.importJSON ./releases.json;

  packageRelease = version: _: let
    release = callPackage ./release.nix {inherit pins version;};
    blood-skill = callPackage ./blood-skill {inherit release;};
    baseBlood = callPackage ./blood {inherit release blood-skill;};
  in
    baseBlood
    // {
      tests.packaging = callPackage ../checks/packaging.nix {blood = baseBlood;};
    };

  attributeName = version: "blood_${lib.replaceStrings ["." "-"] ["_" "_"] version}";
  bloodReleases = lib.mapAttrs packageRelease pins.releases;
  blood = bloodReleases.${pins.default};
in {
  inherit blood bloodReleases;
  inherit (blood) buildBloodPackage;
  blood-skill = blood.rawSkill;
  bloodByAttribute = lib.mapAttrs' (version: lib.nameValuePair (attributeName version)) bloodReleases;
  tree-sitter-blood = callPackage ./tree-sitter-blood {};
  update = callPackage ./update {};
}
