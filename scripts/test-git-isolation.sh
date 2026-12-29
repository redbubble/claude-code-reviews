#!/bin/bash
# Tests that git, as the review step in action.yml runs it, uses only the checkout's own git
# directory, wherever Claude starts it, and the same for local reviews. Every directory in the checkout is the pull request's, and
# git takes one shaped like a git directory as the repository when it runs there, and runs what
# its config names. Run it after changing the review step's env in action.yml, the environment in
# docker-compose.yml, or how scripts/run-local.sh finds the repository.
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

# Local reviews: run-local.sh passes the git directory it finds to the container as GIT_DIR, so it
# must never find planted/, and the container's git must run nothing even if it's given it.
compose_vars=()
while IFS= read -r line; do
  compose_vars+=("$line")
done < <(sed -nE 's/^      - (GIT_CONFIG_[A-Z0-9_]+=.*)$/\1/p' "$here/../docker-compose.yml")
planted_dir=(GIT_DIR="$workspace/planted" GIT_WORK_TREE="$workspace")
expect "given the planted directory, git runs its config's command (the test can see an attack)" \
  "$(run_git "${planted_dir[@]}")" ran
expect "with docker-compose.yml's GIT_CONFIG_* settings, it doesn't" \
  "$(run_git "${planted_dir[@]}" "${compose_vars[@]}")" "didn't run"
# Only core.fsmonitor matters to that: git doesn't check safe.bareRepository when it's given
# GIT_DIR, and git ls-files runs no hooks. So check the value git uses for each setting, which
# config_value reads from config_vars and config_count, and that git still lists the checkout.
config_vars=("${compose_vars[@]}")
config_count=$(printf '%s\n' "${config_vars[@]}" | sed -n 's/^GIT_CONFIG_COUNT=//p')
for setting in safe.bareRepository=explicit core.fsmonitor=false core.hooksPath=/dev/null; do
  if [ "$(config_value "${setting%%=*}")" = "${setting#*=}" ]; then
    echo "ok: docker-compose.yml sets $setting"
  else
    echo "FAIL: docker-compose.yml doesn't set ${setting%%=*} to ${setting#*=} with GIT_CONFIG_*"
    failed=1
  fi
done
listed=$(cd "$workspace" && env GIT_DIR="$workspace/.git" GIT_WORK_TREE="$workspace" \
  "${compose_vars[@]}" git ls-files 2>&1)
expect "with docker-compose.yml's settings, git still lists the checkout" \
  "$([ "$listed" = file ] && echo ran || echo "didn't run")" ran

# Runs run-local.sh in directory $1 with a stub docker that prints the git directory it's given,
# and stub credentials, so nothing leaves this machine.
mkdir -p "$tmp/bin" "$tmp/rules"
echo '# Rules (v0)' > "$tmp/rules/RULES.md"
git -C "$tmp/rules" init -q
git -C "$tmp/rules" add RULES.md
git -C "$tmp/rules" -c user.name=test -c user.email=test@example.com commit -qm test
sha=$("$here/claude-code-version.sh" --sha)
cat > "$tmp/bin/docker" << EOF
#!/bin/sh
case "\$1" in image) echo $sha ;; *) echo "mounts \$GIT_COMMON_DIR and \$TARGET_REPO" ;; esac
EOF
printf '#!/bin/sh\nprintf 200\n' > "$tmp/bin/curl"
chmod +x "$tmp/bin/docker" "$tmp/bin/curl"
run_local() {
  (cd "$1" && env -u GIT_DIR -u GIT_WORK_TREE GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    PATH="$tmp/bin:$PATH" ANTHROPIC_API_KEY=test GH_TOKEN=test ATLASSIAN_READ_TOKEN=test \
    CLAUDE_REVIEW_RULES="$tmp/rules" "$here/run-local.sh" 2> "$tmp/run-local.err") || echo refused
}
expect_output() {
  if [ "$2" = "$3" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1: expected [$3], got [$2]"
    sed 's/^/  run-local.sh: /' "$tmp/run-local.err"
    failed=1
  fi
}
mkdir -p "$workspace/folder"
real=$(cd "$workspace" && pwd -P)
expect_output "run-local.sh finds the repository from a folder in it" \
  "$(run_local "$workspace/folder")" "mounts $real/.git and $real"
expect_output "run-local.sh refuses to start in the planted directory" "$(run_local "$workspace/planted")" refused
expect_output "run-local.sh refuses to start below it" "$(run_local "$workspace/planted/refs")" refused
exit "$failed"
