self: {
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.programs.blood;
  inherit (pkgs.stdenv.hostPlatform) isLinux system;
in {
  options.programs.blood = {
    enable = lib.mkEnableOption "the Blood programming language";

    package = lib.mkOption {
      type = lib.types.package;
      default = self.packages.${system}.blood;
      defaultText = lib.literalExpression "blood-nix.packages.\${system}.blood";
      description = "Blood package to install.";
    };

    extraPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [];
      example = lib.literalExpression "[pkgs.wasmtime]";
      description = "Packages to install beside Blood.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages =
      [cfg.package]
      ++ lib.optionals isLinux [cfg.package.lld or self.packages.${system}.blood.lld]
      ++ cfg.extraPackages;
  };
}
