{
  lib,
  callPackage,
  pkgsCross,
  rustc,
  rustPlatform,
  wasm-tools,
  release ? callPackage ../release.nix {},
}: let
  extension = "${release.source}/editors/zed";
  grammar = callPackage ../tree-sitter-blood {
    inherit release;
    inherit (pkgsCross.wasi32) tree-sitter;
  };
in
  rustPlatform.buildRustPackage {
    pname = "blood-zed";
    inherit (release) version;
    src = ./adapter;
    cargoLock.lockFile = ./adapter/Cargo.lock;
    nativeBuildInputs = [rustc.llvmPackages.lld wasm-tools];

    buildPhase = ''
      runHook preBuild
      cargo build --frozen --release --target wasm32-unknown-unknown -j "$NIX_BUILD_CORES"
      wasm-tools component new target/wasm32-unknown-unknown/release/blood_zed.wasm -o extension.wasm
      runHook postBuild
    '';

    checkPhase = ''
      runHook preCheck
      wasm-tools validate extension.wasm
      wasm-tools objdump extension.wasm | grep -F 'zed:api-version'
      runHook postCheck
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p "$out/grammars"
      sed 's/^version = .*/version = "${release.version}"/' ${extension}/extension.toml >"$out/extension.toml"
      cat >>"$out/extension.toml" <<'EOF'

      [language_servers.blood]
      languages = ["Blood"]
      EOF
      cp extension.wasm "$out/"
      cp -r ${extension}/languages "$out/"
      cp ${grammar}/parser.wasm "$out/grammars/blood.wasm"
      runHook postInstall
    '';

    meta = {
      description = "Tree-sitter highlighting and language server support for the Blood programming language in Zed";
      homepage = "https://github.com/anomalyco/blood/tree/v${release.version}/editors/zed";
      license = lib.licenses.mit;
    };
  }
