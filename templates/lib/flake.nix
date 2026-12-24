{
  description = "Blood library";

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
        pname = "greeting";
        version = "0.1.0";
        src = ./.;
        emit = "source";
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
