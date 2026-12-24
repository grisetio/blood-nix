{
  blood,
  blood-nvim,
  blood-vscode,
  jq,
  neovim-unwrapped,
  runCommand,
  tree-sitter-blood,
}: let
  extension = "${blood-vscode}/share/vscode/extensions/${blood-vscode.vscodeExtUniqueId}";
in
  assert blood-vscode.vscodeExtUniqueId == "anomalyco.blood";
  assert blood-vscode.vscodeExtPublisher == "anomalyco";
  assert blood-vscode.vscodeExtName == "blood";
    runCommand "blood-editors-check" {
      nativeBuildInputs = [blood jq neovim-unwrapped];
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

      cd ${extension}
      jq --exit-status --arg version ${blood.version} '
        .version == $version
        and .publisher == "anomalyco"
        and .name == "blood"
        and .contributes.languages[0].configuration == "./language-configuration.json"
        and .contributes.grammars[0].path == "./blood.tmLanguage.json"
      ' package.json
      jq --exit-status '.comments.lineComment == "//"' language-configuration.json
      jq --exit-status '.scopeName == "source.blood" and (.patterns | length > 0)' blood.tmLanguage.json

      test -s ${tree-sitter-blood}/parser
      test -s ${tree-sitter-blood}/queries/highlights.scm
      touch "$out"
    ''
