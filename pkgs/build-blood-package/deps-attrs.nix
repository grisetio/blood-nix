env: {
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;
  env =
    builtins.intersectAttrs {
      BLOOD_PKG_ALLOW_LOCAL = null;
      BLOOD_PKG_OFFICIAL_REPO = null;
      BLOOD_RELEASE_REPO = null;
      BLOOD_TOOLCHAIN_REPO = null;
    }
    env
    // {BLOOD_TOOLCHAIN = "local";};
}
