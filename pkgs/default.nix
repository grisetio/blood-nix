{pkgs}: let
  inherit (pkgs) callPackage;
  release = callPackage ./release.nix {};
  blood-skill = callPackage ./blood-skill {inherit release;};
  blood = callPackage ./blood {inherit release blood-skill;};
in {
  inherit blood blood-skill;
  inherit (blood) buildBloodPackage;
  tree-sitter-blood = callPackage ./tree-sitter-blood {inherit release;};
  update = callPackage ./update {};
}
