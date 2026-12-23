{pkgs}: let
  inherit (pkgs) callPackage;
  release = callPackage ./release.nix {};
  blood-skill = callPackage ./blood-skill {inherit release;};
  baseBlood = callPackage ./blood {inherit release blood-skill;};
  blood =
    baseBlood
    // {
      tests.packaging = callPackage ../checks/packaging.nix {blood = baseBlood;};
    };
in {
  inherit blood blood-skill;
  inherit (blood) buildBloodPackage;
  tree-sitter-blood = callPackage ./tree-sitter-blood {inherit release;};
  update = callPackage ./update {};
}
