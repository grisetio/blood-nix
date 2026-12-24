{
  self,
  lib,
  pkgs,
  runCommand,
}: let
  inherit (pkgs.stdenv.hostPlatform) system;
  inherit (self.packages.${system}) blood;
  legacyPackages = self.legacyPackages.${system};
  inherit (legacyPackages) bloodReleases;
  overlay = pkgs.extend self.overlays.default;

  evaluate = release: {
    inherit (release) version;
    derivations = map (derivation: builtins.unsafeDiscardStringContext derivation.drvPath) [release release.skill release.tests.packaging];
  };
  evaluated = lib.mapAttrs (_: evaluate) bloodReleases;

  previousReleases = lib.filter (version: version != blood.version && lib.versionAtLeast version blood.oldestPin) (builtins.attrNames bloodReleases);
  latestPrevious = lib.take 1 (lib.sort (left: right: lib.versionOlder right left) previousReleases);
in
  assert lib.assertMsg (lib.all (version: evaluated.${version}.version == version) (builtins.attrNames evaluated)) "bloodReleases has a key that differs from its package's version";
  assert lib.assertMsg (evaluated.${blood.version} == evaluate blood) "packages.blood differs from its entry in bloodReleases";
  assert lib.assertMsg (evaluate legacyPackages.blood_0_0_19 == evaluated."0.0.19") "blood_0_0_19 differs from bloodReleases.\"0.0.19\"";
  assert lib.assertMsg (lib.mapAttrs (_: evaluate) overlay.bloodReleases == evaluated) "the overlay's bloodReleases differs from legacyPackages";
  assert lib.assertMsg (evaluate overlay.blood_0_0_19 == evaluated."0.0.19") "the overlay's blood_0_0_19 differs from legacyPackages";
    runCommand "blood-releases-check" {} ''
      export HOME="$TMPDIR" BLOOD_OFFLINE=1
      ${lib.concatMapStrings (version: ''
          ${bloodReleases.${version}}/bin/blood --version | grep -F "blood ${version} "
        '')
        latestPrevious}
      touch "$out"
    ''
