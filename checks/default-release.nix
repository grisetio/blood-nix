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

  source =
    runCommand "blood-default-release-source" {
      nativeBuildInputs = [b3sum blood git];
      inherit (blood) commitObject;
    } ''
      export HOME="$TMPDIR" BLOOD_PKG_CACHE="$TMPDIR/cache"
      { printf 'commit\0'; printf %s "$commitObject" | base64 -d; } >"$TMPDIR/commit"
      bash ${../pkgs/build-blood-package/git-mirror.sh} ${officialUrl} ${blood.commit} ${blood.source} "$TMPDIR/commit" ${tag}
      git --git-dir="$(echo "$BLOOD_PKG_CACHE"/git/*.git)" fsck --connectivity-only
      cp -r --no-preserve=mode ${./fixtures/projects/lock-pin} "$out"
      cd "$out"
      rm package.lock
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
      name = "default-release-blood-deps";
      src = source;
      dontFixup = true;
      compiler = blood;
      lock = {
        file = "package.lock";
        deps = [
          {
            name = "md";
            url = officialUrl;
            ref = tag;
            inherit (blood) commit;
          }
        ];
      };
    };
}
