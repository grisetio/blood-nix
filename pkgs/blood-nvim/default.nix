{
  lib,
  callPackage,
  tree-sitter-blood,
  vimUtils,
  release ? callPackage ../release.nix {},
}:
vimUtils.buildVimPlugin {
  pname = "blood-nvim";
  inherit (release) version;
  src = ./runtime;

  postInstall = ''
    mkdir -p "$out/ftdetect" "$out/parser" "$out/queries"
    cp ${release.source}/editors/nvim/ftdetect/blood.lua "$out/ftdetect/blood.lua"
    ln -s ${tree-sitter-blood}/parser "$out/parser/blood.so"
    ln -s ${tree-sitter-blood}/queries "$out/queries/blood"
  '';

  meta = {
    description = "Neovim filetype, Tree-sitter highlighting and language server setup for the Blood programming language";
    homepage = "https://github.com/anomalyco/blood/tree/v${release.version}/editors/nvim";
    license = lib.licenses.mit;
  };
}
