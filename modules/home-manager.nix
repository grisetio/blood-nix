self: {
  config,
  lib,
  options,
  pkgs,
  ...
}: let
  cfg = config.programs.blood;
  inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux system;
  inherit (self.packages.${system}) tree-sitter-blood;

  skillDirectories = {
    claudeCode = ".claude/skills/blood";
    codex = ".codex/skills/blood";
    antigravity = ".gemini/antigravity/skills/blood";
    opencode = ".config/opencode/skills/blood";
  };
  selected = lib.filterAttrs (name: _: cfg.skill.targets.${name}) skillDirectories;
  skill = cfg.package.skill;

  editorProgram = name:
    if name == "zed"
    then "zed-editor"
    else name;
  editorConfigs = {
    neovim.programs.neovim.plugins = [cfg.editors.neovim.package];

    vscode.programs.vscode.profiles.${cfg.editors.vscode.profile}.extensions = [cfg.editors.vscode.package];

    zed = {
      xdg.dataFile = lib.mkIf isLinux {
        "zed/extensions/installed/blood".source = cfg.editors.zed.package;
      };
      home.file = lib.mkIf isDarwin {
        "Library/Application Support/Zed/extensions/installed/blood".source = cfg.editors.zed.package;
      };
    };

    helix = {
      programs.helix.languages = {
        language-server.blood = {
          command = "blood";
          args = ["lsp"];
        };
        language = [
          {
            name = "blood";
            scope = "source.blood";
            file-types = ["blood"];
            comment-token = "//";
            indent = {
              tab-width = 4;
              unit = "    ";
            };
            roots = ["workspace.blood" "package.blood"];
            language-servers = ["blood"];
          }
        ];
      };
      xdg.configFile = {
        "helix/runtime/grammars/blood.so".source = "${tree-sitter-blood}/parser";
        "helix/runtime/queries/blood".source = "${tree-sitter-blood}/queries";
      };
    };
  };
  supportedEditorConfigs = lib.filterAttrs (name: _: options.programs ? ${editorProgram name}) editorConfigs;
in {
  options.programs.blood = {
    enable = lib.mkEnableOption "the Blood programming language";

    package = lib.mkOption {
      type = lib.types.package;
      default = self.packages.${system}.blood;
      defaultText = lib.literalExpression "blood-nix.packages.\${system}.blood";
      description = "Blood package to install. The agent skill comes from this package too.";
    };

    extraPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [];
      example = lib.literalExpression "[pkgs.wasmtime]";
      description = "Packages to install beside Blood.";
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

    editors = {
      neovim = {
        enable = lib.mkEnableOption "Blood support in `programs.neovim`";

        package = lib.mkOption {
          type = lib.types.package;
          default = self.packages.${system}.blood-nvim;
          defaultText = lib.literalExpression "blood-nix.packages.\${system}.blood-nvim";
          description = "Neovim plugin to install.";
        };
      };

      vscode = {
        enable = lib.mkEnableOption "Blood support in `programs.vscode`";

        package = lib.mkOption {
          type = lib.types.package;
          default = self.packages.${system}.blood-vscode;
          defaultText = lib.literalExpression "blood-nix.packages.\${system}.blood-vscode";
          description = "VS Code extension to install.";
        };

        profile = lib.mkOption {
          type = lib.types.str;
          default = "default";
          description = "VS Code profile that gets the extension.";
        };
      };

      zed = {
        enable = lib.mkEnableOption "Blood support in `programs.zed-editor`";

        package = lib.mkOption {
          type = lib.types.package;
          default = self.packages.${system}.blood-zed;
          defaultText = lib.literalExpression "blood-nix.packages.\${system}.blood-zed";
          description = "Zed extension to install.";
        };
      };

      helix.enable = lib.mkEnableOption "Blood support in `programs.helix`";
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge (
    [
      {
        assertions =
          [
            {
              assertion = cfg.skill.enable -> selected != {};
              message = "programs.blood.skill.enable is set, but every programs.blood.skill.targets entry is false, so no skill would be installed.";
            }
          ]
          ++ map (name: {
            assertion = cfg.editors.${name}.enable -> config.programs.${editorProgram name}.enable or false;
            message = "programs.blood.editors.${name}.enable is set, but programs.${editorProgram name}.enable is not, so the editor would not load Blood support.";
          }) (builtins.attrNames editorConfigs);
        home = {
          packages = [cfg.package] ++ lib.optionals isLinux [cfg.package.lld or self.packages.${system}.blood.lld] ++ cfg.extraPackages;
          file = lib.mkIf cfg.skill.enable (
            lib.mapAttrs' (_: directory: lib.nameValuePair directory {source = skill;}) selected
          );
        };
      }
    ]
    ++ lib.mapAttrsToList (name: lib.mkIf cfg.editors.${name}.enable) supportedEditorConfigs
  ));
}
