{
  blood,
  blood-nvim,
  blood-vscode,
  blood-zed,
  jq,
  neovim-unwrapped,
  nodejs,
  python3,
  runCommand,
  testers,
  tree-sitter-blood,
  wasm-tools,
  writeShellScript,
}: let
  upstream = "${blood.source}/editors";
  redefinedManifestKeys = testers.testBuildFailure (blood-vscode.overrideAttrs {
    outputChecks = {};
    prePatch = ''
      jq '.main = null | .activationEvents = [] | .capabilities = {} | .contributes.configuration = []' \
        package.json >package.json.new
      mv package.json.new package.json
    '';
  });
  vscodeExtension = "${blood-vscode}/share/vscode/extensions/${blood-vscode.vscodeExtUniqueId}";
  recorder = writeShellScript "record-arguments-then-run-blood" ''
    printf '%s\n' "$@" >"$BLOOD_CHECK_RECORD"
    exec blood "$@"
  '';
in
  assert blood-vscode.vscodeExtUniqueId == "anomalyco.blood";
  assert blood-vscode.vscodeExtPublisher == "anomalyco";
  assert blood-vscode.vscodeExtName == "blood";
    runCommand "blood-editors-check" {
      nativeBuildInputs = [
        blood
        jq
        neovim-unwrapped
        nodejs
        (python3.withPackages (ps: [ps.wasmtime]))
        wasm-tools
      ];
    } ''
      export HOME="$TMPDIR/home"
      mkdir -p "$HOME"
      cp -r --no-preserve=mode ${../templates/app} app

      neovim() {
        timeout --kill-after=10 300 nvim --headless --clean -n \
          --cmd 'set runtimepath^=${blood-nvim}' "$@" app/main.blood -c 'luafile ${./neovim.lua}'
      }
      neovim --cmd 'let g:expect_blood_lsp = v:true'
      neovim --cmd 'let g:blood_lsp = v:false'
      neovim --cmd 'lua vim.lsp.enable = nil'

      (
        cd ${blood.source}
        test -d skills/blood/examples
        timeout --kill-after=10 300 nvim --headless --clean -n \
          --cmd 'set runtimepath^=${blood-nvim}' -l editors/nvim/test/indent.lua
      )
      diff -r ${upstream}/nvim/queries ${blood-nvim}/queries
      (cd ${upstream}/nvim && find . -type f ! -path './test/*' ! -path ./README.md) | while read -r file; do
        cmp "${upstream}/nvim/$file" "${blood-nvim}/$file"
      done

      timeout --kill-after=10 300 node ${./vscode.js} ${vscodeExtension} app ${recorder}

      cd ${vscodeExtension}
      jq --exit-status --arg version ${blood.version} '
        .version == $version
        and .publisher == "anomalyco"
        and .name == "blood"
        and .contributes.languages[0].configuration == "./language-configuration.json"
        and .contributes.grammars[0].path == "./blood.tmLanguage.json"
        and .main == "./dist/extension.js"
        and .activationEvents == ["onLanguage:blood"]
        and .capabilities.untrustedWorkspaces.supported == "limited"
        and (.contributes.configuration.properties | map_values(.default)) == {
          "blood.lsp.enable": true,
          "blood.lsp.path": "blood",
          "blood.lsp.arguments": ["lsp"],
          "blood.lsp.env": {}
        }
      ' package.json
      jq --exit-status --slurpfile upstream ${upstream}/textmate/package.json '
        . * ($upstream[0] | del(.version, .engines, .description)) == .
      ' package.json
      jq --raw-output '.contributes.configuration.properties | keys_unsorted[]' package.json >"$TMPDIR/settings"
      sed -n 's/^| `\(blood\.lsp\.[a-z]*\)` .*/\1/p' README.md | diff "$TMPDIR/settings" -
      grep -Fxq '## Debug a program' README.md
      grep -Fq 'from `blood lsp` ([settings](#language-server))' README.md
      if grep -Eq 'No language server|^## Install$|vsce package' README.md; then
        echo "the extension's README still describes upstream's build" >&2
        exit 1
      fi
      grep -F 'upstream now defines main, activationEvents, capabilities, contributes.configuration' \
        ${redefinedManifestKeys}/testBuildFailure.log
      test -s dist/extension.js
      test -s ThirdPartyNotices.txt
      test -z "$(find . -name node_modules)"
      jq --exit-status '.comments.lineComment == "//"' language-configuration.json
      jq --exit-status '.scopeName == "source.blood" and (.patterns | length > 0)' blood.tmLanguage.json

      cd ${blood-zed}
      python3 -IB ${./zed.py} ${blood.version}
      diff -r --exclude=config.toml ${tree-sitter-blood}/queries languages/blood
      wasm-tools validate grammars/blood.wasm
      wasm-tools print grammars/blood.wasm | grep -F '(export "tree_sitter_blood" (func'

      test -s ${tree-sitter-blood}/parser
      test -s ${tree-sitter-blood}/queries/highlights.scm
      touch "$out"
    ''
