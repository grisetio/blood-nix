{
  lib,
  apple-sdk,
  autoPatchelfHook,
  blood,
  lld,
  python3,
  release,
  runCommand,
  stdenvNoCC,
}: let
  inherit (stdenvNoCC.hostPlatform) isDarwin isLinux system;
in
  runCommand "blood-source-check" {
    nativeBuildInputs = [lld python3] ++ lib.optionals isLinux [autoPatchelfHook];
    env =
      {
        BLOOD_CALLS = "off";
        BLOOD_CC = "${blood.cc}/bin/clang";
        BLOOD_DIRECT_LD = "0";
        BLOOD_JOBS = "2";
        BLOOD_OBJ_CACHE = "0";
        BLOOD_OFFLINE = "1";
        BLOOD_STD_STORE = "0";
        BLOOD_TOOLCHAIN = "local";
        SOURCE_DATE_EPOCH = "0";
      }
      // lib.optionalAttrs isDarwin {SDKROOT = apple-sdk.sdkroot;};
  } ''
    mkdir -p released/seed released/official runnable
    tar -xzf ${release.seedArchive system} -C released/seed --no-same-owner blood
    tar -xzf ${release.archive system} -C released/official --no-same-owner blood

    install -m755 released/seed/blood runnable/seed
    ${lib.optionalString isLinux "autoPatchelf runnable/seed"}

    sh ${release.source}/tools/stage-bootstrap-ws.sh "$PWD/workspace"
    python3 -I -B ${./verify_source.py} \
      --version ${release.version} \
      --commit ${release.commit} \
      --system ${system} \
      --seed-version ${release.seed.version} \
      --seed "$PWD/runnable/seed" \
      --released-seed released/seed/blood \
      --official ${blood.unwrapped}/libexec/blood/blood \
      --released-official released/official/blood \
      --workspace "$PWD/workspace" \
      --work "$PWD/stages" \
      --out "$out"
  ''
