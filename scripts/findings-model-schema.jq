# The part of schemas/findings.v1.schema.json the model fills, for claude-code-action's
# --json-schema: summary and findings. schema_version, repo, pr, head_sha, base_sha,
# review_run_id and each finding's head_sha come from the GitHub context after the review, so the
# model can't set them. The Claude Code CLI checks the schema with Ajv's default draft and strict
# mode, so $schema and $id go too.
def context: ["schema_version", "repo", "pr", "head_sha", "base_sha", "review_run_id"];
del(."$schema", ."$id")
| .properties |= with_entries(select(.key as $k | context | index($k) | not))
| .required -= context
| .properties.findings.items.properties |= del(.head_sha)
| .properties.findings.items.required -= ["head_sha"]
