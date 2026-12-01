#!/bin/bash
# Tests that git, as the review step in action.yml runs it, uses only the checkout's own git
# directory, wherever Claude starts it. Every directory in the checkout is the pull request's, and
# git takes one shaped like a git directory as the repository when it runs there, and runs what
# its config names. Run it after changing the review step's env in action.yml.
#
# It makes a repository holding a directory shaped like a git directory, whose config sets
# core.fsmonitor to a command that touches a marker file, then runs git ls-files from inside that
# directory twice: once as it is, to show the marker works, and once with the GIT_* variables from
# the review step's env, which must leave no marker. Needs only git.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
action="$here/../action.yml"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
workspace="$tmp/workspace"
marker="$tmp/marker"

# The review step's GIT_* variables, as NAME=value, with the workspace in place of
# ${{ github.workspace }}, so the test fails if they're removed.
env_vars=()
while IFS= read -r line; do
  env_vars+=("$line")
done < <(awk '/^    - id: review$/ { r = 1; next } r && /^    - / { exit }
  r && /^        GIT_[A-Z0-9_]+: / { sub(/^ +/, ""); sub(/: /, "="); gsub(/\047/, ""); print }' "$action" |
  sed "s#\${{ github.workspace }}#$workspace#g")
for name in GIT_DIR GIT_WORK_TREE GIT_CONFIG_COUNT; do
  if ! printf '%s\n' "${env_vars[@]}" | grep -q "^$name="; then
    echo "FAIL: the review step in action.yml doesn't set $name"
    exit 1
  fi
done

mkdir -p "$workspace/planted/objects" "$workspace/planted/refs"
git -C "$workspace" init -q
echo hi > "$workspace/file"
git -C "$workspace" add file
git -C "$workspace" -c user.name=test -c user.email=test@example.com commit -qm test
echo 'ref: refs/heads/main' > "$workspace/planted/HEAD"
printf '[core]\n\trepositoryformatversion = 0\n\tbare = false\n\tworktree = ..\n\tfsmonitor = "touch %s; false"\n' \
  "$marker" > "$workspace/planted/config"

# Runs git ls-files in the planted directory with the given variables, and says whether the
# marker was left. Starts from a clean environment, as far as git goes.
run_git() {
  rm -f "$marker"
  (cd "$workspace/planted" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_CONFIG_COUNT \
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "$@" git ls-files > /dev/null 2>&1)
  [ -e "$marker" ] && echo ran || echo "didn't run"
}

failed=0
expect() {
  if [ "$2" = "$3" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1: the planted config's command $2"
    failed=1
  fi
}

echo "$(git --version)"
expect "without the review step's env, git runs the planted config's command (the test can see an attack)" \
  "$(run_git)" ran
expect "with ${env_vars[*]//$tmp/<tmp>}, it doesn't" "$(run_git "${env_vars[@]}")" "didn't run"
# And git still lists the checkout's files from its top.
listed=$(cd "$workspace" && env "${env_vars[@]}" GIT_CONFIG_GLOBAL=/dev/null git ls-files 2>&1)
expect "with the review step's env, git still lists the checkout" "$([ "$listed" = file ] && echo ran || echo "didn't run")" ran
exit "$failed"
