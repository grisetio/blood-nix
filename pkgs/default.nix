{
  lib,
  pkgs,
}: let
  inherit (pkgs) callPackage;
  pins = lib.importJSON ./releases.json;

  selectBlood = import ./select-blood.nix {inherit bloodReleases lib pins;};

  packageRelease = version: _: let
    release = callPackage ./release.nix {inherit pins version;};
    blood-skill = callPackage ./blood-skill {inherit release;};
    baseBlood = callPackage ./blood {inherit release blood-skill selectBlood;};
  in
    baseBlood
    // {
      tests = {
        packaging = callPackage ../checks/packaging.nix {blood = baseBlood;};
        source = callPackage ../checks/source.nix {
          inherit release;
          blood = baseBlood;
        };
      };
    };

  attributeName = version: "blood_${lib.replaceStrings ["." "-"] ["_" "_"] version}";
  bloodReleases = lib.mapAttrs packageRelease pins.releases;
  blood = bloodReleases.${pins.default};
  tree-sitter-blood = callPackage ./tree-sitter-blood {};
in {
  inherit blood bloodReleases selectBlood tree-sitter-blood;
  buildBloodPackage = callPackage ./build-blood-package {inherit selectBlood;};
  mkDevShell = callPackage ./dev-shell.nix {inherit selectBlood;};
  blood-nvim = callPackage ./blood-nvim {inherit tree-sitter-blood;};
  blood-skill = blood.rawSkill;
  blood-skill-nix = blood.skill;
  blood-ui = callPackage ./blood-ui {};
  blood-vscode = callPackage ./blood-vscode {};
  blood-zed = callPackage ./blood-zed {};
  bloodByAttribute = lib.mapAttrs' (version: lib.nameValuePair (attributeName version)) bloodReleases;
  update = callPackage ./update {};
}
