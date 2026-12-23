self: {
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.programs.blood;
  inherit (pkgs.stdenv.hostPlatform) isLinux system;

  skillDirectories = {
    claudeCode = ".claude/skills/blood";
    codex = ".codex/skills/blood";
    antigravity = ".gemini/antigravity/skills/blood";
    opencode = ".config/opencode/skills/blood";
  };
  selected = lib.filterAttrs (name: _: cfg.skill.targets.${name}) skillDirectories;
  skill = pkgs.callPackage ../pkgs/blood-skill/nix-managed.nix {blood = cfg.package;};
in {
  options.programs.blood = {
    enable = lib.mkEnableOption "the Blood programming language";

    package = lib.mkOption {
      type = lib.types.package;
      default = self.packages.${system}.blood;
      defaultText = lib.literalExpression "blood-nix.packages.\${system}.blood";
      description = "Blood package to install. The agent skill comes from this package too.";
    };

    skill = {
      enable = lib.mkEnableOption "the Blood agent skill";

      targets =
        lib.mapAttrs (_: directory:
          lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Whether to install the skill in `~/${directory}`.";
          })
        skillDirectories;
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.skill.enable -> selected != {};
        message = "programs.blood.skill.enable is set, but every programs.blood.skill.targets entry is false, so no skill would be installed.";
      }
    ];
    home = {
      packages = [cfg.package] ++ lib.optionals isLinux [pkgs.lld];
      file = lib.mkIf cfg.skill.enable (
        lib.mapAttrs' (_: directory: lib.nameValuePair directory {source = skill;}) selected
      );
    };
  };
}
