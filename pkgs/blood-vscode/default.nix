{
  lib,
  callPackage,
  jq,
  vscode-utils,
  release ? callPackage ../release.nix {},
}:
vscode-utils.buildVscodeExtension {
  pname = "anomalyco-blood";
  inherit (release) version;
  src = "${release.source}/editors/textmate";
  sourceRoot = "textmate";
  vscodeExtPublisher = "anomalyco";
  vscodeExtName = "blood";
  vscodeExtUniqueId = "anomalyco.blood";

  nativeBuildInputs = [jq];

  postPatch = ''
    jq --arg version ${release.version} '.version = $version' package.json >package.json.new
    mv package.json.new package.json
  '';

  meta = {
    description = "Syntax highlighting and editing rules for the Blood programming language in VS Code";
    homepage = "https://github.com/anomalyco/blood/tree/v${release.version}/editors/textmate";
    license = lib.licenses.mit;
  };
}
