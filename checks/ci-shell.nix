{
  actionlint,
  alejandra,
  deadnix,
  git,
  just,
  linkFarm,
  mkShellNoCC,
  python3,
  shellcheck,
  tree-sitter-blood,
  tree-sitter-grammars,
}:
mkShellNoCC {
  packages = [
    actionlint
    alejandra
    deadnix
    git
    just
    (python3.withPackages (ps: [ps.tree-sitter]))
    shellcheck
  ];
  BLOOD_NIX_CI_SHELL = "1";
  BLOOD_NIX_GRAMMARS = linkFarm "blood-nix-lint-grammars" {
    bash = tree-sitter-grammars.tree-sitter-bash;
    blood = tree-sitter-blood;
    javascript = tree-sitter-grammars.tree-sitter-javascript;
    just = tree-sitter-grammars.tree-sitter-just;
    lua = tree-sitter-grammars.tree-sitter-lua;
    nix = tree-sitter-grammars.tree-sitter-nix;
    python = tree-sitter-grammars.tree-sitter-python;
    rust = tree-sitter-grammars.tree-sitter-rust;
    toml = tree-sitter-grammars.tree-sitter-toml;
    yaml = tree-sitter-grammars.tree-sitter-yaml;
  };
}
