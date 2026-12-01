# The findings record: the review's structured output with the fields the GitHub context sets.
# Each finding's head_sha goes after its id, so every finding reads the same. Input: the
# structured output, already checked with findings-context-fields.jq. Arguments: $repo, $pr,
# $sha (the head), $base (the merge base) and $run (the run ID).
{schema_version: 1, repo: $repo, pr: $pr, head_sha: $sha, base_sha: $base, review_run_id: $run} + .
| if (.findings | type) == "array"
  then .findings |= map(if type == "object" then {id, head_sha: $sha} + . else . end)
  else . end
