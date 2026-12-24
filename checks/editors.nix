{
  blood,
  blood-nvim,
  blood-vscode,
  blood-zed,
  jq,
  neovim-unwrapped,
  runCommand,
  toml2json,
  tree-sitter-blood,
  wasm-tools,
}: let
  vscodeExtension = "${blood-vscode}/share/vscode/extensions/${blood-vscode.vscodeExtUniqueId}";
in
  assert blood-vscode.vscodeExtUniqueId == "anomalyco.blood";
  assert blood-vscode.vscodeExtPublisher == "anomalyco";
  assert blood-vscode.vscodeExtName == "blood";
    runCommand "blood-editors-check" {
      nativeBuildInputs = [blood jq neovim-unwrapped toml2json wasm-tools];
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

      cd ${vscodeExtension}
      jq --exit-status --arg version ${blood.version} '
        .version == $version
        and .publisher == "anomalyco"
        and .name == "blood"
        and .contributes.languages[0].configuration == "./language-configuration.json"
        and .contributes.grammars[0].path == "./blood.tmLanguage.json"
      ' package.json
      jq --exit-status '.comments.lineComment == "//"' language-configuration.json
      jq --exit-status '.scopeName == "source.blood" and (.patterns | length > 0)' blood.tmLanguage.json

      cd ${blood-zed}
      toml2json <extension.toml | jq --exit-status --arg version ${blood.version} '
        .id == "blood" and .version == $version and (.grammars | has("blood"))
      '
      toml2json <languages/blood/config.toml | jq --exit-status '
        .name == "Blood" and .grammar == "blood" and (.path_suffixes | index("blood") != null)
      '
      diff -r --exclude=config.toml ${tree-sitter-blood}/queries languages/blood
      wasm-tools validate grammars/blood.wasm
      wasm-tools print grammars/blood.wasm | grep -F '(export "tree_sitter_blood" (func'

      test -s ${tree-sitter-blood}/parser
      test -s ${tree-sitter-blood}/queries/highlights.scm
      touch "$out"
    ''
