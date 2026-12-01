# true when the model's record sets a field that only the GitHub context sets: schema_version,
# repo, pr, head_sha, base_sha, review_run_id, or a finding's head_sha. Such a record is invalid.
# Input: the review's structured output.
has("schema_version") or has("repo") or has("pr") or has("head_sha") or has("base_sha")
  or has("review_run_id") or any(.findings[]?; type == "object" and has("head_sha"))
