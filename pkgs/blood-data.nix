{lib}: {
  file,
  text,
}: let
  inherit (builtins) concatMap elemAt filter foldl' head isString length match split stringLength substring;

  lineBreaks = ["\n" "\r"];
  lineBreak = lib.concatStrings lineBreaks;
  withoutBom = lib.removePrefix (scalar "FEFF") text;
  shebang = match ''#[^${lineBreak}]*([${lineBreak}].*)'' withoutBom;
  sourceText =
    if lib.hasPrefix "#!" withoutBom
    then
      if shebang == null
      then ""
      else head shebang
    else withoutBom;
  lexeme = ''(//[^${lineBreak}]*|"""([^"]|"[^"]|""[^"])*"""|r"[^"]*"|r#"([^"]|"+[^"#])*"+#|"([^"\\]|\\.)*"|[][{},:${lineBreak}]|[^][{},:"/[:space:]]+)'';
  tokens = concatMap (
    piece:
      if !isString piece
      then lib.optional (!lib.hasPrefix "//" (head piece)) {text = head piece;}
      else lib.optional (match "[[:space:]]*" piece == null) {unreadable = lib.trim piece;}
  ) (split lexeme sourceText);
  unraw = name: lib.removePrefix "r#" name;

  scalar = hex: (builtins.fromTOML ''text = "\U${lib.fixedWidthString 8 "0" hex}"'').text;
  escapes = {
    "\\\"" = "\"";
    "\\'" = "'";
    "\\\\" = "\\";
    "\\n" = "\n";
    "\\r" = "\r";
    "\\t" = "\t";
    "$$" = "$";
    "$" = "$";
  };
  escape = ''(\\x[0-7][[:xdigit:]]|\\u[{][[:xdigit:]]+[}]|\\.|[$][$A-Za-z_{]?)'';
  unescape = refuse: spelling: let
    literal = escapes.${spelling} or null;
    hex = match ''\\[xu][{]?([[:xdigit:]]+)[}]?'' spelling;
  in
    if literal != null
    then literal
    else if hex != null
    then scalar (head hex)
    else if lib.hasPrefix "$" spelling
    then refuse "a value is one literal, so it cannot interpolate with `$`; write `$$` for a dollar sign"
    else refuse "the escape `${spelling}` is not supported";
  inner = opener: closer: token: substring (stringLength opener) (stringLength token - stringLength opener - stringLength closer) token;
  decode = refuse: token:
    if lib.hasPrefix "r#" token
    then inner "r#\"" "\"#" token
    else if lib.hasPrefix "r" token
    then inner "r\"" "\"" token
    else if lib.hasPrefix "\"\"\"" token
    then refuse "a block string is not supported here; write it as \"...\""
    else
      lib.concatMapStrings (piece:
        if isString piece
        then piece
        else unescape refuse (head piece)) (split escape (inner "\"" "\"" token));

  openFrame = opener: tag: parent: {
    inherit opener parent tag;
    items = [];
    name = null;
    hasColon = false;
    value = null;
  };
  commit = frame:
    if frame.value == null
    then frame
    else
      frame
      // {
        items =
          frame.items
          ++ [
            (
              if frame.name == null
              then frame.value
              else {inherit (frame) name value;}
            )
          ];
        name = null;
        hasColon = false;
        value = null;
      };
  finish = refuse: frame: let
    repeated = lib.findFirst (item: lib.count (other: other.name == item.name) frame.items > 1) null frame.items;
  in
    if frame.opener == "["
    then frame.items
    else if repeated != null
    then refuse "${frame.tag} names `${repeated.name}` twice"
    else {
      inherit (frame) tag;
      fields = lib.listToAttrs frame.items;
    };

  closers = {
    "[" = "]";
    "{" = "}";
  };
  refuseAt = line: message: throw "${file}:${toString line}: ${message}";

  advance = state: token: let
    inherit (state) frame isSeparated line;
    refuse = refuseAt line;
    spelling = token.text;
    ready =
      if frame.value != null && !isSeparated
      then refuse "expected a comma or a line break before `${spelling}`"
      else commit frame;
    receiver =
      if ready.opener == "{" && !ready.hasColon
      then refuse "expected a field name and a colon before `${spelling}`"
      else ready;
    receive = value: {
      frame = receiver // {inherit value;};
      isSeparated = false;
    };
    change =
      if token ? unreadable
      then refuse "cannot read `${token.unreadable}`"
      else if lib.elem spelling lineBreaks
      then {isSeparated = true;}
      else if spelling == ","
      then
        if frame.value == null
        then refuse "expected a value before `,`"
        else {
          frame = commit frame;
          isSeparated = true;
        }
      else if spelling == ":"
      then
        if frame.name == null || frame.hasColon
        then refuse "expected a field name before `:`"
        else {frame = frame // {hasColon = true;};}
      else if spelling == "["
      then {frame = openFrame "[" null receiver;}
      else if spelling == "{"
      then
        if isSeparated || !(frame.value ? word)
        then refuse "expected a name before `{` on the same line"
        else {frame = openFrame "{" (unraw (lib.removePrefix "." frame.value.word)) (frame // {value = null;});}
      else if spelling == "]" || spelling == "}"
      then
        if spelling != closers.${frame.opener} or null
        then refuse "`${spelling}` closes nothing"
        else if frame.name != null && frame.value == null
        then refuse "`${frame.name}` needs a value"
        else {
          frame = frame.parent // {value = finish refuse (commit frame);};
          isSeparated = false;
        }
      else if match "(r#?)?\".*" (substring 0 3 spelling) != null
      then receive (decode refuse spelling)
      else if ready.opener == "{" && ready.name == null
      then {
        frame = ready // {name = unraw spelling;};
        isSeparated = false;
      }
      else receive {word = spelling;};
    next = state // change // {line = line + length (lib.splitString "\n" (token.text or "")) - 1;};
  in
    builtins.seq next.line (builtins.seq (length next.frame.items) next);

  end =
    foldl' advance {
      frame = openFrame "" null null;
      isSeparated = false;
      line = 1;
    }
    tokens;
  values = (commit end.frame).items;
  spellings = filter (spelling: !lib.elem spelling lineBreaks) (map (token: token.text or "") tokens);
in {
  opensWith = tags:
    length spellings > 1 && elemAt spellings 1 == "{" && lib.elem (unraw (lib.removePrefix "." (head spellings))) tags;
  value =
    if end.frame.opener != ""
    then refuseAt end.line "the file ends before `${closers.${end.frame.opener}}`"
    else if length values != 1
    then refuseAt end.line "expected one value in the file, not ${toString (length values)}"
    else head values;
}
