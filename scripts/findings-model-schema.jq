# The part of schemas/findings.v1.schema.json the model fills, for claude-code-action's
# --json-schema: summary and findings. schema_version, repo, pr, head_sha and review_run_id come
# from the GitHub context after the review, so the model can't set them. The Claude Code CLI
# checks the schema with Ajv's default draft and strict mode, so $schema and $id go too.
del(."$schema", ."$id")
| del(.properties.schema_version, .properties.repo, .properties.pr, .properties.head_sha, .properties.review_run_id)
| .required -= ["schema_version", "repo", "pr", "head_sha", "review_run_id"]
