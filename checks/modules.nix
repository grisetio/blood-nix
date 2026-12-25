{
  self,
  lib,
  buildEnv,
  formats,
  hello,
  helix-unwrapped,
  linkFarm,
  lld,
  pkgs,
  runCommand,
  stdenv,
}: let
  inherit (stdenv.hostPlatform) isLinux system;
  inherit (self.packages.${system}) blood blood-nvim blood-vscode blood-zed tree-sitter-blood;
  toml = formats.toml {};
  pinnedHint = blood.override {updateHint = "ask the maintainer";};

  anything = lib.mkOption {type = lib.types.anything;};
  packageList = lib.mkOption {
    type = lib.types.listOf lib.types.package;
    default = [];
  };
  evaluate = module: options: settings:
    (lib.evalModules {
      modules = [
        module
        {
          inherit options;
          config = {
            _module.args = {inherit pkgs;};
            programs.blood = settings;
          };
        }
      ];
    })
    .config;

  evaluateSystem = module: settings:
    (evaluate module {environment.systemPackages = packageList;} settings).environment.systemPackages;
  files = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule {options.source = lib.mkOption {type = lib.types.path;};});
    default = {};
  };
  homeOptions = {
    assertions = anything // {default = [];};
    home = {
      packages = packageList;
      file = files;
    };
  };
  evaluateHome = evaluate self.homeManagerModules.default homeOptions;
  evaluateEditors = managed: let
    enable = lib.mkOption {
      type = lib.types.bool;
      default = managed;
    };
  in
    evaluate self.homeManagerModules.default (homeOptions
      // {
        programs = {
          neovim = {
            inherit enable;
            plugins = packageList;
          };
          vscode = {
            inherit enable;
            profiles = lib.mkOption {
              type = lib.types.attrsOf (lib.types.submodule {options.extensions = packageList;});
              default = {};
            };
          };
          zed-editor = {inherit enable;};
          helix = {
            inherit enable;
            languages = lib.mkOption {
              inherit (toml) type;
              default = {};
            };
          };
        };
        xdg.configFile = files;
        xdg.dataFile = files;
      });
  fileSources = lib.mapAttrs (_: file: file.source);
  editorOutputs = config: {
    inherit (config.programs.neovim) plugins;
    inherit (config.programs.vscode) profiles;
    inherit (config.programs.helix) languages;
    configFiles = fileSources config.xdg.configFile;
    dataFiles = fileSources config.xdg.dataFile;
    homeFiles = fileSources config.home.file;
  };
  noEditorOutputs = {
    plugins = [];
    profiles = {};
    languages = {};
    configFiles = {};
    dataFiles = {};
    homeFiles = {};
  };
  unmetAssertions = config: lib.filter (entry: !entry.assertion) config.assertions;

  linker = lib.optionals isLinux [blood.lld];
  skillPaths = [
    ".claude/skills/blood"
    ".codex/skills/blood"
    ".config/opencode/skills/blood"
    ".gemini/antigravity/skills/blood"
  ];
  onlyTargets = names:
    lib.genAttrs ["antigravity" "claudeCode" "codex" "opencode"] (name: lib.elem name names);

  home = evaluateHome {
    enable = true;
    skill.enable = true;
  };
  codexOnly = evaluateHome {
    enable = true;
    skill = {
      enable = true;
      targets = onlyTargets ["codex"];
    };
  };
  noTargets = evaluateHome {
    enable = true;
    skill = {
      enable = true;
      targets = onlyTargets [];
    };
  };
  withoutSkill = evaluateHome {
    enable = true;
    package = pinnedHint;
  };
  disabledHome = evaluateHome {
    extraPackages = [hello];
    skill.enable = true;
  };
  allEditors = {
    neovim.enable = true;
    vscode.enable = true;
    zed.enable = true;
    helix.enable = true;
  };
  withEditors = managed: editors:
    evaluateEditors managed {
      enable = true;
      inherit editors;
    };
  helixHome = withEditors true {helix.enable = true;};
  zedOutputs = package:
    noEditorOutputs
    // (
      if isLinux
      then {dataFiles."zed/extensions/installed/blood" = package;}
      else {homeFiles."Library/Application Support/Zed/extensions/installed/blood" = package;}
    );

  systemTests =
    lib.concatMapAttrs (name: module: {
      "${name} is off by default" = {
        expr = evaluateSystem module {};
        expected = [];
      };
      "${name} installs Blood and the linker" = {
        expr = evaluateSystem module {enable = true;};
        expected = [blood] ++ linker;
      };
      "${name} accepts another package and extra packages" = {
        expr = evaluateSystem module {
          enable = true;
          package = pinnedHint;
          extraPackages = [hello];
        };
        expected = [pinnedHint] ++ linker ++ [hello];
      };
      "${name} accepts a package without passthru.lld" = {
        expr = evaluateSystem module {
          enable = true;
          package = hello;
        };
        expected = [hello] ++ linker;
      };
    }) {
      nixos = self.nixosModules.default;
      darwin = self.darwinModules.default;
    };

  homeTests = {
    "home-manager is off by default" = {
      expr = {inherit (disabledHome.home) file packages;};
      expected = {
        file = {};
        packages = [];
      };
    };
    "home-manager installs Blood and the linker" = {
      expr = home.home.packages;
      expected = [blood] ++ linker;
    };
    "home-manager installs the skill for every agent by default" = {
      expr = builtins.attrNames home.home.file;
      expected = skillPaths;
    };
    "home-manager installs the skill for selected agents only" = {
      expr = builtins.attrNames codexOnly.home.file;
      expected = [".codex/skills/blood"];
    };
    "home-manager installs no skill unless asked" = {
      expr = {inherit (withoutSkill.home) file packages;};
      expected = {
        file = {};
        packages = [pinnedHint] ++ linker;
      };
    };
    "home-manager installs extra packages" = {
      expr =
        (evaluateHome {
          enable = true;
          extraPackages = [hello];
        }).home.packages;
      expected = [blood] ++ linker ++ [hello];
    };
    "home-manager accepts a package without passthru.lld" = {
      expr =
        (evaluateHome {
          enable = true;
          package = hello;
        }).home.packages;
      expected = [hello] ++ linker;
    };
    "home-manager leaves editors alone by default" = {
      expr = editorOutputs (withEditors true {});
      expected = noEditorOutputs;
    };
    "home-manager leaves editors alone while Blood is disabled" = {
      expr = editorOutputs (evaluateEditors true {editors = allEditors;});
      expected = noEditorOutputs;
    };
    "home-manager adds the Neovim plugin only" = {
      expr = editorOutputs (withEditors true {neovim.enable = true;});
      expected = noEditorOutputs // {plugins = [blood-nvim];};
    };
    "home-manager accepts another Neovim plugin package" = {
      expr = editorOutputs (withEditors true {
        neovim = {
          enable = true;
          package = hello;
        };
      });
      expected = noEditorOutputs // {plugins = [hello];};
    };
    "home-manager adds the VS Code extension to the default profile only" = {
      expr = editorOutputs (withEditors true {vscode.enable = true;});
      expected = noEditorOutputs // {profiles.default.extensions = [blood-vscode];};
    };
    "home-manager adds another VS Code extension package to the chosen profile" = {
      expr = editorOutputs (withEditors true {
        vscode = {
          enable = true;
          package = hello;
          profile = "work";
        };
      });
      expected = noEditorOutputs // {profiles.work.extensions = [hello];};
    };
    "home-manager installs the Zed extension only" = {
      expr = editorOutputs (withEditors true {zed.enable = true;});
      expected = zedOutputs blood-zed;
    };
    "home-manager accepts another Zed extension package" = {
      expr = editorOutputs (withEditors true {
        zed = {
          enable = true;
          package = hello;
        };
      });
      expected = zedOutputs hello;
    };
    "home-manager configures Helix only" = {
      expr = editorOutputs helixHome;
      expected =
        noEditorOutputs
        // {
          languages = {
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
          configFiles = {
            "helix/runtime/grammars/blood.so" = "${tree-sitter-blood}/parser";
            "helix/runtime/queries/blood" = "${tree-sitter-blood}/queries";
          };
        };
    };
    "home-manager rejects editors that it does not manage" = {
      expr = map (config: lib.length (unmetAssertions config)) [
        (withEditors true allEditors)
        (withEditors false {})
        (withEditors false allEditors)
        (evaluateHome {
          enable = true;
          editors = allEditors;
        })
      ];
      expected = [0 0 4 4];
    };
    "home-manager rejects a skill with no targets" = {
      expr = map (config: lib.length (unmetAssertions config)) [home codexOnly noTargets];
      expected = [0 0 1];
    };
  };

  failures = lib.runTests (
    lib.mapAttrs' (name: lib.nameValuePair "test ${name}") (
      systemTests
      // homeTests
    )
  );
  report = lib.concatMapStringsSep "\n" (failure: "${failure.name}: got ${lib.generators.toPretty {} failure.result}") failures;
  skill = home.home.file.".claude/skills/blood".source;
  profileWithOwnLinker = buildEnv {
    name = "blood-profile-with-own-linker";
    paths = home.home.packages ++ [lld];
  };
  helixConfig = linkFarm "blood-helix-config" (
    {"helix/languages.toml" = toml.generate "languages.toml" helixHome.programs.helix.languages;}
    // (editorOutputs helixHome).configFiles
  );
