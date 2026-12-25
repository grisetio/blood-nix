{
  lib,
  pkgs,
}: let
  inherit (pkgs) callPackage;
  pins = lib.importJSON ./releases.json;

  selectBlood = import ./select-blood.nix {inherit bloodReleases lib pins;};

  releases = lib.mapAttrs (version: _: callPackage ./release.nix {inherit pins version;}) pins.releases;
  release = releases.${pins.default};

  packageRelease = release: let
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
  bloodReleases = lib.mapAttrs (_: packageRelease) releases;
  blood = bloodReleases.${pins.default};
  tree-sitter-blood = callPackage ./tree-sitter-blood {inherit release;};
in {
  inherit blood bloodReleases selectBlood tree-sitter-blood;
  buildBloodPackage = callPackage ./build-blood-package {inherit selectBlood;};
  mkDevShell = callPackage ./dev-shell.nix {inherit selectBlood;};
  blood-nvim = callPackage ./blood-nvim {inherit release tree-sitter-blood;};
  blood-skill = blood.rawSkill;
  blood-skill-nix = blood.skill;
  blood-ui = callPackage ./blood-ui {inherit release;};
  blood-vscode = callPackage ./blood-vscode {inherit release;};
  blood-zed = callPackage ./blood-zed {inherit release;};
  bloodByAttribute = lib.mapAttrs' (version: lib.nameValuePair (attributeName version)) bloodReleases;
  update = callPackage ./update {};
}
