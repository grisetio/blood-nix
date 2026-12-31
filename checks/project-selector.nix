{
  self,
  lib,
  pkgs,
  runCommand,
}: let
  inherit (pkgs.stdenv.hostPlatform) isLinux system;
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
    testDepsNeedCommit = expectRefusal (dependencies {lockFile = locks + "/symbolic-rev.lock";}).drvPath;
    testDepsNeedHttps = expectRefusal (dependencies {lockFile = locks + "/file-url.lock";}).drvPath;
    testDepsHashBeatsLock = expect true (lib.isString
      (dependencies {
        lockFile = locks + "/symbolic-rev.lock";
        depsHash = lib.fakeHash;
      }).drvPath);
    testDepsHashRefetchesForAnotherRelease = let
      fetchedBy = release:
        (dependencies {
          blood = bloodReleases.${release};
          depsHash = lib.fakeHash;
        }).outPath;
    in
      expect false (fetchedBy pinned == fetchedBy blood.version);
    testNoLockedDeps = expect null (buildBloodPackage (app ../templates/app)).bloodDeps;
    testCompilerWithoutLldEvaluates = let
      customBlood = removeAttrs blood ["lld"];
    in
      expect [true true] [
        (lib.isString (buildBloodPackage (app ../templates/app // {blood = customBlood;})).drvPath)
        (lib.isString (mkDevShell {blood = customBlood;}).drvPath)
      ];

    testShellSkill = expect "${bloodReleases.${pinned}.skill}" "${pinnedShell.BLOOD_NIX_SKILL}";
    testShellDefaultSkill = expect "${blood.skill}" "${(mkDevShell {}).BLOOD_NIX_SKILL}";
    testShellInputs = expect [true true] [
      (lib.elem pkgs.hello pinnedShell.nativeBuildInputs)
      (lib.elem (lib.getDev pkgs.zlib) pinnedShell.buildInputs)
    ];
    testShellPerf = expect (lib.optional isLinux (pkgs.perf or pkgs.linuxPackages.perf)) (lib.filter (input: lib.getName input == "perf-linux") (mkDevShell {}).nativeBuildInputs);
    testShellPerfOverride = expect isLinux (lib.elem pkgs.hello (mkDevShell.override {perf = pkgs.hello;} {}).nativeBuildInputs);
    testShellPerfFromOlderNixpkgs = expect isLinux (lib.elem pkgs.hello (olderNixpkgsMkDevShell {}).nativeBuildInputs);
    testShellForcesPerfOnlyOnLinux = expect isLinux (isRefused (mkDevShell.override {perf = throw "perf was evaluated";} {}).drvPath);
    testShellSeedsOnlyFetchableLocks = expect [null null null null null null null] (map (args: (shellFor args).bloodDeps) [
      {seedDeps = false;}
      {src = ../templates/app;}
      {
        src = null;
        lockFile = projects + "/lock-pin/package.lock";
      }
      {
        src = unbuildable;
        lockFile = projects + "/lock-pin/package.lock";
      }
      {toolchain = blood.version;}
      {lockFile = locks + "/symbolic-rev.lock";}
      {lockFile = locks + "/file-url.lock";}
    ]);
    testShellOpensWithUnreadableLock = expect [null null] (map (lockFile:
      (shellFor {
        inherit lockFile;
        toolchain = pinned;
      }).bloodDeps) [
      (locks + "/conflicted.lock")
      (unbuildable + "/package.lock")
    ]);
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
    testMixedSourcesLock = let
      thirdPartyCommit = "0123456789abcdef0123456789abcdef01234567";
      fromBlood = {
        url = officialUrl;
        ref = "refs/tags/v0.0.22";
        rev = "0d07ddcf89721ce27cff19f8a346029fc0f28937";
        commit = "0d07ddcf89721ce27cff19f8a346029fc0f28937";
        deps = [];
      };
      fromBranch = {
        url = "https://github.com/example/feed.git";
        ref = "refs/heads/main";
        rev = thirdPartyCommit;
        commit = thirdPartyCommit;
        hash = treeHash;
        deps = [];
      };
    in
      expect [
        (fromBlood
          // {
            name = "ansi";
            ref = "";
            path = "pkg/ansi";
            hash = "blake3:ca8979b581d13d5e4d6900207460d408e7194457461a60f725422cf2900d4e9d";
          })
        (fromBranch
          // {
            name = "feed";
            path = "";
            deps = ["feed.clock"];
          })
        (fromBranch
          // {
            name = "feed.clock";
            path = "pkg/clock";
          })
        (fromBlood
          // {
            name = "md";
            path = "pkg/md";
            hash = "blake3:6ef07239abec8ef0f61b3758f3237dd961d7af187ddbb21c6513c8d036ef195d";
            deps = ["ansi"];
          })
        (fromBlood
          // {
            name = "verify";
            path = "pkg/verify";
            hash = "blake3:dc40d281d9ab28f910596b38fd177a0c8042bfa2a74fbcf88ef51d1455dc1e67";
          })
      ]
      (readLock {lockFile = locks + "/mixed-sources.lock";}).deps;
    testMixedSourcesPin = expect "0.0.22" (versionFor {
      lockFile = locks + "/mixed-sources.lock";
      allowOldToolchain = true;
    });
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

  shellFor = args:
    mkDevShell ({
        inherit allowOldToolchain;
        src = projects + "/lock-pin";
      }
      // args);
  olderNixpkgsMkDevShell =
    lib.callPackageWith (removeAttrs pkgs ["perf"] // {linuxPackages.perf = pkgs.hello;}) ../pkgs/dev-shell.nix {inherit selectBlood;};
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
      ${lib.optionalString isLinux "perf --version | grep -F 'perf version '"}
      touch "$out"
    '';

  enterShell = name: project: shell: script:
    shell.overrideAttrs {
      name = "blood-dev-shell-${name}";
      buildPhase = ''
        export HOME="$TMPDIR/home" BLOOD_OFFLINE=1
        mkdir "$HOME"
        cp -r --no-preserve=mode ${project} project
        cd project
        enter() {
          eval "$shellHook"
        }
        (
          ${script}
        )
        touch "$out"
      '';
    };
  enterSeededShell = {
    name,
    project,
    shell,
    cache,
    locations ? [],
    extraScript ? "",
  }:
    enterShell name project shell ''
      umask 002
      enter
      grep -Fx 'ok: check' "$TMPDIR/checked-by-user-hook"
      blood test

      cache="$HOME/.cache/blood/${cache}"
      test -z "$(find "$HOME/.cache" -type l)"
      test -z "$(find "$cache" -mindepth 1 -type d ! -perm 755)"
      test -z "$(find "$cache" -mindepth 2 -type f -perm /222)"
      touch "$cache/probe"
      rm "$cache/probe"

      mkdir "$cache/added-by-user"
      tree="$(find "$cache" -name package.blood -printf '%h\n' | head -n 1)"
      rm -rf "$tree"
      enter
      test -d "$tree"
      test -d "$cache/added-by-user"
      rmdir "$cache/added-by-user"
      diff -r ${shell.bloodDeps} "$cache"

      for location in "HOME=$TMPDIR/another-home" "XDG_CACHE_HOME=$TMPDIR/xdg" "XDG_CACHE_HOME=relative" "BLOOD_CACHE_DIR=$TMPDIR/cache-root" "BLOOD_PKG_CACHE=$TMPDIR/own-cache" ${lib.escapeShellArgs locations}; do
        rm -rf .blood "$HOME/.cache"
        (
          export "$location"
          enter
          blood check
        )
      done
      test ! -e "relative/blood/${cache}"
      ${extraScript}
    '';
  checkFromUserHook = ''
    blood check >"$TMPDIR/checked-by-user-hook"
  '';
  seededShell = enterSeededShell {
    name = "seeded";
    project = projects + "/lock-pin";
    shell = shellFor {shellHook = checkFromUserHook;};
    cache = "pkgs";
    locations = ["HOME="];
  };
  defaultReleaseProject = pkgs.callPackage ./default-release.nix {inherit blood;};
  defaultReleaseShell = mkDevShell.override {offlineDeps = _: defaultReleaseProject.deps {allowRefusal = true;};} {
    src = projects + "/lock-pin";
    lockFile = locks + "/third-party.lock";
    toolchain = blood.version;
    shellHook = checkFromUserHook;
  };
  seededDefaultShell = enterSeededShell {
    name = "seeded-default";
    project = defaultReleaseProject.source;
    shell = defaultReleaseShell;
    cache = "v1/pkgs";
    locations = lib.optional isLinux "HOME=";
    extraScript = ''
      for bad in "BLOOD_CACHE_DIR=relative-override" "BLOOD_PKG_CACHE=relative-pkg-override"; do
        rm -rf "$HOME/.cache"
        (
          export "$bad"
          ! enter 2>"$TMPDIR/bad-override.log"
        )
        grep -F 'not a usable absolute cache path' "$TMPDIR/bad-override.log"
        test ! -e relative-override
        test ! -e relative-pkg-override
      done
    '';
  };
  seededDefaultFallbackShell = enterShell "seeded-default-fallback" defaultReleaseProject.source defaultReleaseShell ''
    mkdir -p "$HOME/.cache/blood"
    chmod 0775 "$HOME/.cache/blood"
    enter
    grep -Fx 'ok: check' "$TMPDIR/checked-by-user-hook"
    blood check
    test ! -e "$HOME/.cache/blood/v1"
    test -d "/tmp/blood-cache-$(id -u)/v1/pkgs"
  '';
  refusedShell = enterShell "refused" (projects + "/lock-pin") (shellFor {lockFile = locks + "/tampered-hash.lock";}) ''
    enter 2>log
    grep -F 'package hash mismatch before parse: md' log
    grep -F 'seedDeps = false' log
    blood --version
  '';
  homelessShell = enterShell "homeless" (projects + "/lock-pin") (shellFor {}) ''
    HOME=/dev/null
    enter 2>log
    grep -F 'Run `blood pkg fetch`' log
    blood --version
  '';

  manifestProjects = ["old-pin" "package-pin" "unpinned-workspace" "workspace-pin"];
  selectedFor = name:
    versionFor {
      src = projects + "/${name}";
      allowOldToolchain = true;
    };
in
  assert lib.assertMsg (failures == []) "project selector: ${lib.generators.toPretty {} failures}";
    runCommand "blood-project-selector-check" ({inherit homelessShell refusedShell seededDefaultShell seededShell shellCompiler;} // lib.optionalAttrs isLinux {inherit seededDefaultFallbackShell;}) ''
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

      mkdir -p seed/{installed,preexisting,racing} seeded
      touch seed/.git-{installed,preexisting,racing}
      ln -s absent seeded/preexisting
      ln -s absent seeded/.git-preexisting
      cp() {
        command cp "$@"
        ln -s absent seeded/racing
        ln -s absent seeded/.git-racing
      }
      export -f cp
      BLOOD_PKG_CACHE=seeded bash ${../pkgs/seed-package-cache.sh} seed /dev/null flat
      unset -f cp
      test -d seeded/installed
      test -f seeded/.git-installed
      for link in seeded/{,.git-}{preexisting,racing}; do
        test "$(readlink "$link")" = absent
      done
      touch "$out"
    ''
