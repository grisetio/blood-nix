{
  pkgs ? import <nixpkgs> {},
}: let
  packages = import ./pkgs {
    inherit pkgs;
    inherit (pkgs) lib;
  };
in
  packages // packages.bloodByAttribute
