{
  lib,
  callPackage,
  jq,
  tree-sitter,
  release ? callPackage ../release.nix {},
}:
tree-sitter.buildGrammar {
  language = "blood";
  inherit (release) version;
  src = "${release.source}/editors/tree-sitter";
  generate = true;

  postPatch = ''
    ${lib.getExe jq} --arg version ${release.version} '.metadata.version = $version' tree-sitter.json >tree-sitter.json.new
    mv tree-sitter.json.new tree-sitter.json
  '';

  meta = {
    description = "Tree-sitter grammar and queries for the Blood programming language";
    homepage = "https://github.com/anomalyco/blood/tree/v${release.version}/editors/tree-sitter";
    license = lib.licenses.mit;
  };
}
