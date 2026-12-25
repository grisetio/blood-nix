{
  lib,
  cacert,
  git,
  runCommand,
}: {
  url,
  commit,
  tags,
}: {
  tree = builtins.fetchGit {
    inherit url;
    rev = commit;
    shallow = true;
    exportIgnore = false;
  };

  commitObject =
    runCommand "git-commit-${builtins.hashString "sha256" (builtins.toJSON [url tags])}" {
      nativeBuildInputs = [git];
      preferLocalBuild = true;
      env = {
        GIT_SSL_CAINFO = "${cacert}/etc/ssl/certs/ca-bundle.crt";
        GIT_TERMINAL_PROMPT = "0";
      };
      impureEnvVars = lib.fetchers.proxyImpureEnvVars;
      outputHashMode = "flat";
      outputHashAlgo = "sha1";
      outputHash = commit;
    } ''
      export HOME="$TMPDIR"
      url=${lib.escapeShellArg url}
      git init --quiet --bare repository
      cd repository
      git fetch --quiet --depth=1 --no-tags --filter=tree:0 "$url" ${lib.escapeShellArgs (
        if tags == []
        then [commit]
        else map (tag: "${tag}:${tag}") tags
      )}
      for tag in ${lib.escapeShellArgs tags}; do
        tagged="$(git rev-parse --verify "$tag^{commit}")"
        if [ "$tagged" != ${commit} ]; then
          echo "buildBloodPackage: package.lock says $tag of $url is commit ${commit}, but the repository says $tagged. Run blood pkg update. If mkDevShell needs this package, set seedDeps = false to open the shell first." >&2
          exit 1
        fi
      done
      printf 'commit %s\0' "$(git cat-file -s ${commit})" >"$out"
      git cat-file commit ${commit} >>"$out"
    '';
}
