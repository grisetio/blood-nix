#!/usr/bin/env bash
set -euo pipefail

url="$1"
commit="$2"
tree="$3"
commit_object="$4"
shift 4

refuse() {
  printf 'buildBloodPackage: %s at commit %s: %s\n' "$url" "$commit" "$1" >&2
  exit 1
}

mirror_key="$(printf %s "$url" | b3sum --derive-key blood.pkg.git-mirror.v1 --no-names)"
export GIT_DIR="$BLOOD_PKG_CACHE/git/$mirror_key.git"
export GIT_INDEX_FILE="$TMPDIR/git-mirror-index"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
rm -f "$GIT_INDEX_FILE"
mkdir -p "$GIT_DIR"
git init --quiet --bare --template=

recorded="$(sed -z 1d "$commit_object" | git hash-object -t commit --literally -w --stdin)"
if [[ "$recorded" != "$commit" ]]; then
  refuse "the commit object is $recorded"
fi

no_attributes="$(git mktree </dev/null)"
git -C "$tree" --work-tree="$tree" --attr-source="$no_attributes" -c core.compression=0 add --force --all -- .
expected_tree="$(git cat-file commit "$commit" | sed -n '1s/^tree //p')"
if [[ "$(git write-tree)" != "$expected_tree" ]]; then
  refuse "the fetched files differ from the commit's tree, which happens when a repository has submodules. Set depsHash = lib.fakeHash to let Blood fetch the packages instead."
fi

echo "$commit" >>"$GIT_DIR/shallow"
for tag in "$@"; do
  git update-ref "$tag" "$commit"
done
