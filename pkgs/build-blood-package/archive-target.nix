{lib}: let
  inherit (builtins) elem elemAt head length match tail;

  canonicalArchiveTargets = [
    "macos-arm64"
    "macos-x64"
    "linux-x64"
    "linux-arm64"
    "x86_64-unknown-linux-musl"
    "aarch64-unknown-linux-musl"
    "windows-x64"
    "windows-arm64"
    "wasm32-unknown"
    "wasm32-wasi"
    "ios-arm64"
    "ios-sim-arm64"
    "maccatalyst-arm64"
    "tvos-arm64"
    "tvos-sim-arm64"
    "visionos-arm64"
    "visionos-sim-arm64"
    "watchos-arm64"
    "watchos-sim-arm64"
    "android-arm64"
  ];

  aliases = {
    wasi = "wasm32-wasi";
    wasip1 = "wasm32-wasi";
    wasm32 = "wasm32-unknown";
  };

  architectures = {
    aarch64 = "arm64";
    amd64 = "x64";
    arm64 = "arm64";
    wasm32 = "wasm32";
    x86_64 = "x64";
  };

  macos = {
    name = "macos";
    floor = "15.0";
  };
  visionos = {
    name = "visionos";
    floor = "1.1";
  };
  appleSystems = {
    inherit macos visionos;
    darwin = macos // {floor = "24.0";};
    ios = {
      name = "ios";
      floor = "17.4";
    };
    macosx = macos;
    tvos = {
      name = "tvos";
      floor = "17.4";
    };
    watchos = {
      name = "watchos";
      floor = "26.0";
      simulatorFloor = "10.4";
    };
    xros = visionos;
  };

  version = "[0-9]+([.][0-9]+)*";
  androidEnvironment = "android|android0*(2[89]|[3-9][0-9]|[1-9][0-9]{2,8})";
  isAndroid = token: match androidEnvironment token != null;
  isEnvironment = token: elem token ["gnu" "musl" "msvc"] || isAndroid token;
  appleSystem = match "(${lib.concatStringsSep "|" (builtins.attrNames appleSystems)})(([0-9]+)([.]([0-9]+))?([.][0-9]+)*)?";
  isWasi = token: match "wasi(p?${version})?" token != null;
  isSystem = token: elem token ["linux" "unknown" "windows"] || isWasi token || appleSystem token != null;
  isDistribution = token:
    match "[a-z][a-z0-9_]*" token
    != null
    && !(architectures ? ${token} || isSystem token || isEnvironment token || elem token ["macabi" "simulator"]);
  isVendor = token: elem token ["apple" "pc" "unknown"] || isDistribution token;

  appleTarget = {
    architecture,
    environment,
    parsed,
    vendor,
  }: let
    system = appleSystems.${head parsed};
    major = elemAt parsed 2;
    minor = elemAt parsed 4;
    isSimulator = environment == "simulator";
    isCatalyst = environment == "macabi" && system.name == "ios";
    floor =
      if isSimulator
      then system.simulatorFloor or system.floor
      else system.floor;
    version = "${major}.${
      if minor == null
      then "0"
      else minor
    }";
    meetsFloor = major == null || lib.versionAtLeast version floor;
    isRepresentable = lib.all (component: component == null || lib.versionOlder component "65536") [major minor];
    isAllowed =
      if system.name == "macos"
      then environment == null && elem vendor [null "apple" "unknown"]
      else vendor == "apple" && (environment == null || isSimulator || isCatalyst);
    name =
      if isSimulator
      then "${system.name}-sim"
      else if isCatalyst
      then "maccatalyst"
      else system.name;
  in
    if isAllowed && meetsFloor && isRepresentable
    then "${name}-${architecture}"
    else null;

  linuxTarget = {
    architecture,
    environment,
    isGeneric,
  }:
    if elem environment [null "gnu"]
    then "linux-${architecture}"
    else if environment == "musl"
    then
      {
        arm64 = "aarch64-unknown-linux-musl";
        x64 = "x86_64-unknown-linux-musl";
      }
      .${
        architecture
      }
      or null
    else if isGeneric && isAndroid environment
    then "android-${architecture}"
    else null;

  tripleTarget = spelling: let
    parts = lib.splitString "-" spelling;
    architecture = architectures.${head parts} or null;
    rest = tail parts;
    vendor =
      if length rest > 1 && isVendor (head rest)
      then head rest
      else null;
    platform =
      if vendor == null
      then rest
      else tail rest;
    system = head platform;
    environment =
      if length platform == 2
      then elemAt platform 1
      else null;
    parsed = appleSystem system;
    isGeneric = elem vendor [null "unknown"];
  in
    if architecture == null || !elem (length platform) [1 2]
    then null
    else if environment != null && !(isEnvironment environment || elem environment ["macabi" "simulator"])
    then null
    else if parsed != null
    then appleTarget {inherit architecture environment parsed vendor;}
    else if vendor == "apple"
    then null
    else if system == "linux"
    then linuxTarget {inherit architecture environment isGeneric;}
    else if system == "windows" && (isGeneric || vendor == "pc") && elem environment [null "msvc"]
    then "windows-${architecture}"
    else if isGeneric && environment == null && isWasi system
    then "${architecture}-wasi"
    else if isGeneric && environment == null && system == "unknown"
    then "${architecture}-unknown"
    else null;
in {
  inherit canonicalArchiveTargets;

  hostArchiveTarget = hostPlatform:
    {
      aarch64-darwin = "macos-arm64";
      aarch64-linux = "linux-arm64";
      x86_64-darwin = "macos-x64";
      x86_64-linux = "linux-x64";
    }
    .${
      hostPlatform.system
    }
    or null;

  normalizeArchiveTarget = target: let
    spelling = lib.trim target;
    name = aliases.${spelling} or (tripleTarget spelling);
  in
    if elem spelling canonicalArchiveTargets
    then spelling
    else if elem name canonicalArchiveTargets
    then name
    else null;
}