in
  assert lib.assertMsg (failures == []) report;
    runCommand "blood-modules-check" {nativeBuildInputs = [blood helix-unwrapped];} ''
      grep -Fq 'github:grisetio/blood-nix' ${skill}/SKILL.md
      grep -Fxq '## Nix' ${skill}/SKILL.md
      grep -Fxq '## Where to read next' ${skill}/SKILL.md
      test -s ${skill}/references/nix.md
      if grep -Eq 'install\.sh|releases/download|\.local/blood' ${skill}/SKILL.md; then
        echo "the skill still describes the upstream installer" >&2
        exit 1
      fi
      cp -r --no-preserve=mode ${skill} patched
      cp ${blood.rawSkill}/SKILL.md patched/SKILL.md
      rm patched/references/nix.md
      diff -r patched ${blood.rawSkill}

      test "$(readlink -f ${profileWithOwnLinker}/bin/ld.lld)" = "$(readlink -f ${lld}/bin/ld.lld)"

      export HOME="$TMPDIR/home" XDG_CONFIG_HOME=${helixConfig}
      mkdir -p "$HOME"
      test -s ${helixConfig}/helix/runtime/grammars/blood.so
      hx --health blood | sed 's/\x1b\[[0-9;]*m//g' >health
      cat health
      grep -Fxq '  ✓ blood: ${blood}/bin/blood' health
      grep -Fxq 'Tree-sitter parser: ✓' health
      grep -Fxq 'Highlight queries: ✓' health
      grep -Fxq 'Indent queries: ✓' health
      touch "$out"
    ''
