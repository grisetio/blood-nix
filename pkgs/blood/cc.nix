{
  lib,
  clang,
  stdenvNoCC,
}: let
  inherit (stdenvNoCC.hostPlatform) isDarwin isLinux;
  libcHeaders = "${lib.getDev clang.libc}/include";
  dropFortifyWithoutOptimization = ''
    optimization=
    for param in "''${params[@]}"; do
      case "$param" in
        -O*) optimization="$param" ;;
      esac
    done
    if [[ "$optimization" == -O0 ]]; then
      extraAfter+=(-U_FORTIFY_SOURCE)
    fi
  '';
in
  clang.override (previous: {
    extraBuildCommands =
      previous.extraBuildCommands
      + ''
        mkdir "$out/lib"
        ln -s ${lib.getLib clang.cc}/lib/clang "$out/lib/clang"
      ''
      + lib.optionalString isLinux ''
        cp -rL --no-preserve=mode ${libcHeaders} "$out/include"
        substituteInPlace "$out/nix-support/libc-cflags" --replace-fail ${libcHeaders} "$out/include"
        printf %s ${lib.escapeShellArg dropFortifyWithoutOptimization} >>"$out/nix-support/add-local-cc-cflags-before.sh"
      ''
      + lib.optionalString isDarwin ''
        printf ' -Wno-overriding-option' >>"$out/nix-support/cc-cflags"
        sed -i '1i NIX_CC_WRAPPER_SUPPRESS_TARGET_WARNING=1' "$out/nix-support/add-local-cc-cflags-before.sh"
      '';
  })
