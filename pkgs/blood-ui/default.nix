{
  lib,
  callPackage,
  fontconfig,
  freetype,
  harfbuzz,
  libxcb,
  libxkbcommon,
  stdenvNoCC,
  vulkan-loader,
  wayland,
  wgpu-native,
  release ? callPackage ../release.nix {},
}: let
  inherit (stdenvNoCC.hostPlatform) isLinux;
  wgpuMajor = "29";
  wgpu =
    if lib.versions.major wgpu-native.version == wgpuMajor
    then wgpu-native
    else throw "blood-ui needs wgpu-native ${wgpuMajor}, but this nixpkgs has ${wgpu-native.version}; pass one with blood-ui.override {wgpu-native = ...;}";

  linuxHost = {
    propagatedBuildInputs = [fontconfig freetype harfbuzz libxcb libxkbcommon wayland];
    setupHook = ./setup-hook.sh;
    env = {
      freetype = lib.getDev freetype;
      harfbuzz = lib.getDev harfbuzz;
    };
    installPhase = ''
      runHook preInstall
      install -Dm755 ${lib.getLib wgpu}/lib/libwgpu_native.so "$out/lib/libwgpu_native.so"
      mkdir -p "$dev"
      ln -s ${lib.getDev wgpu}/include "$dev/include"
      runHook postInstall
    '';
    postFixup = ''
      patchelf --add-rpath ${lib.getLib vulkan-loader}/lib "$out/lib/libwgpu_native.so"
    '';
  };

  macosHost.installPhase = ''
    runHook preInstall
    mkdir -p "$out" "$dev"
    runHook postInstall
  '';
in
  stdenvNoCC.mkDerivation ({
      pname = "blood-ui";
      inherit (wgpu-native) version;
      outputs = ["out" "dev"];

      strictDeps = true;
      dontUnpack = true;
      dontBuild = true;

      meta = {
        description = "Native libraries for programs that use Blood's ui package";
        homepage = "https://github.com/anomalyco/blood/tree/v${release.version}/pkg/ui";
        inherit (wgpu-native.meta) license;
        platforms = release.systems;
      };
    }
    // (
      if isLinux
      then linuxHost
      else macosHost
    ))
