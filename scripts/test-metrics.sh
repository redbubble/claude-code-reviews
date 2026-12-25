#!/bin/bash
# Tests how the metrics step gets its Datadog API key, and what it sends. Runs the step's own
# script, taken from action.yml, with a stub curl that records each call. Run it after changing
# that step. Needs only jq and awk. Another action.yml can be given as the first argument.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
action=${1:-"$here/../action.yml"}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# The step's run: block, without its indentation.
awk '/^    - id: metrics$/ { s = 1; next } s && /^    - / { exit }
  s && /^      run: \|$/ { r = 1; next } r { sub(/^        /, ""); print }' "$action" > "$tmp/metrics.sh"
if ! grep -q 'intake-key' "$tmp/metrics.sh"; then
  echo "FAIL: no metrics step in $action"
  exit 1
fi

mkdir "$tmp/bin"
cat > "$tmp/bin/curl" <<'STUB'
#!/bin/bash
# Records "<path> <header from stdin>" and its arguments, then answers for the URL.
header=$(sed 's/^header = "\(.*\)"$/\1/')
printf '%s\n' "$*" >> "$TMP/args"
case "$*" in
  *audience=*) echo "identity $header" >> "$TMP/calls"; body=$IDENTITY ;;
  *intake-key*) echo "exchange $header" >> "$TMP/calls"; body=$EXCHANGE ;;
  */api/v2/series*) echo "series $header" >> "$TMP/calls"; exit 0 ;;
  */distribution_points*) echo "dists $header" >> "$TMP/calls"; exit 0 ;;
  *) echo "stub curl: unexpected $*" >&2; exit 1 ;;
esac
[ "$body" = refused ] && { echo "curl: (22) The requested URL returned error: 403" >&2; exit 22; }
printf '%s' "$body"
STUB
chmod +x "$tmp/bin/curl"

failed=0
identity='{"value": "head.pay-load.sig_1"}'
exchange='{"data": {"attributes": {"api_key": "federated1"}}}'

# check <what> <identity answer, or none for no OIDC> <exchange answer> <datadog-api-key> <calls> <text in the log>
check() {
  local out got url='https://github.test/token?v=1'
  [ "$2" = none ] && url=
  : > "$tmp/calls"
  : > "$tmp/args"
  if ! out=$(PATH="$tmp/bin:$PATH" TMP=$tmp IDENTITY=$2 EXCHANGE=$3 DD_API_KEY=$4 DD_ORG=org \
    ACTIONS_ID_TOKEN_REQUEST_URL=$url ACTIONS_ID_TOKEN_REQUEST_TOKEN=request GITHUB_REPOSITORY=o/r \
    GITHUB_RUN_ATTEMPT=1 JOB_START=1 RUN=false SKIP=draft MODEL=m AUTHOR_TYPE='' BOT='' EVENT_ACTION=opened \
    REVIEW_OUTCOME='' RECORD_MISSING='' MARKERS_MISSING='' MARKERS_EXTRA='' EXECUTION_FILE='' \
    bash --noprofile --norc -e -o pipefail "$tmp/metrics.sh" 2>&1); then
    echo "FAIL: $1: the step failed: $out"
    failed=1
    return
  fi
  got=$(paste -sd '|' "$tmp/calls")
  if [ "$got" != "$5" ]; then
    echo "FAIL: $1: expected calls $5, got $got"
    failed=1
  elif [[ $out != *"$6"* ]]; then
    echo "FAIL: $1: expected \"$6\" in the log, got: $out"
    failed=1
  elif grep -qE 'pay-load|federated1|stored1|request$' "$tmp/args"; then
    echo "FAIL: $1: a credential is in curl's arguments"
    failed=1
  elif grep -vE '^::add-mask::' <<< "$out" | grep -qE 'pay-load|federated1|stored1'; then
    echo "FAIL: $1: a credential is in the log"
    failed=1
  else
    echo "ok: $1"
  fi
}

ask='identity Authorization: Bearer request'
swap="$ask|exchange Authorization: Delegated head.pay-load.sig_1"
federated='series DD-API-KEY: federated1|dists DD-API-KEY: federated1'
stored='series DD-API-KEY: stored1|dists DD-API-KEY: stored1'
warning="::warning::Datadog didn't give this run an API key"
no_token="::warning::GitHub didn't give this run an OIDC token"

check "the exchanged key is used, not the input" "$identity" "$exchange" stored1 "$swap|$federated" "with workload identity federation"
check "the exchanged key needs no input" "$identity" "$exchange" "" "$swap|$federated" "::add-mask::federated1"
check "the identity token is masked" "$identity" "$exchange" "" "$swap|$federated" "::add-mask::head.pay-load.sig_1"
check "a refused exchange uses the input" "$identity" refused stored1 "$swap|$stored" "$warning"
check "a refused exchange with no input sends nothing" "$identity" refused "" "$swap" "so no metrics were sent"
check "an answer with no key uses the input" "$identity" '{}' stored1 "$swap|$stored" "$warning"
check "an answer that isn't JSON uses the input" "$identity" '<html>' stored1 "$swap|$stored" "$warning"
check "a key with a quote isn't used" "$identity" '{"data": {"attributes": {"api_key": "k\"\nurl = \"x"}}}' stored1 "$swap|$stored" "$warning"
check "no identity token uses the input" refused "$exchange" stored1 "$ask|$stored" "$no_token"
check "no id-token: write uses the input" none "$exchange" stored1 "$stored" "with datadog-api-key"
check "no id-token: write and no input sends nothing" none "$exchange" "" "" "so no metrics were sent"
check "an input that isn't a key sends nothing" none "$exchange" 'a"b' "" "isn't a Datadog API key"

exit "$failed"
