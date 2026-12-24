{
  self,
  lib,
  pkgs,
  runCommand,
}: let
  inherit (pkgs.stdenv.hostPlatform) system;
  inherit (self.legacyPackages.${system}) bloodReleases;
  inherit (self.lib.${system}) buildBloodPackage mkDevShell selectBlood;
  inherit (self.packages.${system}) blood;
  inherit (import ../pkgs/lock.nix {inherit lib;}) parseLock parseToolchain readLock;

  projects = ./fixtures/projects;
  locks = ./fixtures/locks;
  pinned = "0.0.21";
  belowFloor = "0.0.19";
  allowOldToolchain = lib.versionOlder pinned blood.oldestPin;
  officialUrl = "https://github.com/anomalyco/blood.git";
  treeHash = "blake3:7f83b1657ff1fc53b92dc18148a1d65dfc2d4b1fa3d677284addd200126d9069";
  commitOfPinned = "37743b769c9addf5c6ed0357caede6d6e8979992";

  unbuildable = runCommand "blood-unbuildable-source" {} "exit 1";
  app = src: {
    inherit src;
    pname = "app";
    version = "0.1.0";
  };

  versionFor = args: (selectBlood ({inherit allowOldToolchain;} // args)).version;
  versionForDefaults = args: (selectBlood args).version;
  isRefused = value: !(builtins.tryEval (builtins.deepSeq value value)).success;
  expect = expected: expr: {inherit expected expr;};
  expectRefusal = value: expect true (isRefused value);
  lockWith = entry:
    parseLock {
      file = "package.lock";
      text = "Lock { deps: [LockedDep { ${entry} }] }";
    };
  dependencies = args: (buildBloodPackage (app (projects + "/lock-pin") // {inherit allowOldToolchain;} // args)).bloodDeps;
  dependenciesOf = entry: args:
    dependencies ({lockFile = builtins.toFile "package.lock" ''Lock { deps: [LockedDep { name: "a", hash: "${treeHash}", ${entry} }] }'';} // args);
  symbolicRev = ''url: "https://example.com/a.git", rev: "v1"'';
  toolchainIn = text:
    parseToolchain {
      file = "package.blood";
      inherit text;
    };

  failures = lib.runTests {
    testPackagePin = expect pinned (versionFor {src = projects + "/package-pin";});
    testLockPin = expect pinned (versionFor {src = projects + "/lock-pin";});
    testLockFileWithoutSource = expect pinned (versionFor {lockFile = projects + "/lock-pin/package.lock";});
    testManifestBeatsLock = expect pinned (versionFor {src = projects + "/package-and-lock-pins";});
    testManifestBeatsLockFile = expect pinned (versionFor {
      src = projects + "/package-pin";
      lockFile = projects + "/package-and-lock-pins/package.lock";
    });
    testLockFileBeatsProjectLock = expect "0.0.22" (versionFor {
      src = projects + "/lock-pin";
      lockFile = projects + "/package-and-lock-pins/package.lock";
      allowOldToolchain = true;
    });
    testWorkspaceBeatsPackage = expect pinned (versionFor {src = projects + "/workspace-pin";});
    testUnpinnedWorkspaceHidesPackagePin = expect blood.version (versionFor {src = projects + "/unpinned-workspace";});
    testArgumentBeatsManifest = expect blood.version (versionFor {
      src = projects + "/package-pin";
      toolchain = blood.version;
    });
    testNoSource = expect blood.version (versionForDefaults {});
    testUnpinnedSource = expect blood.version (versionForDefaults {src = ../templates/app;});
    testThirdPartyLock = expect blood.version (versionForDefaults {lockFile = locks + "/third-party.lock";});
    testOfficialGitDepWithoutReleaseTag = expect blood.version (versionForDefaults {lockFile = locks + "/official-git.lock";});

    testFloorRefusesManifest = expectRefusal (versionForDefaults {src = projects + "/old-pin";});
    testFloorRefusesLock = expectRefusal (versionForDefaults {lockFile = locks + "/old-release.lock";});
    testFloorRefusesArgument = expectRefusal (versionForDefaults {toolchain = belowFloor;});
    testFloorOptInForManifest = expect belowFloor (versionFor {
      src = projects + "/old-pin";
      allowOldToolchain = true;
    });
    testFloorOptInForLock = expect belowFloor (versionFor {
      lockFile = locks + "/old-release.lock";
      allowOldToolchain = true;
    });
    testFloorOptInForArgument = expect belowFloor (versionFor {
      toolchain = belowFloor;
      allowOldToolchain = true;
    });

    testUnknownManifestVersion = expectRefusal (versionFor {src = projects + "/unknown-pin";});
    testUnknownArgument = expectRefusal (versionFor {toolchain = "99.0.0";});
    testUnknownLockedRelease = expectRefusal (versionFor {lockFile = locks + "/unknown-release.lock";});
    testMovedTag = expectRefusal (versionFor {lockFile = locks + "/moved-tag.lock";});
    testMixedReleases = expectRefusal (versionFor {
      lockFile = locks + "/mixed-releases.lock";
      allowOldToolchain = true;
    });
    testArgumentResolvesMixedReleases = expect blood.version (versionFor {
      lockFile = locks + "/mixed-releases.lock";
      toolchain = blood.version;
    });
    testRepeatedToolchain = expectRefusal (versionFor {src = projects + "/duplicate-pin";});

    testBuiltSource = expect blood.version (versionForDefaults {src = unbuildable;});
    testBuiltSubdirectory = expect blood.version (versionForDefaults {src = "${unbuildable}/app";});
    testBuiltSourceWithArgument = expect pinned (versionFor {
      src = unbuildable;
      toolchain = pinned;
    });
    testBuiltSourceWithLockFile = expect pinned (versionFor {
      src = unbuildable;
      lockFile = projects + "/lock-pin/package.lock";
    });
    testBuiltLockFile = expectRefusal (versionFor {lockFile = unbuildable + "/package.lock";});
    testBuiltSourceEvaluates = expect true (lib.isString (buildBloodPackage (app unbuildable)).drvPath);

    testCleanSource = expect pinned (versionFor {src = lib.cleanSource (projects + "/package-pin");});
    testFilesetSource = expect pinned (versionFor {
      src = lib.fileset.toSource {
        root = projects + "/package-pin";
        fileset = projects + "/package-pin/package.blood";
      };
    });
    testFilteredOutManifest = expect blood.version (versionFor {
      src = lib.cleanSourceWith {
        src = projects + "/package-pin";
        filter = path: _: baseNameOf path != "package.blood";
      };
    });

    testBuilder = expect pinned (buildBloodPackage (app (projects + "/package-pin") // {inherit allowOldToolchain;})).blood.version;
    testOverlayBuilder =
      expect pinned ((pkgs.extend self.overlays.default).buildBloodPackage (app (projects + "/package-pin") // {inherit allowOldToolchain;})).blood.version;
    testBuilderArgument = expect belowFloor (buildBloodPackage (app (projects + "/package-pin") // {blood = bloodReleases.${belowFloor};})).blood.version;
    testVersionedBuilderWithoutPin = expect pinned (bloodReleases.${pinned}.buildBloodPackage (app ../templates/app)).blood.version;
    testVersionedBuilderIgnoresPin = expect belowFloor (bloodReleases.${belowFloor}.buildBloodPackage (app (projects + "/package-pin"))).blood.version;
    testVersionedBuilderRefusesOtherToolchain =
      expectRefusal (bloodReleases.${pinned}.buildBloodPackage (app ../templates/app // {toolchain = blood.version;})).blood.version;

    testDepsIgnoreSourceEdits =
      expect (dependencies {}).drvPath
      (dependencies {
        src = lib.cleanSourceWith {
          src = projects + "/lock-pin";
          filter = path: _: baseNameOf path != "main.blood";
        };
      }).drvPath;
    testDepsSeePatchedSources = expect (toString (projects + "/lock-pin")) (toString (dependencies {postPatch = "true";}).src);
    testDepsNeedCommit = expectRefusal (dependenciesOf symbolicRev {}).drvPath;
    testDepsNeedHttps = expectRefusal (dependenciesOf ''url: "file:///a.git", commit: "${commitOfPinned}"'' {}).drvPath;
    testDepsHashBeatsLock = expect true (lib.isString (dependenciesOf symbolicRev {depsHash = lib.fakeHash;}).drvPath);
    testNoLockedDeps = expect null (buildBloodPackage (app ../templates/app)).bloodDeps;

    testShellSkill = expect "${bloodReleases.${pinned}.skill}" "${pinnedShell.BLOOD_NIX_SKILL}";
    testShellDefaultSkill = expect "${blood.skill}" "${(mkDevShell {}).BLOOD_NIX_SKILL}";
    testShellInputs = expect [true true] [
      (lib.elem pkgs.hello pinnedShell.nativeBuildInputs)
      (lib.elem (lib.getDev pkgs.zlib) pinnedShell.buildInputs)
    ];
    testShellArgument = expect belowFloor (mkDevShell {blood = bloodReleases.${belowFloor};}).blood.version;

    testLockedDeps =
      expect [
        {
          name = "ansi";
          url = officialUrl;
          ref = "";
          rev = commitOfPinned;
          commit = commitOfPinned;
          path = "pkg/ansi";
          hash = "blake3:ca8979b581d13d5e4d6900207460d408e7194457461a60f725422cf2900d4e9d";
          deps = [];
        }
        {
          name = "md";
          url = officialUrl;
          ref = "refs/tags/v0.0.21";
          rev = commitOfPinned;
          commit = commitOfPinned;
          path = "pkg/md";
          hash = "blake3:8000551fb7a145b8640c3f539965e361a46f0052671ce5c550277136af6657dd";
          deps = ["ansi"];
        }
      ]
      (readLock {src = projects + "/lock-pin";}).deps;
    testHandEditedLock =
      expect [
        {
          name = ''quote"back\slash $HOME A😀'';
          url = "";
          ref = "";
          rev = "v1";
          commit = "";
          path = "";
          hash = treeHash;
          deps = [];
        }
        {
          name = ''raw"name'';
          url = "https://example.com/a//b";
          ref = "";
          rev = "0123456789abcdef0123456789abcdef01234567";
          commit = "0123456789abcdef0123456789abcdef01234567";
          path = "";
          hash = treeHash;
          deps = ["a" "b"];
        }
      ]
      (readLock {lockFile = locks + "/hand-edited.lock";}).deps;
    testNoLock = expect null (readLock {src = projects + "/package-pin";});
    testLockAccepted = expect ["v1"] (map (dep: dep.rev) (lockWith ''name: "a", rev: "v1", hash: "${treeHash}"''));
    testLockNeedsHash = expectRefusal (lockWith ''name: "a", rev: "v1"'');
    testLockNeedsRev = expectRefusal (lockWith ''name: "a", hash: "${treeHash}"'');
    testLockRefusesShortCommit = expectRefusal (lockWith ''name: "a", commit: "abc", hash: "${treeHash}"'');
    testLockRefusesEscapingPath = expectRefusal (lockWith ''name: "a", rev: "v1", path: "../a", hash: "${treeHash}"'');
    testLockRefusesInterpolation = expectRefusal (lockWith ''name: "a$b", rev: "v1", hash: "${treeHash}"'');
    testLockRefusesMissingSeparator = expectRefusal (lockWith ''name: "a" rev: "v1", hash: "${treeHash}"'');
    testLockRefusesConflictMarkers = expectRefusal (lockWith "\n<<<<<<< HEAD\nname: \"a\", rev: \"v1\", hash: \"${treeHash}\"");
    testLockRefusesRepeatedName = expectRefusal (lockWith ''name: "a", rev: "v1", hash: "${treeHash}" }, LockedDep { name: "a", rev: "v2", hash: "${treeHash}"'');
    testLockRefusesTruncation = expectRefusal (parseLock {
      file = "package.lock";
      text = "Lock { deps: [";
    });
    testNestedToolchain = expect null (toolchainIn ''Package { name: "a", deps: [Dep { name: "b", toolchain: "0.0.21" }] }'');
    testToolchainInString = expect null (toolchainIn ''Package { name: "toolchain: \"0.0.21\"" }'');
    testToolchainWithPrefix = expectRefusal (toolchainIn ''Package { toolchain: "v0.0.21" }'');
    testToolchainInSourceFile = expect null (toolchainIn "namespace app\n\npub fn toolchain() {}\n");
    testShebangManifest = expect pinned (toolchainIn "#!/usr/bin/env blood\nPackage { toolchain: \"${pinned}\" }\n");
    testEscapedIdentifierManifest = expect pinned (toolchainIn ''r#Package { r#toolchain: "${pinned}" }'');
    testEscapedDuplicateField = expectRefusal (toolchainIn ''Package { toolchain: "${pinned}", r#toolchain: "${blood.version}" }'');
  };

  pinnedShell = mkDevShell {
    inherit allowOldToolchain;
    src = projects + "/package-pin";
    packages = [pkgs.hello];
    buildInputs = [pkgs.zlib];
  };
  pinnedProgram = buildBloodPackage (app (projects + "/package-pin")
    // {
      inherit allowOldToolchain;
      postInstall = ''blood --version >"$out/compiler"'';
    });
  shellCompiler =
    runCommand "blood-dev-shell-compiler" {
      inherit (pinnedShell) BLOOD_NIX_SKILL nativeBuildInputs;
    } ''
      export HOME="$TMPDIR"
      blood --version | grep -F "blood ${pinned} "
      test "$(cat "$BLOOD_NIX_SKILL/.version")" = ${pinned}
      touch "$out"
    '';

  manifestProjects = ["old-pin" "package-pin" "unpinned-workspace" "workspace-pin"];
  selectedFor = name:
    versionFor {
      src = projects + "/${name}";
      allowOldToolchain = true;
    };
in
  assert lib.assertMsg (failures == []) "project selector: ${lib.generators.toPretty {} failures}";
    runCommand "blood-project-selector-check" {inherit shellCompiler;} ''
      export HOME="$TMPDIR/home" BLOOD_OFFLINE=1
      mkdir "$HOME"
      test "$(${lib.getExe pinnedProgram})" = "hello, app"
      grep -F "blood ${pinned} " ${pinnedProgram}/compiler

      cp -r --no-preserve=mode ${projects} projects
      upstream_version() {
        (cd "projects/$1" && ${blood.unwrapped}/libexec/blood/blood check 2>&1 || true) >log
        sed -nE 's/^blood: (toolchain|.* pins Blood) ([0-9.]+[0-9])( is not installed|, which is older).*/\2/p' log
      }
      agrees_with_upstream() {
        version=$(upstream_version "$1")
        if [ "''${version:-${blood.version}}" != "$2" ]; then
          echo "$1: Blood chooses ''${version:-${blood.version}}, but blood-nix chooses $2" >&2
          cat log >&2
          exit 1
        fi
      }
      ${lib.concatMapStringsSep "\n" (name: "agrees_with_upstream ${name} ${selectedFor name}") manifestProjects}

      (cd projects/lock-pin && ${blood}/bin/blood check 2>&1 || true) | grep -F "expected refs/tags/v${blood.version}"
      status=0
      (cd projects/lock-pin && ${bloodReleases.${selectedFor "lock-pin"}}/bin/blood check) >log 2>&1 || status=$?
      if [ "$status" -ne 1 ] || ! grep -F "missing or invalid package provenance receipt for ansi" log || grep -F "the ref pin" log; then
        echo "lock-pin: expected the selected Blood to accept the ref pin and stop at the missing offline cache receipt (status $status)" >&2
        cat log >&2
        exit 1
      fi
      touch "$out"
    ''
