#!/bin/bash
# Tests the jq scripts the action runs on the findings record and the review's comments:
# findings-context-fields.jq, findings-assemble.jq, findings-markers.jq,
# findings-summary-markers.jq, findings-reconcile.jq, findings-review-result.jq,
# findings-review-header.jq and review-cost-earlier.jq. Needs only jq: no network, token or
# GitHub. The Findings schema workflow runs it on every pull request; run it
# yourself after changing any of them, and add a case for anything new.
#
# The records come from schemas/examples/, and the execution files from
# scripts/findings-fixtures/. Those are written to claude-code-action's format as of the version
# action.yml pins: they test this repository's logic, not that claude-code-action still writes
# that format or that wording. Check both when updating it.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$here/.." && pwd)
rec=$repo/schemas/examples/valid-findings.json
fixtures=$here/findings-fixtures
passed=0
failed=0

# check NAME WANT GOT
check() {
  if [ "$2" = "$3" ]; then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
    printf 'FAIL: %s\n  want: %s\n  got:  %s\n' "$1" "$2" "$3"
  fi
}

comment() { jq -nc --arg b "$1" '{id: 1, body: $b}'; }
sha=3f1c2b7e9a4d5c6b8e0f1a2b3c4d5e6f7a8b9c0d

# findings-context-fields.jq and findings-assemble.jq: what the model returns for
# valid-findings.json is that record without the GitHub context's fields, and assembles back to it.
model=$(jq 'del(.schema_version, .repo, .pr, .head_sha, .base_sha, .review_run_id) | .findings |= map(del(.head_sha))' "$rec")
sets() { jq "$1" <<< "$model" | jq -e -f "$here/findings-context-fields.jq" > /dev/null && echo refused || echo accepted; }
check "context fields: the model's record is accepted" accepted "$(sets .)"
for field in schema_version repo pr head_sha base_sha review_run_id; do
  check "context fields: refused when the model sets $field" refused "$(sets ".$field = 1")"
done
check "context fields: refused when the model sets a finding's head_sha" refused "$(sets '.findings[0].head_sha = "x"')"
got=$(jq --arg repo redbubble/example-service --argjson pr 412 --arg sha "$(jq -r .head_sha "$rec")" \
  --arg base "$(jq -r .base_sha "$rec")" --argjson run 18234567890 -f "$here/findings-assemble.jq" <<< "$model")
check "assemble: the model's record assembles to valid-findings.json" "$(jq -c . "$rec")" "$(jq -c . <<< "$got")"

# findings-markers.jq: a known ID becomes the full marker; an unknown one stays.
got=$(comment $'Finding.\n\n[//]: # (claude-finding F3)\n\n[//]: # (claude-finding F9)' \
  | jq -r --slurpfile rec "$rec" --arg sha "$sha" -f "$here/findings-markers.jq")
check "markers: known ID replaced, unknown kept" \
  $'Finding.\n\n<!-- claude-finding id=F3 label=nit cat=tests sha='"$sha"$' -->\n\n[//]: # (claude-finding F9)' "$got"
got=$(comment 'No placeholder here.' | jq -r --slurpfile rec "$rec" --arg sha "$sha" -f "$here/findings-markers.jq")
check "markers: a body without placeholders is unchanged" 'No placeholder here.' "$got"

# findings-summary-markers.jq: the summary finding (F5) gets its marker once.
body='**Claude finished the review in 3m 2s**'
want="$body"$'\n\n<!-- claude-finding id=F5 label=nit cat=maintainability sha='"$sha"' -->'
got=$(comment "$body" | jq -r --slurpfile rec "$rec" --arg sha "$sha" -f "$here/findings-summary-markers.jq")
check "summary markers: added for summary findings only" "$want" "$got"
again=$(comment "$got" | jq -r --slurpfile rec "$rec" --arg sha "$sha" -f "$here/findings-summary-markers.jq")
check "summary markers: a second pass changes nothing" "$got" "$again"
got=$(comment "$body" | jq -r --slurpfile rec "$repo/schemas/examples/valid-clean-review.json" --arg sha "$sha" \
  -f "$here/findings-summary-markers.jq")
check "summary markers: none for a record without summary findings" "$body" "$got"
got=$(comment "$body" | jq -r --slurpfile rec "$repo/schemas/examples/valid-description-finding.json" --arg sha "$sha" \
  -f "$here/findings-summary-markers.jq")
check "summary markers: none for a finding about the description" "$body" "$got"

