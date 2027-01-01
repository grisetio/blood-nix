{lib}: let
  inherit (builtins) attrNames attrValues elem getContext head isList isString length match pathExists readDir readFile readFileType;
  inherit (import ./build-blood-package/archive-target.nix {inherit lib;}) canonicalArchiveTargets;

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
      allowFfi = fields.allow_ffi or {word = "false";};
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
      else if !elem allowFfi [{word = "false";} {word = "true";}]
      then refuse "the `allow_ffi` of ${dep} must be `true` or `false`"
      else {
        allowFfi = allowFfi.word == "true";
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

  isArchiveUrl = url: match "https://[^/@\\?#[:cntrl:][:space:]]+/[^\\?#[:cntrl:][:space:]]*[.](tar[.]gz|zip)" url != null;
  isSha256 = text: match "[0-9a-f]{64}" text != null;

  parseNativeArchives = {
    file,
    text,
  }: let
    refuse = message: throw "${file}: ${message}";
    data = readData {inherit file text;};
    fieldsOf = tag: value:
      if value.tag or null == tag
      then value.fields
      else refuse "expected `${tag} { .. }`";

    ffi = data.value.fields.ffi or {word = ".None";};
    ffiFields =
      if ffi == {word = ".None";}
      then {}
      else if ffi.tag or null != "Some"
      then fieldsOf "Ffi" ffi
      else if attrNames ffi.fields == ["value"]
      then fieldsOf "Ffi" ffi.fields.value
      else refuse "expected `.Some { value: Ffi { .. } }`";

    archive = value: let
      fields = fieldsOf "Archive" value;
      inherit (fields) sha256 target url;
    in
      if attrNames fields != ["sha256" "target" "url"] || !lib.all isString (attrValues fields)
      then refuse "an Archive needs exactly the strings `target`, `url` and `sha256`"
      else if !elem target canonicalArchiveTargets
      then refuse "`${target}` is not a canonical archive target; use one of ${lib.concatStringsSep ", " canonicalArchiveTargets}"
      else if !isArchiveUrl url
      then refuse "the `url` for ${target} must be an https:// URL ending in .tar.gz or .zip with no userinfo, query, or fragment"
      else if !isSha256 sha256
      then refuse "the `sha256` for ${target} must be 64 lowercase hexadecimal digits"
      else {inherit file sha256 target url;};

    values = ffiFields.archives or [];
    archives = map archive values;
    repeated = attrNames (lib.filterAttrs (_: entries: length entries > 1) (lib.groupBy (entry: entry.target) archives));
  in
    if !lib.hasInfix "archives" text || !data.opensWith ["Package"]
    then []
    else if !isList values
    then refuse "`archives` must be a list of Archive { target, url, sha256 }"
    else if repeated != []
    then refuse "`archives` names ${lib.concatStringsSep ", " repeated} twice"
    else archives;

  readMembers = {
    file,
    text,
  }: let
    members = (readData {inherit file text;}).value.fields.members or [];
  in
    if isList members && lib.all isString members
    then members
    else throw "${file}: `members` must be a list of strings";

  workspacePackages = {
    entriesOf,
    file,
  }: let
    refuse = message: throw "${file}: ${message}";
    child = directory: name:
      if directory == ""
      then name
      else "${directory}/${name}";

    descendants = isRecursive: directory:
      lib.concatLists (lib.mapAttrsToList (name: type: let
          path = child directory name;
        in
          if lib.hasPrefix "." name
          then []
          else if type == "symlink"
          then refuse "`${path}` is a symbolic link, and a workspace member is a real directory"
          else if type != "directory"
          then []
          else [path] ++ lib.optionals isRecursive (descendants true path))
        (entriesOf directory));

    descend = directory: segments: let
      path = child directory (head segments);
      type = (entriesOf directory).${head segments} or null;
    in
      if segments == []
      then [directory]
      else if type == "symlink"
      then refuse "`${path}` is a symbolic link, and a workspace member is a real directory"
      else if type != "directory"
      then []
      else descend path (lib.tail segments);

    expand = member: let
      wildcard = match "((.*)/)?([*][*]?)" member;
      parent =
        if wildcard == null
        then member
        else if head wildcard == null
        then ""
        else builtins.elemAt wildcard 1;
      steps = lib.splitString "/" parent;
      segments = lib.filter (step: step != "" && step != ".") steps;
      isOutside = lib.hasPrefix "/" member || lib.hasInfix "//" member || lib.hasInfix "\\" member || match "[A-Za-z]:.*" member != null || elem ".." steps;
      isCache = segments != [] && match "[.][Bb][Ll][Oo][Oo][Dd][. ]*" (head segments) != null;
      directories = descend "" segments;
    in
      if isOutside
      then refuse "member `${member}` is not inside the checkout"
      else if isCache
      then refuse "member `${member}` names the package cache; a workspace member lives outside `.blood`"
      else if wildcard == null
      then directories
      else lib.concatMap (descendants (lib.last wildcard == "**")) directories;
  in
    members: lib.unique (lib.concatMap expand members);
in {
  inherit isLocal parseLock parseNativeArchives parseToolchain projectManifests workspacePackages;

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

  readLocalNativeArchives = src: let
    root = rootOf src;
    at = path:
      if path == ""
      then root
      else root + "/${path}";
    inDirectory = directory: name: at (lib.removePrefix "/" "${directory}/${name}");
    entriesOf = directory:
      lib.filterAttrs (name: type: !isFiltered src || src.filter (toString (inDirectory directory name)) type) (readDir (at directory));

    readManifest = directory: name: parse: let
      file = inDirectory directory name;
      type = (entriesOf directory).${name} or "directory";
    in
      if type == "directory"
      then []
      else if type != "regular"
      then throw "${toString file} must be a regular file, not a symbolic link or a special file"
      else
        parse {
          file = toString file;
          text = readFile file;
        };

    workspace = projectFile src "workspace.blood";
    packages =
      if workspace == null
      then [""]
      else
        lib.unique (workspacePackages {
            inherit entriesOf;
            file = toString workspace;
          } (readManifest "" "workspace.blood" readMembers)
          ++ [""]);
  in
    if workspace == null && projectFile src "package.blood" == null
    then []
    else lib.concatMap (directory: readManifest directory "package.blood" parseNativeArchives) packages;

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
