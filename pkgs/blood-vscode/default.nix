{
  lib,
  callPackage,
  esbuild,
  importNpmLock,
  jq,
  nodejs,
  vscode-utils,
  release ? callPackage ../release.nix {},
}: let
  client = importNpmLock.buildNodeModules {
    inherit nodejs;
    npmRoot = ./client;
  };
in
  vscode-utils.buildVscodeExtension {
    pname = "anomalyco-blood";
    inherit (release) version;
    src = "${release.source}/editors/textmate";
    sourceRoot = "textmate";
    vscodeExtPublisher = "anomalyco";
    vscodeExtName = "blood";
    vscodeExtUniqueId = "anomalyco.blood";

    nativeBuildInputs = [esbuild jq];

    postPatch = ''
      jq --arg version ${release.version} \
        --slurpfile manifest ${./manifest.json} \
        --slurpfile library ${client}/node_modules/vscode-languageclient/package.json \
        '. * $manifest[0] | .version = $version | .engines = $library[0].engines' \
        package.json >package.json.new
      mv package.json.new package.json
      cp ${./README.md} README.md
    '';

    buildPhase = ''
      runHook preBuild

      NODE_PATH=${client}/node_modules esbuild ${./client/extension.js} --outfile=dist/extension.js \
        --bundle --external:vscode --platform=node --format=cjs --target=node20 --minify --line-limit=120

      jq --raw-output '.packages | keys[] | select(. != "")' ${client}/package-lock.json | while read -r package; do
        printf '%s\n\n' "''${package#node_modules/}"
        cat ${client}/"$package"/[Ll][Ii][Cc][Ee][Nn][Ss][Ee]*
        echo
      done >ThirdPartyNotices.txt

      runHook postBuild
    '';

    outputChecks.out.allowedReferences = [];

    meta = {
      description = "Syntax highlighting, editing rules and language server client for the Blood programming language in VS Code";
      homepage = "https://github.com/anomalyco/blood/tree/v${release.version}/editors/textmate";
      license = lib.licenses.mit;
    };
  }
