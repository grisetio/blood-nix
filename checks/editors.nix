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
  tree-sitter-blood,
  wasm-tools,
  writeShellScript,
}: let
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
