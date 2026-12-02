#!/bin/bash
# Tests that git, as the review step in action.yml runs it, uses only the checkout's own git
# directory, wherever Claude starts it. Every directory in the checkout is the pull request's, and
# git takes one shaped like a git directory as the repository when it runs there, and runs what
# its config names. Run it after changing the review step's env in action.yml.
#
# It makes a repository holding a directory shaped like a git directory, whose config sets
# core.fsmonitor to a command that touches a marker file, then runs git ls-files from inside that
# directory: once as it is, to show the marker works, then with the review step's GIT_* variables,
# with only its GIT_CONFIG_* ones, and with safe.bareRepository and core.fsmonitor each on its own,
# none of which may leave a marker. It also checks the GIT_CONFIG_* values git uses, and that git
# still lists the checkout. Needs only git.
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

# GIT_DIR and GIT_WORK_TREE alone stop git finding planted/, so the GIT_CONFIG_* settings are
# checked without them too: all together, then safe.bareRepository and core.fsmonitor each on
# its own, as either should stop the attack by itself. git ls-files runs no hooks, so
# core.hooksPath is only checked for its value.
config_vars=()
for var in "${env_vars[@]}"; do
  [[ $var == GIT_CONFIG_* ]] && config_vars+=("$var")
done
expect "with only the GIT_CONFIG_* settings, it doesn't" "$(run_git "${config_vars[@]}")" "didn't run"
# The value git uses for the setting named $1, or nothing. Git reads GIT_CONFIG_KEY_0 to
# KEY_<COUNT-1> in order, the last one for a key wins, and key names ignore case.
config_count=$(printf '%s\n' "${config_vars[@]}" | sed -n 's/^GIT_CONFIG_COUNT=//p')
lower() { tr '[:upper:]' '[:lower:]' <<< "$1"; }
config_value() {
  local i key value=
  [[ $config_count =~ ^[0-9]+$ ]] || return
  for ((i = 0; i < config_count; i++)); do
    key=$(printf '%s\n' "${config_vars[@]}" | sed -n "s/^GIT_CONFIG_KEY_$i=//p")
    [ "$(lower "$key")" = "$(lower "$1")" ] &&
      value=$(printf '%s\n' "${config_vars[@]}" | sed -n "s/^GIT_CONFIG_VALUE_$i=//p")
  done
  printf '%s' "$value"
}
for setting in safe.bareRepository=explicit core.fsmonitor=false core.hooksPath=/dev/null; do
  key=${setting%%=*} value=${setting#*=}
  if [ "$(config_value "$key")" != "$value" ]; then
    echo "FAIL: the review step in action.yml doesn't set $key to $value with GIT_CONFIG_*"
    failed=1
  elif [ "$key" != core.hooksPath ]; then
    expect "with only $key=$value, it doesn't" \
      "$(run_git GIT_CONFIG_COUNT=1 "GIT_CONFIG_KEY_0=$key" "GIT_CONFIG_VALUE_0=$value")" "didn't run"
  fi
done
# And git still lists the checkout's files from its top.
listed=$(cd "$workspace" && env "${env_vars[@]}" GIT_CONFIG_GLOBAL=/dev/null git ls-files 2>&1)
expect "with the review step's env, git still lists the checkout" "$([ "$listed" = file ] && echo ran || echo "didn't run")" ran
exit "$failed"