# findings-reconcile.jq: the record's inline findings are F1 to F4.
reconcile() { jq -nc '$ARGS.positional' --args "$@" | jq -c --slurpfile rec "$rec" -f "$here/findings-reconcile.jq"; }
p() { printf 'Text.\n\n[//]: # (claude-finding %s)' "$1"; }
check "reconcile: every inline finding has its placeholder" '{"missing":[],"extra":[]}' \
  "$(reconcile "$(p F1)" "$(p F2)" "$(p F3)" "$(p F4)")"
check "reconcile: a missing placeholder" '{"missing":["F2"],"extra":[]}' \
  "$(reconcile "$(p F1)" "$(p F3)" "$(p F4)")"
check "reconcile: an unknown ID and a summary finding's ID are extra" '{"missing":[],"extra":["F5","F9"]}' \
  "$(reconcile "$(p F1)" "$(p F2)" "$(p F3)" "$(p F4)" "$(p F5)" "$(p F9)")"
check "reconcile: no comments" '{"missing":["F1","F2","F3","F4"],"extra":[]}' "$(reconcile)"

# findings-review-result.jq: only a finished review without the record is record_missing.
result() { jq -r --arg out "$2" -f "$here/findings-review-result.jq" "$fixtures/$1" 2> /dev/null || echo failed; }
check "result: structured output retries ran out" record_missing "$(result result-max-retries.json '')"
check "result: success with no structured output" record_missing "$(result result-success.json '')"
check "result: success with structured output still failed the step" 'failed (result: success false)' \
  "$(result result-success.json '{"summary":"","findings":[]}')"
check "result: an execution error" 'failed (result: error_during_execution true)' "$(result result-error.json '')"
check "result: no result record" failed "$(result result-none.json '')"
check "result: no execution file" failed "$(result missing.json '')"

# findings-review-header.jq: the error header becomes a finished one; anything else stays.
header() { comment "$1" | jq -r -f "$here/findings-review-header.jq"; }
check "header: with a time" $'**Claude finished the review in 4m 12s** —— [View job](x)\n\nBody' \
  "$(header $'**Claude encountered an error after 4m 12s** —— [View job](x)\n\nBody')"
check "header: without a time" $'**Claude finished the review** —— [View job](x)' \
  "$(header $'**Claude encountered an error** —— [View job](x)')"
check "header: a finished review is unchanged" '**Claude finished @x'"'"'s task in 2m** —— [View job](x)' \
  "$(header '**Claude finished @x'"'"'s task in 2m** —— [View job](x)')"
check "header: the words elsewhere in the body are unchanged" $'Intro\n**Claude encountered an error after 1m**' \
  "$(header $'Intro\n**Claude encountered an error after 1m**')"

# review-cost-earlier.jq: the earlier review comments' cost lines, across pages, for the total.
cm='<!-- claude-code-review-cost -->'
costc() { jq -nc --argjson id "$1" --arg u "$2" --arg b "$3" '{id: $id, user: {login: $u}, body: $b}'; }
earlier() { jq -s . | jq -r --argjson id "$1" --arg marker "$cm" -f "$here/review-cost-earlier.jq" 2> /dev/null || echo failed; }
c1=$(costc 1 'claude[bot]' $'Review\n\n'"$cm"$'\n<sub>Review cost: about $0.45 (estimate) · 17 turns · Total cost for this PR: about $0.45 (estimate)</sub>')
c2=$(costc 2 'github-actions[bot]' $'Review\n\n'"$cm"$'\n<sub>Review cost: about $1.10 (estimate) · 3 turns</sub>')
c3=$(costc 3 'claude[bot]' $'This run\n\n'"$cm"$'\n<sub>Review cost: about $9.00 (estimate) · 5 turns</sub>')
check "cost: earlier reviews across pages, leaving out this run's" 1.55 \
  "$(printf '[%s]\n[%s,%s]' "$c1" "$c2" "$c3" | earlier 3)"
check "cost: no earlier reviews" 0 "$(printf '[%s]' "$c3" | earlier 3)"
check "cost: no comments" 0 "$(printf '[]' | earlier 3)"
check "cost: a person's comment quoting a cost line adds nothing" 0.45 \
  "$(printf '[%s,%s]' "$c1" "$(costc 4 someone "$cm Review cost: about \$5.00")" | earlier 3)"
check "cost: a review without a cost line adds nothing" 0.45 \
  "$(printf '[%s,%s]' "$c1" "$(costc 5 'claude[bot]' 'Review cost: about $5.00, no marker')" | earlier 3)"
check "cost: the figure after the marker, not one the review quotes" 1.1 \
  "$(printf '[%s]' "$(costc 6 'claude[bot]' $'Quoting Review cost: about $7.00\n\n'"$cm"$'\n<sub>Review cost: about $1.10 (estimate)</sub>')" | earlier 3)"

echo "passed $passed, failed $failed"
[ "$failed" -eq 0 ]
