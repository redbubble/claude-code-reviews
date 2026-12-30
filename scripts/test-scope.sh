#!/bin/bash
# Tests which draft and Dependabot pull requests the action reviews and skips, and that it fails
# while a local loop runs. Runs the scope
# step's own script, taken from action.yml, with a stub gh that answers with each case's pull
# request and commits. Run it after changing that step. Needs only jq and awk. Another action.yml
# can be given as the first argument.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
action=${1:-"$here/../action.yml"}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# The step's run: block, without its indentation.
awk '/^    - id: scope$/ { s = 1; next } s && /^    - / { exit }
  s && /^      run: \|$/ { r = 1; next } r { sub(/^        /, ""); print }' "$action" > "$tmp/scope.sh"
if ! grep -q 'REVIEW_DEPENDABOT' "$tmp/scope.sh"; then
  echo "FAIL: no scope step in $action"
  exit 1
fi
# The step gets the event from env:, which this test sets itself, so check it's still passed.
# shellcheck disable=SC2016
if ! grep -qF 'SENDER_TYPE: ${{ github.event.sender.type }}' "$action"; then
  echo "FAIL: the scope step doesn't get SENDER_TYPE from the event"
  failed=1
fi

mkdir "$tmp/bin"
cat > "$tmp/bin/gh" <<'STUB'
#!/bin/bash
# gh api <path> [--paginate] --jq <filter>
path=$2
while [ $# -gt 0 ]; do [ "$1" = --jq ] && filter=$2; shift; done
case $path in
  repos/o/r) json='{"private": true, "default_branch": "main"}' ;;
  repos/o/r/pulls/1)
    [ "${LABELS:-}" = unreadable ] && [[ $filter == *labels* ]] && exit 1
    json=$(jq --argjson l "$([ "${LABELS:-}" = unreadable ] && echo '[]' || echo "${LABELS:-[]}")" '.labels = $l' <<<"$PULL")
    ;;
  repos/o/r/pulls/1/commits) json=$COMMITS ;;
  *) echo "stub gh: unexpected $path" >&2; exit 1 ;;
esac
jq -r "$filter" <<<"$json"
STUB
chmod +x "$tmp/bin/gh"

sha=$(printf 'a%.0s' {1..40})
own='{"author": {"login": "dependabot[bot]"}, "committer": {"login": "web-flow"}, "commit": {"verification": {"verified": true}}}'
pushed='{"author": {"login": "someone"}, "committer": {"login": "someone"}, "commit": {"verification": {"verified": false}}}'
failed=${failed:-0}

# check <what> <review|draft|dependabot> <event action> <sender type> <author> <draft> <commits> [review-dependabot]
check() {
  local type=User pull out got
  [[ $5 == *'[bot]' ]] && type=Bot
  pull=$(jq -n --arg a "$5" --arg t "$type" --arg sha "$sha" --argjson d "$6" --argjson c "$7" \
    '{draft: $d, changed_files: 2, commits: ($c | length), base: {ref: "main"}, user: {type: $t, login: $a}, head: {sha: $sha}}')
  : > "$tmp/output"
  if ! out=$(PATH="$tmp/bin:$PATH" PULL=$pull COMMITS=$7 GITHUB_OUTPUT="$tmp/output" GITHUB_REPOSITORY=o/r \
    GH_TOKEN=x PR=1 EVENT_ACTION=$3 SENDER_TYPE=$4 HEAD_REF=branch HEAD_SHA=$sha REVIEW_DEPENDABOT=${8:-false} \
    bash --noprofile --norc -e -o pipefail "$tmp/scope.sh" 2>&1); then
    echo "FAIL: $1: the step failed: $out"
    failed=1
    return
  fi
  got=$(sed -n 's/^skip=//p' "$tmp/output")
  grep -q '^run=true$' "$tmp/output" && got=review
  if [ "$got" = "$2" ]; then echo "ok: $1"; else echo "FAIL: $1: got '$got', not '$2'"; failed=1; fi
}

bot='dependabot[bot]'
check "Dependabot opens"                                  dependabot opened           Bot  "$bot" false "[$own]"
check "Dependabot pushes"                                 dependabot synchronize      Bot  "$bot" false "[$own]"
check "a person reopens Dependabot's"                     dependabot reopened         User "$bot" false "[$own]"
check "a person marks Dependabot's ready"                 review     ready_for_review User "$bot" false "[$own]"
check "a bot marks Dependabot's ready"                    dependabot ready_for_review Bot  "$bot" false "[$own]"
check "an unknown sender marks Dependabot's ready"        dependabot ready_for_review ''   "$bot" false "[$own]"
check "Dependabot's marked ready, then a draft again"     draft      ready_for_review User "$bot" true  "[$own]"
check "a person labels Dependabot's"                      review     labeled          User "$bot" false "[$own]"
check "Dependabot opens, with review-dependabot"          review     opened           Bot  "$bot" false "[$own]" true
check "someone else pushes to Dependabot's"               review     synchronize      User "$bot" false "[$own, $pushed]"
check "a person opens"                                    review     opened           User someone false "[$pushed]"
check "a person marks theirs ready"                       review     ready_for_review User someone false "[$pushed]"
check "a person opens a draft"                            draft      opened           User someone true  "[$pushed]"
check "a person labels a draft"                           review     labeled          User someone true  "[$pushed]"

# stops <what> <labels> <text the error has>: a passing check would let the pull request be merged.
stops() {
  local pull out
  pull=$(jq -n --arg sha "$sha" '{draft: false, changed_files: 2, commits: 1, base: {ref: "main"}, user: {type: "User", login: "a"}, head: {sha: $sha}}')
  : > "$tmp/output"
  if out=$(PATH="$tmp/bin:$PATH" PULL=$pull COMMITS="[$pushed]" LABELS=$2 GITHUB_OUTPUT="$tmp/output" GITHUB_REPOSITORY=o/r \
    GH_TOKEN=x PR=1 EVENT_ACTION=synchronize SENDER_TYPE=User HEAD_REF=branch HEAD_SHA=$sha REVIEW_DEPENDABOT=false \
    bash --noprofile --norc -e -o pipefail "$tmp/scope.sh" 2>&1); then
    echo "FAIL: $1: the step passed"
    failed=1
  elif grep -q '^run=true$' "$tmp/output" || [[ $out != *"$3"* ]]; then
    echo "FAIL: $1: $out"
    failed=1
  else
    echo "ok: $1"
  fi
}
stops "a local loop runs"                  '[{"name": "bug"}, {"name": "local-loop:some-one"}]' "label local-loop:some-one)"
stops "a local loop's label isn't a login" '[{"name": "local-loop:a b::c"}]'                     "label local-loop:...)"
stops "the labels can't be read"           unreadable                                            "Couldn't read"
LABELS='[{"name": "claude-review:important"}, {"name": "not-local-loop:x"}]' \
  check "other labels" review synchronize User someone false "[$pushed]"

[ "$failed" = 0 ] && echo "All passed"
exit "$failed"
