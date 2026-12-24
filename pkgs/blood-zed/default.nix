{
  lib,
  callPackage,
  pkgsCross,
  stdenvNoCC,
  release ? callPackage ../release.nix {},
}: let
  grammar = callPackage ../tree-sitter-blood {
    inherit release;
    inherit (pkgsCross.wasi32) tree-sitter;
  };
in
  stdenvNoCC.mkDerivation {
    pname = "blood-zed";
    inherit (release) version;
    src = "${release.source}/editors/zed";

    buildCommand = ''
      mkdir -p "$out/grammars"
      sed 's/^version = .*/version = "${release.version}"/' "$src/extension.toml" >"$out/extension.toml"
      cp -r "$src/languages" "$out/"
      cp ${grammar}/parser.wasm "$out/grammars/blood.wasm"
    '';

    meta = {
      description = "Tree-sitter highlighting, indentation and outline for the Blood programming language in Zed";
      homepage = "https://github.com/anomalyco/blood/tree/v${release.version}/editors/zed";
      license = lib.licenses.mit;
    };
  }
