{
  b3sum,
  blood,
  callPackage,
  git,
  lib,
  runCommand,
}: let
  inherit (import ../pkgs/lock.nix {inherit lib;}) officialUrl;
  offlineDeps = callPackage ../pkgs/build-blood-package/offline-deps.nix {};
  tag = "refs/tags/v${blood.version}";

  lockedProject = {
    pname,
    src,
    packages,
  }: let
    source =
      runCommand "blood-${pname}-source" {
        nativeBuildInputs = [b3sum blood git];
        inherit (blood) commitObject;
      } ''
        export HOME="$TMPDIR" BLOOD_PKG_CACHE="$TMPDIR/cache"
        { printf 'commit\0'; printf %s "$commitObject" | base64 -d; } >"$TMPDIR/commit"
        bash ${../pkgs/build-blood-package/git-mirror.sh} ${officialUrl} ${blood.commit} ${blood.source} "$TMPDIR/commit" ${tag}
        git --git-dir="$(echo "$BLOOD_PKG_CACHE"/git/*.git)" fsck --connectivity-only
        cp -r --no-preserve=mode ${src} "$out"
        cd "$out"
        rm -f package.lock
        blood pkg lock --offline
        rm -rf .blood
      '';
  in {
    inherit source;
    deps = {
      allowRefusal ? false,
    }:
      offlineDeps {
        inherit allowRefusal;
        name = "${pname}-blood-deps";
        src = source;
        dontFixup = true;
        compiler = blood;
        lock = {
          file = "package.lock";
          deps =
            map (package:
              package
              // {
                url = officialUrl;
                ref = tag;
                inherit (blood) commit;
              })
            packages;
        };
      };
  };
in {
  markdown = lockedProject {
    pname = "default-release";
    src = ./fixtures/projects/lock-pin;
    packages = [
      {
        name = "md";
        path = "pkg/md";
        allowFfi = false;
      }
    ];
  };
  awslc = lockedProject {
    pname = "awslc";
    src = ./fixtures/awslc;
    packages = [
      {
        name = "crypto.awslc";
        path = "pkg/crypto/awslc";
        allowFfi = true;
      }
      {
        name = "tls.awslc";
        path = "pkg/tls/awslc";
        allowFfi = true;
      }
    ];
  };
}
