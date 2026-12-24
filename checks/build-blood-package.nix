{
  lib,
  blood,
  devShell,
  git,
  python3,
  runCommand,
  stdenv,
  testers,
  wasmtime,
  zlib,
}: let
  inherit (blood) buildBloodPackage;
  inherit (stdenv.hostPlatform) isLinux;
  sharedExtension = stdenv.hostPlatform.extensions.sharedLibrary;

  app = {
    pname = "app";
    version = "0.1.0";
    src = ../templates/app;
  };
  exports = {
    pname = "exports";
    version = "0.1.0";
    src = ./fixtures/exports;
    entry = "exports";
  };

  native = buildBloodPackage (app // {doLint = true;});
  development = buildBloodPackage (app
    // {
      binName = "app-dev";
      release = false;
      doCheck = false;
    });
  wasm = buildBloodPackage (app // {target = "wasm32";});
  cdylib = buildBloodPackage (exports // {emit = "cdylib";});
  staticlib = buildBloodPackage (exports // {emit = "staticlib";});
  wasmLibrary = buildBloodPackage (exports
    // {
      emit = "cdylib";
      target = "wasm32-unknown-unknown";
    });
  linked = buildBloodPackage {
    pname = "checksum";
    version = "0.1.0";
    src = ./fixtures/ffi;
    buildInputs = [zlib];
  };
  linkedInDevShell =
    runCommand "blood-linked-in-dev-shell" {
      inherit (devShell) nativeBuildInputs;
      buildInputs = [zlib];
    } ''
      export HOME="$TMPDIR/home"
      mkdir -p "$HOME"
      cp -r --no-preserve=mode ${./fixtures/ffi} source
      cd source
      blood test
      blood build -o "$out"
    '';
  failingTest = testers.testBuildFailure (buildBloodPackage (app
    // {
      pname = "failing-test";
      postPatch = ''
        substituteInPlace main_tests.blood --replace-fail 'hello, blood' 'goodbye, blood'
      '';
    }));
  failingLint = testers.testBuildFailure (buildBloodPackage (app
    // {
      pname = "failing-lint";
      doCheck = false;
      doLint = true;
      postPatch = ''
        substituteInPlace main.blood --replace-fail '"hello, $name\n"' 'let unused = name.len()
            "hello, $name\n"'
      '';
    }));

  gitFixture =
    runCommand "blood-git-fixture" {
      nativeBuildInputs = [git];
      outputHashMode = "recursive";
      outputHash = "sha256-Zmgi8gvjkruS58MTrKtaAhRzZpqn1vt4cMXofyfdn74=";
      env = {
        GIT_AUTHOR_DATE = "2000-01-01T00:00:00Z";
        GIT_COMMITTER_DATE = "2000-01-01T00:00:00Z";
      };
    } ''
      export HOME="$TMPDIR"
      mkdir -p "$TMPDIR/work"
      cp ${../templates/lib}/package.blood ${../templates/lib}/lib.blood "$TMPDIR/work/"
      cd "$TMPDIR/work"
      git init --quiet --initial-branch=main
      git add package.blood lib.blood
      git -c user.name=fixture -c user.email=fixture@invalid commit --quiet --message=fixture
      git tag v0.1.0
      git clone --quiet --bare "$TMPDIR/work" "$out"
      rm -rf "$out/hooks" "$out/info" "$out/description" "$out/branches"
      printf '[core]\n\trepositoryformatversion = 0\n\tfilemode = true\n\tbare = true\n' >"$out/config"
    '';
  lockedGitApp =
    runCommand "blood-locked-git-app" {
      nativeBuildInputs = [blood];
      env.BLOOD_PKG_ALLOW_LOCAL = "1";
    } ''
      export HOME="$TMPDIR"
      cp -r --no-preserve=mode ${../templates/workspace/app} "$out"
      cd "$out"
      substituteInPlace package.blood \
        --replace-fail 'name: "greeting"' 'name: "greeting", source: .Git { url: "file://${gitFixture}", tag: "v0.1.0" }'
      BLOOD_PKG_CACHE="$TMPDIR/cache" blood pkg lock
      rm -rf .blood
    '';
  dependent = buildBloodPackage {
    pname = "locked-git-app";
    version = "0.1.0";
    src = lockedGitApp;
    depsHash = "sha256-cmkFpvwmBgY1kIAirbbEsKmzjbatauBAXOgThowIay0=";
    env.BLOOD_PKG_ALLOW_LOCAL = "1";
  };

  officialRepository =
    runCommand "blood-official-repository" {
      nativeBuildInputs = [git];
      env = {
        GIT_AUTHOR_DATE = "2000-01-01T00:00:00Z";
        GIT_COMMITTER_DATE = "2000-01-01T00:00:00Z";
      };
    } ''
      export HOME="$TMPDIR"
      mkdir -p "$TMPDIR/work/pkg/greeting"
      cp -r --no-preserve=mode ${./fixtures/host-info/lib} "$TMPDIR/work/pkg/host_info"
      cp ${../templates/lib}/package.blood ${../templates/lib}/lib.blood "$TMPDIR/work/pkg/greeting/"
      echo 'Workspace { members: ["pkg/*"] }' >"$TMPDIR/work/workspace.blood"
      cd "$TMPDIR/work"
      git init --quiet --initial-branch=main
      git add .
      git -c user.name=fixture -c user.email=fixture@invalid commit --quiet --message=fixture
      git tag v${blood.version}
      git clone --quiet --bare "$TMPDIR/work" "$out"
      rm -rf "$out/hooks" "$out/info" "$out/description" "$out/branches"
      printf '[core]\n\trepositoryformatversion = 0\n\tfilemode = true\n\tbare = true\n' >"$out/config"
    '';
  officialRepositoryUrl = "file://${officialRepository}";
  lockAgainstOfficial = pname: src:
    runCommand "blood-${pname}-source" {
      nativeBuildInputs = [blood];
      BLOOD_PKG_OFFICIAL_REPO = officialRepositoryUrl;
    } ''
      export HOME="$TMPDIR"
      cp -r --no-preserve=mode ${src} "$out"
      cd "$out"
      substituteInPlace package.blood --replace-fail 'Dep {' 'Dep { source: .Blood,'
      BLOOD_PKG_CACHE="$TMPDIR/cache" blood pkg lock
      rm -rf .blood
    '';
  buildAgainstOfficial = {
    pname,
    src,
    buildInputs ? [],
  }:
    (buildBloodPackage {
      inherit pname buildInputs;
      version = "0.1.0";
      src = lockAgainstOfficial pname src;
      depsHash = lib.fakeHash;
      env.BLOOD_PKG_OFFICIAL_REPO = officialRepositoryUrl;
    })
    .overrideAttrs (previous: {
      bloodDeps = previous.bloodDeps.overrideAttrs (_: {
        outputHash = null;
        outputHashAlgo = null;
        outputHashMode = null;
      });
    });
  officialDependent = buildAgainstOfficial {
    pname = "locked-official-app";
    src = ../templates/workspace/app;
  };
  externalCSource = buildAgainstOfficial {
    pname = "host-info-app";
    src = ./fixtures/host-info/app;
    buildInputs = [zlib];
  };
  missingDepsHash = testers.testBuildFailure (buildBloodPackage {
    pname = "missing-deps-hash";
    version = "0.1.0";
    src = lockedGitApp;
  });
