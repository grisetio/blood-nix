{
  lib,
  b3sum,
  blood,
  bloodReleases,
  buildBloodPackage,
  callPackage,
  devShell,
  fetchBloodDeps,
  git,
  mkShell,
  python3,
  runCommand,
  stdenv,
  testers,
  wasmtime,
  writeShellScriptBin,
  zlib,
}: let
  inherit (import ../pkgs/lock.nix {inherit lib;}) readLock;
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
  runtimeHost = buildBloodPackage (app
    // {
      binName = "app-host";
      doCheck = false;
      extraBuildFlags = ["--export-rt"];
    });
  libraryAsProgram = testers.testBuildFailure (buildBloodPackage (app
    // {
      pname = "library-as-program";
      extraBuildFlags = ["--cdylib"];
    }));
  wasm = buildBloodPackage (app // {target = "wasm32";});
  wasmRuntimeHost = testers.testBuildFailure (buildBloodPackage (app
    // {
      pname = "wasm-runtime-host";
      target = "wasm32";
      extraBuildFlags = ["--export-rt"];
    }));
  windows = buildBloodPackage (app // {target = "windows-x86_64";});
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
  strictC = {
    pname = "strict-c";
    version = "0.1.0";
    src = ./fixtures/warnings-as-errors;
  };
  strict = buildBloodPackage strictC;
  strictDevelopment = buildBloodPackage (strictC // {release = false;});

  buildInShell = name: shell: src:
    shell.overrideAttrs {
      name = "blood-${name}";
      buildPhase = ''
        export HOME="$TMPDIR/home"
        mkdir -p "$HOME" "$out/bin"
        cp -r --no-preserve=mode ${src} source
        cd source
        blood test
        blood build --dev -o "$out/bin/dev"
        blood build -o "$out/bin/release"
      '';
    };
  plainShell = mkShell {
    packages = [blood];
    buildInputs = [zlib];
  };
  linkedInDevShell = buildInShell "linked-in-dev-shell" (devShell.overrideAttrs {buildInputs = [zlib];}) ./fixtures/ffi;
  linkedInPlainShell = buildInShell "linked-in-plain-shell" plainShell ./fixtures/ffi;
  strictInDevShell = buildInShell "strict-in-dev-shell" devShell ./fixtures/warnings-as-errors;
  strictInPlainShell = buildInShell "strict-in-plain-shell" plainShell ./fixtures/warnings-as-errors;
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

  commitDates = {
    GIT_AUTHOR_DATE = "2000-01-01T00:00:00Z";
    GIT_COMMITTER_DATE = "2000-01-01T00:00:00Z";
  };
  normalizeBareRepository = ''
    rm -rf "$out/hooks" "$out/info" "$out/description" "$out/branches"
    printf '[core]\n\trepositoryformatversion = 0\n\tfilemode = true\n\tbare = true\n' >"$out/config"'';
  gitFixture =
    runCommand "blood-git-fixture" {
      nativeBuildInputs = [git];
      outputHashMode = "recursive";
      outputHash = "sha256-Zmgi8gvjkruS58MTrKtaAhRzZpqn1vt4cMXofyfdn74=";
      env = commitDates;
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
      ${normalizeBareRepository}
    '';
  lockedGitApp = compiler:
    runCommand "blood-locked-git-app" {
      nativeBuildInputs = [compiler];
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
  lockedGitAppArgs = {
    compiler,
    depsHash,
  }: {
    pname = "locked-git-app";
    version = "0.1.0";
    src = lockedGitApp compiler;
    blood = compiler;
    inherit depsHash;
    env.BLOOD_PKG_ALLOW_LOCAL = "1";
  };
  unpinned = derivation:
    derivation.overrideAttrs {
      outputHash = null;
      outputHashAlgo = null;
      outputHashMode = null;
    };
  withAnyDepsHash = package: package.overrideAttrs (previous: {bloodDeps = unpinned previous.bloodDeps;});
  dependent = withAnyDepsHash (buildBloodPackage (lockedGitAppArgs {
    compiler = blood;
    depsHash = lib.fakeHash;
  }));
  hashedDependentArgs = lockedGitAppArgs {
    compiler = bloodReleases."0.0.22";
    depsHash = "sha256-cmkFpvwmBgY1kIAirbbEsKmzjbatauBAXOgThowIay0=";
  };
  hashedDependent = buildBloodPackage hashedDependentArgs;
  directFixedDeps = fetchBloodDeps hashedDependentArgs;
  boundFixedDeps = hashedDependentArgs.blood.fetchBloodDeps (removeAttrs hashedDependentArgs ["blood"]);

  missingFetchLock = testers.testBuildFailure (unpinned (fetchBloodDeps (app
    // {
      pname = "missing-fetch-lock";
      depsHash = lib.fakeHash;
    })));
  rewritingBlood =
    writeShellScriptBin "blood" ''
      echo rewritten >>package.lock
      exit 3
    ''
    // {inherit (blood) version;};
  rewrittenFetchLock = testers.testBuildFailure (unpinned (fetchBloodDeps {
    pname = "rewritten-fetch-lock";
    version = "0.1.0";
    src = officialProject;
    blood = rewritingBlood;
    depsHash = lib.fakeHash;
  }));

  officialRepository =
    runCommand "blood-official-repository" {
      nativeBuildInputs = [git];
      env = commitDates;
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
      ${normalizeBareRepository}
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
    withAnyDepsHash (buildBloodPackage {
      inherit pname buildInputs;
      version = "0.1.0";
      src = lockAgainstOfficial pname src;
      depsHash = lib.fakeHash;
      env.BLOOD_PKG_OFFICIAL_REPO = officialRepositoryUrl;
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
  unreadableLock = testers.testBuildFailure (buildBloodPackage {
    pname = "unreadable-lock";
    version = "0.1.0";
    src = lockedGitApp blood;
  });

  officialProject = ./fixtures/projects/lock-pin;
  lockedArgs = release: args:
    {
      version = "0.1.0";
      src = officialProject;
      allowOldToolchain = lib.versionOlder release blood.oldestPin;
    }
    // args;
  buildLocked = release: args: buildBloodPackage (lockedArgs release args);
  lockedOfficialArgs = lockedArgs "0.0.21" {pname = "locked-official";};
  lockedOfficial = buildBloodPackage lockedOfficialArgs;
  directOfflineDeps = fetchBloodDeps lockedOfficialArgs;
  boundOfflineDeps = bloodReleases."0.0.21".fetchBloodDeps (removeAttrs lockedOfficialArgs ["allowOldToolchain"]);
  redirectedOfficial = buildLocked "0.0.21" {
    pname = "redirected-official";
    env.BLOOD_PKG_OFFICIAL_REPO = "https://example.com/blood.git";
  };
  redirectedToolchain = buildLocked "0.0.21" {
    pname = "redirected-toolchain";
    env = {
      BLOOD_PKG_OFFICIAL_REPO = "";
      BLOOD_TOOLCHAIN_REPO = "example/blood";
    };
  };
  generatedSource = buildLocked "0.0.22" {
    pname = "generated-source";
    src = runCommand "blood-generated-source" {} ''cp -r ${officialProject} "$out"'';
    lockFile = ./fixtures/projects/package-and-lock-pins/package.lock;
  };
  tamperedHash =
    testers.testBuildFailure
    (buildLocked "0.0.21" {
      pname = "tampered-hash";
      lockFile = ./fixtures/locks/tampered-hash.lock;
    }).bloodDeps;

  makeOfflineDeps = callPackage ../pkgs/build-blood-package/offline-deps.nix;
  defaultReleaseProjects = callPackage ./default-release.nix {inherit blood;};
  buildForDefaultRelease = pname: {
    source,
    deps,
  }:
    (buildBloodPackage {
      inherit pname;
      version = "0.1.0";
      src = source;
    })
    .overrideAttrs {bloodDeps = deps {};};
  defaultRelease = buildForDefaultRelease "default-release" defaultReleaseProjects.markdown;
  awslc = buildForDefaultRelease "awslc" defaultReleaseProjects.awslc;

  nativeArchives = callPackage ./native-archives.nix {};
  nativeProject = {
    pname = "native-archives";
    version = "0.1.0";
    src = nativeArchives.project;
  };
  nativeDependent = buildBloodPackage.override {inherit (nativeArchives) offlineDeps;} (nativeProject // {entry = "app.main";});
  crossNativeArgs = nativeProject // {target = "aarch64-linux-android28";};
  crossNativeDeps = fetchBloodDeps.override {inherit (nativeArchives) offlineDeps;} crossNativeArgs;
  downloadingBlood =
    writeShellScriptBin "blood" ''
      PATH="${nativeArchives.curl}/bin:$PATH" exec ${lib.getExe blood} "$@"
    ''
    // {inherit (blood) version;};
  crossNativeReferenceCache = unpinned (fetchBloodDeps (crossNativeArgs
    // {
      blood = downloadingBlood;
      depsHash = lib.fakeHash;
      postPatch = "echo 'Lock { deps: [] }' >package.lock";
    }));
  refusedNativeArchive = name: sha256:
    testers.testBuildFailure (nativeArchives.offlineDeps {
      name = "refused-native-archive";
      dontUnpack = true;
      compiler = blood;
      target = "android-arm64";
      allowRefusal = true;
      localNativeArchives = [
        {
          inherit sha256;
          target = "android-arm64";
          url = "${nativeArchives.host}/${name}";
        }
      ];
    });
  changedArchive = refusedNativeArchive "flat.tar.gz" (lib.fixedWidthString 64 "0" "");
  unsafeArchive = refusedNativeArchive "unsafe/symlink.tar.gz" "b97bccd97195f5e80c1e3177788cc039e79134ff3a2d42b16679bb8d441c429a";

  gitPackages =
    runCommand "blood-git-packages" {
      nativeBuildInputs = [git];
      env = commitDates;
    } ''
      export HOME="$TMPDIR" GIT_DIR="$out"
      git config --global user.name fixture
      git config --global user.email fixture@invalid
      git init --quiet --bare --template= --initial-branch=main
      cp -r --no-preserve=mode ${./fixtures/git-deps/repository} work
      cd work
      export GIT_WORK_TREE="$PWD"
      printf 'one\r\ntwo\n' >mixed-line-endings.txt
      printf '$Id: expanded$\n' >keyword.txt
      echo ignored >ignored.log
      ln -s keyword.txt link
      install -m755 /dev/null script
      git add mixed-line-endings.txt keyword.txt ignored.log link script packages/greeting
      printf '* text=auto\nkeyword.txt ident\n' >.gitattributes
      echo '*.log' >.gitignore
      git add .gitattributes .gitignore
      git commit --quiet --message=greeting
      git tag --annotate --message=greeting v0.1.0
      git add packages/farewell
      git commit --quiet --message=farewell
    '';
  fetchGitSource = callPackage ../pkgs/build-blood-package/fetch-git-source.nix {};
  gitPackagesAt = revision:
    runCommand "blood-git-packages-tree" {nativeBuildInputs = [git];} ''
      cp -r --no-preserve=mode ${gitPackages} repository
      cd repository
      mkdir info "$out"
      echo '* -text -ident' >info/attributes
      git archive ${revision} | tar -x -C "$out"
    '';
  gitPackagesUrl = "file://${gitPackages}";
  fetchFromFixture = {
    commit,
    tags,
    ...
  }: {
    tree = gitPackagesAt commit;
    inherit (fetchGitSource {
      inherit commit tags;
      url = gitPackagesUrl;
    }) commitObject;
  };
  gitProject = ./fixtures/git-deps/project;
  buildGitDependent = pname: fetchGitSource:
    buildBloodPackage.override {offlineDeps = makeOfflineDeps {inherit fetchGitSource;};} {
      inherit pname;
      version = "0.1.0";
      src = gitProject;
      entry = "app.main";
    };
  gitDependent = buildGitDependent "git-dependent" fetchFromFixture;
  incompleteTree =
    testers.testBuildFailure
    (buildGitDependent "incomplete-tree" (source: fetchFromFixture source // {tree = gitPackagesAt "v0.1.0";})).bloodDeps;
  movedTag =
    testers.testBuildFailure
    (unpinned
      (fetchGitSource {
        url = gitPackagesUrl;
        commit = "0123456789abcdef0123456789abcdef01234567";
        tags = ["refs/tags/v0.1.0"];
      }).commitObject);

  localGitProject = runCommand "blood-local-git-project" {} ''
    cp -r --no-preserve=mode ${gitProject} "$out"
    substituteInPlace "$out/package.lock" "$out/app/package.blood" \
      --replace-fail https://example.com/packages.git ${gitPackagesUrl}
  '';
  gitReferenceCache = unpinned (fetchBloodDeps {
    pname = "git-reference-cache";
    version = "0.1.0";
    src = localGitProject;
    depsHash = lib.fakeHash;
    env.BLOOD_PKG_ALLOW_LOCAL = "1";
  });
  mirrorFixture = {
    commit,
    ref,
    ...
  }: let
    tags = lib.optional (ref != "") ref;
    source = fetchFromFixture {inherit commit tags;};
  in "bash ${../pkgs/build-blood-package/git-mirror.sh} ${lib.escapeShellArgs ([gitPackagesUrl commit source.tree source.commitObject] ++ tags)}";
  gitMirrorCache =
    runCommand "blood-git-mirror-cache" {
      nativeBuildInputs = [b3sum blood git];
      env.BLOOD_PKG_ALLOW_LOCAL = "1";
    } ''
      export HOME="$TMPDIR" BLOOD_PKG_CACHE="$out"
      mkdir -p "$out"
      cp -r --no-preserve=mode ${localGitProject} project
      cd project
      ${lib.concatMapStringsSep "\n" mirrorFixture (readLock {src = gitProject;}).deps}
      blood pkg fetch --offline
    '';
in
  assert lib.assertMsg (lib.hasSuffix "/bin/app.exe" (lib.getExe windows)) "lib.getExe of a Windows build differs from the program that it installs";
  assert lib.assertMsg (lib.all (deps: deps.drvPath == lockedOfficial.bloodDeps.drvPath) [directOfflineDeps boundOfflineDeps]) "fetchBloodDeps differs from buildBloodPackage for a lock that Nix reads";
  assert lib.assertMsg (lib.all (deps: deps.drvPath == hashedDependent.bloodDeps.drvPath) [directFixedDeps boundFixedDeps]) "fetchBloodDeps differs from buildBloodPackage for a depsHash";
  assert lib.assertMsg (fetchBloodDeps app == null && blood.fetchBloodDeps app == null && native.bloodDeps == null) "a project without locked packages has dependencies to fetch";
    runCommand "build-blood-package-check" {
      nativeBuildInputs = [python3 wasmtime];
    } ''
      export HOME="$TMPDIR"
      test "$(${lib.getExe native})" = "hello, app"
      test "$(${development}/bin/app-dev)" = "hello, app"
      test "$(${lib.getExe runtimeHost})" = "hello, app"
      test "$(${lib.getExe dependent})" = "hello, workspace"
      test "$(${lib.getExe hashedDependent})" = "hello, workspace"
      test "$(${lib.getExe officialDependent})" = "hello, workspace"
      test "$(${lib.getExe externalCSource})" = "$(python3 -I -c 'import resource; print(resource.getpagesize())')"
      test "$(${lib.getExe linked})" = "$((0xcbf43926))"
      ${lib.optionalString isLinux ''
        grep -Fq __blood_rt_tls ${lib.getExe runtimeHost}
        for program in ${linkedInDevShell}/bin/dev ${linkedInDevShell}/bin/release ${linkedInPlainShell}/bin/dev ${linkedInPlainShell}/bin/release; do
          test "$("$program")" = "$((0xcbf43926))"
        done
        for program in ${lib.getExe strict} ${lib.getExe strictDevelopment} ${strictInDevShell}/bin/dev ${strictInDevShell}/bin/release ${strictInPlainShell}/bin/dev ${strictInPlainShell}/bin/release; do
          test "$("$program")" = 42
        done
      ''}

      test "$(head -c 4 ${wasm}/lib/app.wasm | od -An -tx1 | tr -d ' ')" = 0061736d
      wasmtime compile ${wasm}/lib/app.wasm -o app.cwasm

      test "$(wasmtime run --invoke exports_add ${wasmLibrary}/lib/exports.wasm 2 40 2>/dev/null)" = 42
      python3 -I -c 'import ctypes, sys; sys.exit(ctypes.CDLL(sys.argv[1]).exports_add(2, 40) != 42)' \
        ${cdylib}/lib/libexports${sharedExtension}
      grep -Fq 'cannot combine with --cdylib' ${libraryAsProgram}/testBuildFailure.log
      grep -Fq 'cannot combine with --export-rt' ${wasmRuntimeHost}/testBuildFailure.log
      grep -Fq 'passed=0 failed=1' ${failingTest}/testBuildFailure.log
      grep -Fq 'lint[unused_local]' ${failingLint}/testBuildFailure.log
      grep -Fq 'Set lockFile = ./package.lock' ${unreadableLock}/testBuildFailure.log
      test ${lockedOfficial.blood.version} = 0.0.21
      test ${generatedSource.blood.version} = 0.0.22
      for app in ${lib.concatMapStringsSep " " lib.getExe [lockedOfficial redirectedOfficial redirectedToolchain generatedSource defaultRelease]}; do
        test "$("$app")" = '<h1 id="locked">Locked</h1>'
      done
      test "$(${lib.getExe gitDependent})" = "hello and goodbye 33"
      test "$(${lib.getExe awslc})" = "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843 sent over TLS"
      test "$(${lib.getExe nativeDependent})" = 42
      grep -Fq 'package hash mismatch before parse: md' ${tamperedHash}/testBuildFailure.log
      grep -Fq "the fetched files differ from the commit's tree" ${incompleteTree}/testBuildFailure.log
      grep -Fq 'package.lock says refs/tags/v0.1.0' ${movedTag}/testBuildFailure.log
      grep -Fq 'fetchBloodDeps: package.lock is missing' ${missingFetchLock}/testBuildFailure.log
      grep -Fq 'fetchBloodDeps: blood pkg fetch changed package.lock' ${rewrittenFetchLock}/testBuildFailure.log

      compare_caches() {
        python3 -I ${./compare-package-caches.py} "$1" "$2"
      }
      compare_caches ${gitReferenceCache} ${gitMirrorCache}
      compare_caches ${crossNativeReferenceCache} ${crossNativeDeps}
      test "$(ls -A ${crossNativeDeps}/native | wc -l)" = 3
      test "$(ls -A ${nativeDependent.bloodDeps}/native | wc -l)" = 2
      manifest="$(cd ${gitMirrorCache} && find . -name package.blood -printf '%P\n' -quit)"
      receipt="$(cd ${gitMirrorCache} && find . -maxdepth 1 -name '.git-*' -printf '%P\n' -quit)"
      reports_change() {
        expected="$1"
        shift
        rm -rf changed
        cp -r ${gitMirrorCache} changed
        chmod -R u+w changed
        "$@"
        if compare_caches ${gitReferenceCache} changed 2>differences || [ "$(cat differences)" != "$expected" ]; then
          echo "expected the cache comparison to report '$expected' after: $*" >&2
          cat differences >&2
          exit 1
        fi
      }
      reports_change "changed: $manifest" sed -i 's/version/Version/' "changed/$manifest"
      reports_change "changed: $manifest" chmod a+x "changed/$manifest"
      reports_change "missing: $receipt" rm "changed/$receipt"

      grep -Fq "the archive's SHA-256 is" ${changedArchive}/testBuildFailure.log
      grep -Fq 'is not a regular file or a directory' ${unsafeArchive}/testBuildFailure.log
      stage_archive() {
        name="''${1##*/}"
        python3 -I -B ${../pkgs/build-blood-package/stage_native_archive.py} "$1" "$(sha256sum "$1" | cut -d ' ' -f 1)" "''${name#*.}" "$2"
      }
      for archive in ${nativeArchives.archives}/{flat,wrapped}.{tar.gz,zip}; do
        stage_archive "$archive" "staged/''${archive##*/}"
      done
      for format in tar.gz zip; do
        diff -r --exclude=.archive-sha256 "staged/flat.$format"/* "staged/wrapped.$format"/*
      done
      test -z "$(find staged -mindepth 2 -type d ! -perm 755)"
      test -z "$(find staged -type f -name generate.sh ! -perm 755)"
      test -z "$(find staged -type f ! -name generate.sh ! -perm 644)"
      for refusal in ${nativeArchives.archives}/unsafe/*.refusal; do
        if stage_archive "''${refusal%.refusal}" refused 2>log || ! grep -Fqf "$refusal" log || [ -n "$(ls -A refused 2>/dev/null)" ]; then
          echo "expected the installer to refuse ''${refusal%.refusal}: $(cat "$refusal")" >&2
          cat log >&2
          exit 1
        fi
      done

      test "$(head -c 7 ${staticlib}/lib/libexports.a)" = '!<arch>'
      touch "$out"
    ''
