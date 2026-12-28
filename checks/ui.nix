{
  lib,
  blood,
  blood-ui,
  buildBloodPackage,
  dejavu_fonts,
  makeFontsConf,
  mesa,
  mkDevShell,
  python3,
  runCommand,
  stdenv,
  testers,
  wgpu-native,
}: let
  inherit (stdenv.hostPlatform) isLinux;

  vendoredUi = runCommand "blood-vendored-ui" {} ''
    ${python3}/bin/python3 -I -B ${./ui_workspace.py} stage \
      --blood ${lib.getExe blood} \
      --source ${blood.source} \
      --out "$out" \
      ui.examples
  '';

  buildSmoke = args:
    buildBloodPackage ({
        pname = "ui-smoke";
        inherit (blood) version;
        src = vendoredUi;
        entry = "ui.smoke.main";
        doCheck = false;
      }
      // args);
  packaged = buildSmoke {buildInputs = [blood-ui];};
  missingLibraries = testers.testBuildFailure (buildSmoke {
    buildInputs = [(blood-ui.overrideAttrs {propagatedBuildInputs = [];})];
  });

  addedToDevShellLater = (mkDevShell {buildInputs = [blood-ui];}).overrideAttrs {
    buildPhase = ''
      export HOME="$TMPDIR/home"
      cp -r --no-preserve=mode ${vendoredUi} checkout
      cd checkout
      mkdir "$HOME" "$out"
      env --unset=INCLUDE --unset=NIX_CFLAGS_COMPILE --unset=NIX_LDFLAGS \
        blood build ui.smoke.main -o "$out/without-blood-ui"
      blood build ui.smoke.main -o "$out/with-blood-ui"
    '';
  };
  misplaced = testers.testBuildFailure (mkDevShell {packages = [blood-ui];});

  withWgpuNative = version:
    builtins.tryEval (blood-ui.override {wgpu-native = wgpu-native // {inherit version;};}).drvPath;

  offscreen = lib.concatStringsSep " " [
    "env -i"
    ''HOME="$TMPDIR"''
    "FONTCONFIG_FILE=${makeFontsConf {fontDirectories = [dejavu_fonts];}}"
    "VK_DRIVER_FILES=${mesa}/share/vulkan/icd.d/lvp_icd.${stdenv.hostPlatform.uname.processor}.json"
  ];
in
  assert lib.assertMsg (!isLinux || (withWgpuNative "29.9.9").success) "blood-ui refuses a compatible wgpu-native";
  assert lib.assertMsg (!isLinux || !(withWgpuNative "30.0.0").success) "blood-ui accepts an incompatible wgpu-native";
    runCommand "blood-ui-check" {
      nativeBuildInputs = lib.optionals isLinux [(python3.withPackages (ps: [ps.pillow]))];
    } ''
      test -x ${lib.getExe packaged}
      ${lib.optionalString isLinux ''
        for program in ${lib.getExe packaged} ${addedToDevShellLater}/with-blood-ui; do
          ${offscreen} "$program" --headless-render frame.png --frames 2
          python3 -I ${./ui_frame.py} frame.png
          rm frame.png
        done

        status=0
        ${offscreen} ${addedToDevShellLater}/without-blood-ui --headless-render frame.png --frames 2 2>without.log || status=$?
        test "$status" = 2
        grep -F 'built without' without.log
        test ! -e frame.png

        grep -F 'error: "UI_LINUX_HAS_SHELL=1 requires UI_LINUX_HAS_WAYLAND_PROTO=1"' ${missingLibraries}/testBuildFailure.log
        grep -F 'put blood-ui in buildInputs' ${misplaced}/testBuildFailure.log
      ''}
      touch "$out"
    ''
