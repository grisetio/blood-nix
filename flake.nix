{
  description = "Nix packages, modules, templates and a hermetic builder for the Blood programming language";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = {
    self,
    nixpkgs,
  }: let
    inherit (nixpkgs) lib;
    systems = ["x86_64-linux" "aarch64-linux" "aarch64-darwin"];
    forAllSystems = f: lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    bloodPackages = pkgs: import ./pkgs {inherit lib pkgs;};
  in {
    packages = forAllSystems (pkgs: let
      inherit (bloodPackages pkgs) blood blood-skill tree-sitter-blood update;
    in {
      inherit blood blood-skill tree-sitter-blood update;
      default = blood;
    });

    legacyPackages = forAllSystems (pkgs: let
      inherit (bloodPackages pkgs) bloodByAttribute bloodReleases;
    in
      bloodByAttribute // {inherit bloodReleases;});

    apps = forAllSystems (pkgs: let
      app = package: {
        type = "app";
        program = lib.getExe package;
        meta = {inherit (package.meta) description;};
      };
      packages = self.packages.${pkgs.stdenv.hostPlatform.system};
    in {
      default = app packages.blood;
      blood = app packages.blood;
      update = app packages.update;
    });

    lib = forAllSystems (pkgs: {
      inherit (self.packages.${pkgs.stdenv.hostPlatform.system}.blood) buildBloodPackage;
    });

    overlays.default = final: _prev: let
      inherit (bloodPackages final) blood blood-skill bloodByAttribute bloodReleases buildBloodPackage tree-sitter-blood;
    in
      bloodByAttribute // {inherit blood blood-skill bloodReleases buildBloodPackage tree-sitter-blood;};

    nixosModules.default = lib.modules.importApply ./modules/system.nix self;
    darwinModules.default = lib.modules.importApply ./modules/system.nix self;
    homeManagerModules.default = lib.modules.importApply ./modules/home-manager.nix self;

    devShells = forAllSystems (pkgs: {
      default = pkgs.mkShellNoCC {
        packages =
          [
            self.packages.${pkgs.stdenv.hostPlatform.system}.blood
            pkgs.git
            (pkgs.callPackage ./pkgs/lld.nix {})
          ]
          ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [pkgs.clang];
      };
      ci = pkgs.callPackage ./checks/ci-shell.nix {
        inherit (self.packages.${pkgs.stdenv.hostPlatform.system}) tree-sitter-blood;
      };
    });

    checks = forAllSystems (pkgs: import ./checks {inherit self nixpkgs pkgs;});

    formatter = forAllSystems (pkgs: pkgs.alejandra);

    templates = {
      default = self.templates.app;
      app = {
        path = ./templates/app;
        description = "Blood program with a hermetic Nix build, tests and a dev shell";
      };
      lib = {
        path = ./templates/lib;
        description = "Blood library with Nix-run checks and a dev shell";
      };
      workspace = {
        path = ./templates/workspace;
        description = "Blood workspace with a program, a library and a dev shell";
      };
    };
  };
}
