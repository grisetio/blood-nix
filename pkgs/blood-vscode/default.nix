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
        --slurpfile library ${client}/node_modules/vscode-languageclient/package.json '
          . as $upstream
          | $manifest[0]
          | [(del(.contributes) | keys_unsorted[] | [.]), (.contributes | keys_unsorted[] | ["contributes", .])]
          | map(select(IN($upstream | paths)) | join("."))
          | if . == [] then $upstream * $manifest[0]
            else error("upstream now defines \(join(", ")), which pkgs/blood-vscode/manifest.json adds") end
          | .version = $version
          | .engines = $library[0].engines
          | .description = "Blood language support: syntax highlighting and the blood lsp language server"
        ' package.json >package.json.new
      mv package.json.new package.json

      awk -v languageServer=${./language-server.md} '
        /^## / { installing = 0 }
        /^## Install$/ { installing = 1; sections++; while ((getline line < languageServer) > 0) print line; print "" }
        /^- No language server yet/ {
          features++
          print "- Hover, go to definition, document and workspace symbols, folding, and diagnostics, from `blood lsp` ([settings](#language-server))."
          next
        }
        !installing
        END {
          if (sections != 1 || features != 1) {
            print "upstream README.md needs one \"## Install\" section and one \"- No language server yet\" item to replace" >"/dev/stderr"
            exit 1
          }
        }
      ' README.md >README.md.new
      mv README.md.new README.md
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
