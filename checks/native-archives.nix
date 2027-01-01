{
  lib,
  callPackage,
  python3,
  runCommand,
  writeShellScriptBin,
}: let
  host = "https://example.com";
  archives = runCommand "blood-native-archives" {nativeBuildInputs = [python3];} ''
    python3 -I -B ${./native_archives.py} "$out"
  '';
in {
  inherit archives host;
  project = ./fixtures/native-archives;
  offlineDeps = args:
    callPackage ../pkgs/build-blood-package/offline-deps.nix {} (args
      // {
        fetchNativeArchive = {url, ...}: "${archives}${lib.removePrefix host url}";
      });
  curl = writeShellScriptBin "curl" ''
    while [ "$1" != -o ]; do
      shift
    done
    cp "${archives}''${4#${host}}" "$2"
  '';
}
