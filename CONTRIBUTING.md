# Contributing

## Repository layout

| Path | Purpose |
| --- | --- |
| `action.yml` | The action: decides whether to review, gets the tokens, checks out the rules and runs Claude. |
| `.github/workflows/review.yml` | The reusable workflow repositories call: the job that runs the action, with its runner, timeout, concurrency and secrets. |
| `bin/gh` | Wraps `gh` on Claude's PATH: keeps `gh pr` and `gh issue` to the repository under review, and `--jq` away from the environment. |
| `bin/gh-read` | `gh api` for other repositories, with the right organisation's read-only token, and for public repositories anywhere on GitHub. |
| `bin/atlassian-read` | Reads one Jira issue or Confluence page, as text, with the review's read-only Atlassian token. |
| `bin/gh-review-threads` | Lists the PR's review threads, and resolves or replies to Claude's own. Hides Claude's earlier summaries and sets the PR's `claude-review:*` labels, except `nofix`, which is for people. |
| `Dockerfile`, `docker-compose.yml` | The container local reviews run in: tools only. |
| `scripts/run-local.sh` | Runs a local review of the repository you're in. |
| `scripts/review-in-docker.sh` | Runs inside the container: starts Claude on the review. |
| `scripts/test-wrappers.sh` | Tests what `bin/gh`, `bin/gh-read`, `bin/gh-review-threads` and `scripts/git-in-docker.sh` refuse and allow, with a stub `gh`. |
| `scripts/test-config-isolation.sh` | Tests that the review's Claude Code runs no hooks and starts no MCP servers from the checkout's `.claude/` or `.mcp.json`, with the flags in `action.yml`. Needs Claude Code, but no login or network. |
| `schemas/findings.v2.schema.json`, `schemas/examples/` | The findings record's contract, with valid and invalid examples (see [Findings record](docs/findings.md)). |
| `scripts/findings-model-schema.jq` | Cuts the schema down to the part the model fills, for `--json-schema`. |
| `scripts/findings-context-fields.jq`, `scripts/findings-assemble.jq` | Refuse a record in which the model set the GitHub context's fields, and add them. |
| `scripts/findings-markers.jq` | Replaces the finding placeholders in inline comments with the full markers, from the validated record. |
| `scripts/findings-reconcile.jq` | Checks the record against the placeholders in the inline comments: missing and extra ones. |
| `scripts/findings-summary-markers.jq` | Adds the markers of the findings in the summary to the end of the summary comment. |
| `scripts/findings-review-result.jq`, `scripts/findings-review-header.jq` | Tell a review that only lacks its findings record from one that failed, and correct the summary's header for it. They depend on claude-code-action's result strings and wording. |
| `scripts/findings-ajv/` | Compiles the model's schema with Ajv in strict mode, as the Claude Code CLI does, on an Ajv pinned by its lockfile. Run by the Findings schema workflow. |
| `scripts/test-findings.sh`, `scripts/findings-fixtures/` | Tests the `findings-*.jq` scripts, with only `jq`. Run by the Findings schema workflow. |
| `scripts/validate-findings.py`, `scripts/findings-requirements.txt` | Validates a findings record, on pinned versions. Used by the action and by `.github/workflows/findings-schema.yml`. |
| `scripts/test-git-isolation.sh` | Tests that git in the review step only uses the checkout's git directory, so a directory in the pull request shaped like one can't make git run its config's commands, and the same for local reviews. Needs git only. |
| `scripts/test-git-credentials.py` | Tests that Claude Code, with the tool flags in `action.yml`, can't print the credentials in git's config. Needs Claude Code and git, but no login or network. |
| `scripts/claude-code-version.sh` | Prints the Claude Code version the pinned claude-code-action installs, for local reviews and the tests. |
| `scripts/test-scope.sh` | Tests which draft and Dependabot pull requests the action reviews and skips, by running the scope step from `action.yml` with a stub `gh`. Needs `jq` and `awk` only. |
| `scripts/app-token.py` | Gets the review's read-only tokens from its GitHub App, with a login signed by AWS KMS, and revokes them after the review. |
| `scripts/test-app-token.py` | Tests `scripts/app-token.py` with stubs for GitHub and AWS. Needs Python and `openssl` only. |
| `scripts/test-metrics.sh` | Tests how the metrics step gets its Datadog API key and what it sends, by running the step from `action.yml` with a stub `curl`. Needs `jq` and `awk` only. |
| `scripts/git-in-docker.sh` | `git` inside the container: refuses `--output`, `--no-index` and paths outside the repository, so git can't write files or read others. |

## Changing the action

- Changes go through a pull request, approved by a code owner. This repository isn't reviewed by
  the action in CI: it's public, the organisation secrets are only available to private
  repositories, and the action refuses to run in a public one (see
  [Security notes](docs/security.md)). To have Claude review a change, run a
  [local review](docs/local-reviews.md) on its branch.
- Keep the defaults of `review.yml`'s inputs the same as `action.yml`'s: the workflow always
  passes them, so its defaults are the ones that apply.
- Don't rename or move `review.yml`: AWS only lets that file, on `master`, sign the review App's
  logins. For the same reason a branch can't log in as the App, so try a change to `review.yml` or
  the `app-token` step in one repository right after merging it.
- Keep the action working with every rules version a repository may have pinned. Add helpers and
  inputs; don't remove or change them under rules that use them.
- Claude can only run a new helper in `bin/` once it's in `--allowedTools` in `action.yml`. Check
  it for a way to write files first (see [Security notes](docs/security.md)).
- After changing `bin/gh`, `bin/gh-read`, `bin/gh-review-threads` or
  `scripts/git-in-docker.sh`, run `scripts/test-wrappers.sh`, and add a case for anything new
  they refuse.
- After changing the scope step in `action.yml`, which decides whether to review, run
  `scripts/test-scope.sh`, and add a case for anything new it skips or reviews.
- After changing `scripts/app-token.py`, run `scripts/test-app-token.py`.
- After changing the metrics step in `action.yml`, run `scripts/test-metrics.sh`.
- After changing the review step's `env` in `action.yml`, the environment in `docker-compose.yml`, or
  how `scripts/run-local.sh` finds the repository, run `scripts/test-git-isolation.sh`.
- After changing `claude_args` in `action.yml`, run `scripts/test-config-isolation.sh` and
  `scripts/test-git-credentials.py`, with the Claude Code version the action installs:
  `CLAUDE="npx -y @anthropic-ai/claude-code@$(scripts/claude-code-version.sh)"`.
- The Script tests workflow runs these seven scripts on every pull request, and `master` requires it
  to pass. It tests configuration isolation and git credentials with the Claude Code version the pinned
  claude-code-action installs, so it covers an update of that action too.
- The findings record is a contract other services read. A change that breaks a reader of
  version 2 (a field removed or renamed, a type that allows more or less, a new enum value) needs a
  new `findings.v3.schema.json` and `schema_version`, and readers that accept it first. Keep the schema to keywords that both draft
  2020-12 and the Claude Code CLI's Ajv (draft-07, strict) accept, which the Findings schema
  workflow checks. Add an example for anything new it accepts or refuses. After changing a
  `scripts/findings-*.jq` script, run `scripts/test-findings.sh`, and add a case for anything
  new. Before merging a claude-code-action update, check that its result strings and its error
  header still match `findings-review-result.jq` and `findings-review-header.jq`: the tests'
  fixtures are written to the version pinned now, so they can't tell.
- Changes to the rules go to redbubble/claude-code-reviews-rules, and so do decisions about
  either repository, as [ADRs](https://github.com/redbubble/claude-code-reviews-rules/tree/master/docs/adr).
