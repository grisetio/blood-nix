{
  description = "Blood workspace";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    blood-nix = {
      url = "github:grisetio/blood-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = {
    self,
    nixpkgs,
    blood-nix,
  }: let
    forAllSystems = nixpkgs.lib.genAttrs (builtins.attrNames blood-nix.packages);
  in {
    packages = forAllSystems (system: {
      default = blood-nix.lib.${system}.buildBloodPackage {
        pname = "app";
        version = "0.1.0";
        src = ./.;
        entry = "app.main";
        doLint = true;
      };
    });

    checks = forAllSystems (system: {
      inherit (self.packages.${system}) default;
    });

    devShells = forAllSystems (system: {
      default = blood-nix.lib.${system}.mkDevShell {src = ./.;};
    });
  };
}
