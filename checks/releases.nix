{
  self,
  lib,
  callPackage,
  pkgs,
  runCommand,
}: let
  inherit (pkgs.stdenv.hostPlatform) system;
  inherit (self.packages.${system}) blood;
  legacyPackages = self.legacyPackages.${system};
  inherit (legacyPackages) bloodReleases;
  overlay = pkgs.extend self.overlays.default;
  nonFlake = import ../default.nix {inherit pkgs;};

  drvPath = derivation: builtins.unsafeDiscardStringContext derivation.drvPath;
  refuses = derivation: !(builtins.tryEval (drvPath derivation)).success;

  hasSeed = release: release.seed != null && release.seed.hashes ? ${system};
  evaluate = release: {
    inherit (release) version;
    derivations =
      map drvPath ([release release.skill release.tests.packaging]
        ++ lib.optional (hasSeed release) release.tests.source);
  };
  evaluated = lib.mapAttrs (_: evaluate) bloodReleases;

  sameDerivations = expected: actual:
    lib.mapAttrs (_: drvPath) (builtins.intersectAttrs expected actual) == lib.mapAttrs (_: drvPath) expected;

  releaseAliases = removeAttrs legacyPackages ["bloodReleases"];
  flakePackages = self.packages.${system};
  nonFlakePackages = nonFlake // {default = nonFlake.blood;};
  overlayPackages = removeAttrs flakePackages ["default" "update"];
  pkgsWithUnrelatedNames = lib.fix (scope:
    pkgs
    // {
      callPackage = lib.callPackageWith scope;
      boundBlood = pkgs.hello;
      offlineDeps = pkgs.hello;
      pins = {};
      release = {version = "9.9.9";};
      version = "9.9.9";
    });
  unrelatedNonFlake = import ../default.nix {pkgs = pkgsWithUnrelatedNames;};
  unrelatedOverlay = self.overlays.default pkgsWithUnrelatedNames pkgs;

  project = {src = ../templates/app;};
  lockedProject = {
    src = ./fixtures/projects/lock-pin;
    blood = bloodReleases."0.0.21";
  };
  named = args:
    args
    // {
      pname = "app";
      version = "0.1.0";
    };
  builderDerivations = {
    buildBloodPackage,
    fetchBloodDeps,
    ...
  }:
    map drvPath [
      (buildBloodPackage (named project))
      (buildBloodPackage (named lockedProject))
      (fetchBloodDeps (named lockedProject))
      (fetchBloodDeps (named project // {depsHash = lib.fakeHash;}))
    ];
  projectDerivations = packages: {
    unbound = builderDerivations packages;
    bound = builderDerivations packages.blood;
    stdStore = builtins.unsafeDiscardStringContext packages.blood.stdStore;
  };
  shellDerivations = {
    mkDevShell,
    selectBlood,
    ...
  }:
    map drvPath [
      (selectBlood project)
      (selectBlood {
        toolchain = "0.0.19";
        allowOldToolchain = true;
      })
      (mkDevShell project)
      (mkDevShell lockedProject)
    ];
  flakeInterface = self.lib.${system} // {inherit blood;};
  sameProjectDerivations = packages: projectDerivations packages == projectDerivations flakeInterface;
  sameShellDerivations = packages: shellDerivations packages == shellDerivations flakeInterface;

  pins = lib.importJSON ../pkgs/releases.json;
  sourceCheckWithSeed = seed:
    callPackage ./source.nix {
      inherit blood;
      release = callPackage ../pkgs/release.nix {
        pins = pins // {releases.${blood.version} = pins.releases.${blood.version} // {inherit seed;};};
      };
    };
  seedArchiveMatchesPin = version: let
    release = callPackage ../pkgs/release.nix {inherit version;};
    pinnedSeed = bloodReleases.${release.seed.version};
  in
    !hasSeed release || !bloodReleases ? ${release.seed.version} || drvPath (release.seedArchive system) == drvPath pinnedSeed.unwrapped.src;

  previousReleases = lib.filter (version: lib.versionOlder version blood.version) (builtins.attrNames bloodReleases);
  latestPrevious = lib.take 1 (lib.sort (left: right: lib.versionOlder right left) previousReleases);
in
  assert lib.assertMsg (lib.all (version: evaluated.${version}.version == version) (builtins.attrNames evaluated)) "bloodReleases has a key that differs from its package's version";
  assert lib.assertMsg (evaluated.${blood.version} == evaluate blood) "packages.blood differs from its entry in bloodReleases";
  assert lib.assertMsg (evaluate legacyPackages.blood_0_0_19 == evaluated."0.0.19") "blood_0_0_19 differs from bloodReleases.\"0.0.19\"";
  assert lib.assertMsg (lib.mapAttrs (_: evaluate) overlay.bloodReleases == evaluated) "the overlay's bloodReleases differs from legacyPackages";
  assert lib.assertMsg (evaluate overlay.blood_0_0_19 == evaluated."0.0.19") "the overlay's blood_0_0_19 differs from legacyPackages";
  assert lib.assertMsg (lib.mapAttrs (_: evaluate) nonFlake.bloodReleases == evaluated) "default.nix's bloodReleases differs from legacyPackages";
  assert lib.assertMsg (sameDerivations flakePackages nonFlakePackages) "default.nix's packages differ from the flake's";
  assert lib.assertMsg (lib.all (sameDerivations releaseAliases) [nonFlake nonFlake.bloodByAttribute]) "default.nix's blood_<version> attributes differ from legacyPackages";
  assert lib.assertMsg (lib.all (sameDerivations overlayPackages) [unrelatedNonFlake unrelatedOverlay]) "an unrelated pkgs.boundBlood, pkgs.offlineDeps, pkgs.pins, pkgs.release or pkgs.version changes the packages";
  assert lib.assertMsg (sameProjectDerivations nonFlake && sameShellDerivations nonFlake) "default.nix's builders differ from the flake's";
  assert lib.assertMsg (sameProjectDerivations overlay) "the overlay's builders differ from the flake's";
  assert lib.assertMsg (lib.all sameProjectDerivations [unrelatedNonFlake unrelatedOverlay] && sameShellDerivations unrelatedNonFlake) "an unrelated pkgs.boundBlood or pkgs.offlineDeps changes the builders";
  assert lib.assertMsg (lib.all (release: hasSeed release || refuses release.tests.source) (builtins.attrValues bloodReleases)) "tests.source evaluates for a release that pins no seed for ${system}";
  assert lib.assertMsg (lib.all seedArchiveMatchesPin (builtins.attrNames bloodReleases)) "a seed's archive differs from the release that the seed names";
  assert lib.assertMsg (!refuses (sourceCheckWithSeed {
    version = "0.0.0";
    hashes.${system} = lib.fakeHash;
  })) "tests.source refuses a release that pins a seed for ${system}";
  assert lib.assertMsg (refuses (sourceCheckWithSeed null)) "tests.source evaluates for a release without a seed";
  assert lib.assertMsg (refuses (sourceCheckWithSeed {
    version = "0.0.0";
    hashes = {};
  })) "tests.source evaluates for a release whose seed lacks ${system}";
    runCommand "blood-releases-check" {} ''
      export HOME="$TMPDIR" BLOOD_OFFLINE=1
      ${lib.concatMapStrings (version: ''
          ${bloodReleases.${version}}/bin/blood --version | grep -F "blood ${version} "
        '')
        latestPrevious}
      touch "$out"
    ''
