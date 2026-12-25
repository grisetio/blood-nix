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
  src = "${release.source}/editors/nvim";

  postPatch = ''
    rm -rf README.md test
    mkdir -p parser
    cp --recursive --no-preserve=mode --update=none ${./runtime}/. .
    cp --symbolic-link --update=none ${tree-sitter-blood}/parser parser/blood.so
  '';

  meta = {
    description = "Neovim filetype, indentation, Tree-sitter highlighting and language server setup for the Blood programming language";
    homepage = "https://github.com/anomalyco/blood/tree/v${release.version}/editors/nvim";
    license = lib.licenses.mit;
  };
}
