{
  pkgs ? import <nixpkgs> {},
}:
import ./pkgs {
  inherit pkgs;
  inherit (pkgs) lib;
}
