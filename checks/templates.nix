{
  self,
  lib,
  nixpkgs,
  runCommand,
  stdenv,
}: let
  inherit (stdenv.hostPlatform) system;

  outputsOf = path: let
    outputs = (import (path + "/flake.nix")).outputs {
      inherit nixpkgs;
      self = outputs;
      blood-nix = self;
    };
  in
    outputs;

  templates = lib.mapAttrs (_: template: outputsOf template.path) (removeAttrs self.templates ["default"]);
  packages = lib.mapAttrs (_: outputs: outputs.packages.${system}.default) templates;
  attributes = lib.concatMapAttrsStringSep "\n" (_: outputs: "${outputs.checks.${system}.default} ${outputs.devShells.${system}.default}") templates;
in
  runCommand "blood-templates-check" {inherit attributes;} ''
    test "$(${lib.getExe packages.app})" = "hello, app"
    test "$(${lib.getExe packages.workspace})" = "hello, workspace"
    cmp ${packages.lib}/share/blood/greeting/lib.blood ${self.templates.lib.path}/lib.blood
    for envrc in ${self.templates.app.path}/.envrc ${self.templates.lib.path}/.envrc ${self.templates.workspace.path}/.envrc; do
      test "$(cat "$envrc")" = "use flake"
    done
    touch "$out"
  ''
