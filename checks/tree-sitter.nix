{
  blood,
  lib,
  python3,
  runCommand,
  tree-sitter-blood,
}: let
  source = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [./grammars.py ./tree_sitter_blood.py];
  };
in
  runCommand "tree-sitter-blood-check" {
    nativeBuildInputs = [(python3.withPackages (ps: [ps.tree-sitter]))];
  } ''
    python3 -E -s -B ${source}/tree_sitter_blood.py ${tree-sitter-blood} ${../templates}
    diff -r ${tree-sitter-blood}/queries ${blood.source}/editors/tree-sitter/queries
    touch "$out"
  ''