in
  runCommand "build-blood-package-check" {
    nativeBuildInputs = [python3 wasmtime];
  } ''
    export HOME="$TMPDIR"
    test "$(${lib.getExe native})" = "hello, app"
    test "$(${development}/bin/app-dev)" = "hello, app"
    test "$(${lib.getExe dependent})" = "hello, workspace"
    test "$(${lib.getExe officialDependent})" = "hello, workspace"
    test "$(${lib.getExe externalCSource})" = "$(python3 -I -c 'import resource; print(resource.getpagesize())')"
    test "$(${lib.getExe linked})" = "$((0xcbf43926))"
    ${lib.optionalString isLinux ''test "$(${linkedInDevShell})" = "$((0xcbf43926))"''}

    test "$(head -c 4 ${wasm}/lib/app.wasm | od -An -tx1 | tr -d ' ')" = 0061736d
    wasmtime compile ${wasm}/lib/app.wasm -o app.cwasm

    test "$(wasmtime run --invoke exports_add ${wasmLibrary}/lib/exports.wasm 2 40 2>/dev/null)" = 42
    python3 -I -c 'import ctypes, sys; sys.exit(ctypes.CDLL(sys.argv[1]).exports_add(2, 40) != 42)' \
      ${cdylib}/lib/libexports${sharedExtension}
    grep -Fq 'passed=0 failed=1' ${failingTest}/testBuildFailure.log
    grep -Fq 'lint[unused_local]' ${failingLint}/testBuildFailure.log
    grep -Fq 'Set depsHash = lib.fakeHash' ${missingDepsHash}/testBuildFailure.log
    test "$(head -c 7 ${staticlib}/lib/libexports.a)" = '!<arch>'
    touch "$out"
  ''
