{
  blood,
  python3,
  runCommand,
  tree-sitter-blood,
}:
runCommand "tree-sitter-blood-check" {
  nativeBuildInputs = [(python3.withPackages (ps: [ps.tree-sitter]))];
} ''
  python3 -E -s -B ${./.}/tree_sitter_blood.py ${tree-sitter-blood} ${../templates}
  diff -r ${tree-sitter-blood}/queries ${blood.source}/editors/tree-sitter/queries
  touch "$out"
''
