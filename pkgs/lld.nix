{
  lib,
  lld,
  stdenvNoCC,
  symlinkJoin,
  wrapBintoolsWith,
}:
symlinkJoin {
  name = "blood-lld-${lld.version}";
  paths = [lld];
  postBuild = lib.optionalString stdenvNoCC.hostPlatform.isLinux ''
    ln -sf ${wrapBintoolsWith {bintools = lld;}}/bin/ld.lld "$out/bin/ld.lld"
  '';
  meta = {
    inherit (lld.meta) license platforms;
    description = "LLD that records a runtime search path for each Nix library it links";
  };
}
