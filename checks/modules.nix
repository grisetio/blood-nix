{
  self,
  lib,
  hello,
  lld,
  pkgs,
  runCommand,
  stdenv,
}: let
  inherit (stdenv.hostPlatform) isLinux system;
  inherit (self.packages.${system}) blood;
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
  evaluateHome = evaluate self.homeManagerModules.default {
    assertions = anything // {default = [];};
    home = {
      packages = packageList;
      file = lib.mkOption {
        type = lib.types.attrsOf (lib.types.submodule {options.source = lib.mkOption {type = lib.types.path;};});
        default = {};
      };
    };
  };
  unmetAssertions = config: lib.filter (entry: !entry.assertion) config.assertions;

  linker = lib.optionals isLinux [lld];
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
  disabledHome = evaluateHome {skill.enable = true;};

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
in
  assert lib.assertMsg (failures == []) report;
    runCommand "blood-modules-check" {} ''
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
      touch "$out"
    ''
