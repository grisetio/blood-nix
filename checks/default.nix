{
  self,
  nixpkgs,
  pkgs,
}: let
  inherit (pkgs) callPackage lib;
  inherit (pkgs.stdenv.hostPlatform) system;
  inherit (self.packages.${system}) blood blood-nvim blood-skill blood-skill-nix blood-ui blood-vscode blood-zed tree-sitter-blood;

  recipe = name: recipeName:
    pkgs.runCommand "blood-nix-${name}" {
      inherit (self.devShells.${system}.ci) BLOOD_NIX_CI_SHELL BLOOD_NIX_GRAMMARS nativeBuildInputs;
    } ''
      cp -r --no-preserve=mode ${self} source
      cd source
      just ${recipeName}
      touch "$out"
    '';
in
  lib.mapAttrs recipe {
    actionlint = "actionlint";
    deadnix = "deadnix";
    fmt = "fmt-check";
    no-comments = "no-comments";
    shellcheck = "shellcheck";
    unit-tests = "test --verbose";
  }
  // {
    blood-packaging = blood.tests.packaging;
    blood-skill = callPackage ./skill.nix {inherit blood blood-skill blood-skill-nix;};
    build-blood-package = callPackage ./build-blood-package.nix {
      inherit blood;
      inherit (self.legacyPackages.${system}) bloodReleases;
      inherit (self.lib.${system}) buildBloodPackage fetchBloodDeps;
      devShell = self.devShells.${system}.default;
    };
    editors = callPackage ./editors.nix {inherit blood blood-nvim blood-vscode blood-zed tree-sitter-blood;};
    modules = callPackage ./modules.nix {inherit self;};
    project-selector = callPackage ./project-selector.nix {inherit self;};
    releases = callPackage ./releases.nix {inherit self;};
    templates = callPackage ./templates.nix {inherit self nixpkgs;};
    tree-sitter-blood = callPackage ./tree-sitter.nix {inherit blood tree-sitter-blood;};
    ui = callPackage ./ui.nix {
      inherit blood blood-ui;
      inherit (self.lib.${system}) buildBloodPackage mkDevShell;
    };
  }
