{lib}: let
  inherit (builtins) attrNames attrValues getContext isList isString length match pathExists readFile readFileType;

  readData = import ./blood-data.nix {inherit lib;};

  isBuilt = path: lib.any (reference: reference != {path = true;}) (attrValues (getContext (toString path)));

  isFiltered = src: src._isLibCleanSourceWith or false;
  rootOf = src:
    if isFiltered src
    then src.origSrc
    else src;

  isLocal = src: src != null && !isBuilt (rootOf src);

  projectFile = src: name: let
    root = rootOf src;
    path = root + "/${name}";
    isIncluded = !isFiltered src || src.filter (toString path) "regular";
  in
    if isLocal src && pathExists path && readFileType path != "directory" && isIncluded
    then path
    else null;

  projectManifests = src:
    if isLocal src
    then
      lib.cleanSourceWith {
        inherit src;
        filter = path: type:
          if type == "regular"
          then lib.elem (baseNameOf path) ["package.blood" "package.lock" "workspace.blood"]
          else baseNameOf path != ".git";
      }
    else src;

  isCommit = text: match "[0-9a-f]{40}" text != null;
  isTreeHash = text: match "blake3:[0-9a-f]{64}" text != null;
  isConfined = path: !lib.hasInfix "\\" path && !lib.any (segment: lib.elem segment ["" "." ".."]) (lib.splitString "/" path);

  parseToolchain = {
    file,
    text,
  }: let
    data = readData {inherit file text;};
    toolchain = data.value.fields.toolchain or null;
    number = "(0|[1-9][0-9]*)";
  in
    if !data.opensWith ["Package" "Workspace"] || toolchain == null
    then null
    else if isString toolchain && match "${number}[.]${number}[.]${number}" toolchain != null
    then toolchain
    else throw "${file}: `toolchain` must be a version such as \"0.0.22\", without a leading `v`";

  parseLock = {
    file,
    text,
  }: let
    refuse = message: throw "${file}: ${message}";
    fieldsOf = tag: value:
      if value.tag or null == tag
      then value.fields
      else refuse "expected `${tag} { .. }`";
    lock = fieldsOf "Lock" (readData {inherit file text;}).value;
    listOf = what: holds: fields: name: let
      items = fields.${name} or [];
    in
      if isList items && lib.all holds items
      then items
      else refuse "`${name}` must be a list of ${what}";

    lockedDep = value: let
      fields = fieldsOf "LockedDep" value;
      dep = "`${name}`";
      text = field: let
        content = fields.${field} or "";
      in
        if isString content
        then content
        else refuse "`${field}` of a LockedDep must be a string";
      name = text "name";
      hash = text "hash";
      path = text "path";
      recordedCommit = text "commit";
      recordedRev = text "rev";
      rev =
        if recordedRev == ""
        then recordedCommit
        else recordedRev;
      commit =
        if recordedCommit == "" && isCommit rev
        then rev
        else recordedCommit;
    in
      if name == ""
      then refuse "a LockedDep needs a `name`"
      else if !isTreeHash hash
      then refuse "the `hash` of ${dep} must be `blake3:` and 64 lower-case hex digits"
      else if commit != "" && !isCommit commit
      then refuse "the `commit` of ${dep} must be 40 lower-case hex digits"
      else if rev == ""
      then refuse "${dep} needs a `rev` or a `commit`"
      else if path != "" && !isConfined path
      then refuse "the `path` of ${dep} must stay inside its repository"
      else {
        inherit commit hash name path rev;
        url = text "url";
        ref = text "ref";
        deps = listOf "strings" isString fields "deps";
      };

    deps = map lockedDep (listOf "LockedDep" (value: value ? tag) lock "deps");
    repeated = attrNames (lib.filterAttrs (_: entries: length entries > 1) (lib.groupBy (dep: dep.name) deps));
    schema = {word = "1";};
  in
    if lock.schema_version or schema != schema
    then refuse "blood-nix reads only schema_version 1"
    else if repeated != []
    then refuse "more than one LockedDep is named ${lib.concatStringsSep ", " repeated}"
    else deps;
in {
  inherit isLocal parseLock parseToolchain projectManifests;

  officialUrl = "https://github.com/anomalyco/blood.git";

  readToolchain = src: let
    workspace = projectFile src "workspace.blood";
    manifest =
      if workspace != null
      then workspace
      else projectFile src "package.blood";
    version = parseToolchain {
      file = toString manifest;
      text = readFile manifest;
    };
  in
    if manifest == null || version == null
    then null
    else {
      inherit version;
      file = manifest;
    };

  readLock = {
    src ? null,
    lockFile ? null,
  }: let
    file =
      if lockFile == null
      then projectFile src "package.lock"
      else if isBuilt lockFile
      then throw "lockFile comes from a derivation, and reading it would need import-from-derivation. Use a package.lock from your own source tree, or set `toolchain` and `depsHash`."
      else lockFile;
  in
    if file == null
    then null
    else {
      inherit file;
      deps = parseLock {
        file = toString file;
        text = readFile file;
      };
    };
}
