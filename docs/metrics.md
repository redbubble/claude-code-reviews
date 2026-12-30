# Metrics in Datadog

Every run sends metrics to Datadog at the end of the job, including runs that skip a draft, a
Dependabot pull request or a decision record. They go to Articore's Datadog site, US1
(`api.datadoghq.com`).

## The API key

With `id-token: write` (as in [Usage](../README.md#usage)), Datadog gives the run an API key in
exchange for its GitHub OIDC token, so there's no secret to pass. Datadog's intake mappings
(*Organization Settings → Workload Identity Federation*) say which tokens it accepts: `pull_request`
runs in the redbubble and TeePublic organisations, including those Dependabot starts.
[CI Bootstrapping](bootstrapping.md#7-datadog-login-workload-identity-federation) has their exact
settings.

If Datadog doesn't give the run a key, no metrics are sent, and the end of the run's log says why.
The review itself isn't affected. The usual reasons:

- **A redbubble repository created before 15 July 2026.** GitHub names it in an older format, which
  the redbubble mapping doesn't accept. Switch it to the newer one, after checking that no cloud role
  or other login matches the old format:

  ```sh
  gh api -X PUT repos/redbubble/REPO/actions/oidc/customization/sub \
    -F use_default=true -F use_immutable_subject=true
  ```
- **A workflow file with another name.** The mappings only accept
  `.github/workflows/claude-code-review.yml` and `.github/workflows/claude-code-review-requested.yml`.
- **A self-hosted runner.** The mappings only accept GitHub-hosted ones.
- **A workflow without `id-token: write`**, so GitHub gives the run no OIDC token. The review
  fails too.

## What's sent

| Metric | Type | What it is |
| --- | --- | --- |
| `github.actions.claude_review.runs` | count | 1 per run |
| `github.actions.claude_review.duration.total` | distribution | Seconds from the job's start to the end of the last step |
| `github.actions.claude_review.billed_minutes` | count | The runner minutes GitHub bills for the job, estimated |
| `github.actions.claude_review.duration.claude` | distribution | Seconds Claude spent on the review |
| `github.actions.claude_review.cost_usd` | distribution | The review's cost, the same estimate as the cost line |
| `github.actions.claude_review.tokens` | count | Tokens, by `token_type`: `input`, `output`, `cache_write`, `cache_read` |
| `github.actions.claude_review.findings.markers_missing` | count | Inline findings in the [findings record](findings.md) whose inline comment has no placeholder |
| `github.actions.claude_review.findings.markers_extra` | count | Placeholders in inline comments with no inline finding in the record |

Every metric is tagged with `repo`, `model`, `trigger` (`auto`, `label` for a run from a label
being added, or `rerun`) and `outcome`: `success`, `failure`, `cancelled`, `not_started` (an
earlier step failed or the run was cancelled before the review started), `skipped_local_loop`, `skipped_draft`,
`skipped_dependabot` or `skipped_adr`. Once the pull request has been read, they're also tagged
with `author_type`, `bot` or `human`, for who opened it, and, for a bot, `bot` with its name
without `[bot]`, such as `bot:dependabot`. A human's login isn't sent. Skipped runs send `runs`, `duration.total` and `billed_minutes` only. The time
spent outside the review is `duration.total` minus `duration.claude`. The total leaves out the post-job cleanup
after the last step, usually 2 to 4 seconds. GitHub bills each job in whole minutes, rounded up,
so `billed_minutes` adds 3 seconds to the total before rounding up. It's a minute short for a job
that ends within a few seconds of a minute, and right for the rest.

A review that finishes without its [findings record](findings.md) counts as
`outcome:success`: the job passes, and only the record is missing. The two `findings.markers_*`
counts are only sent when the record is valid and the review's comments could be read, so a run
without them isn't a zero.

A review that fails after Claude returns a result, such as running out of turns, still sends its
cost, time and tokens, tagged `outcome:failure`. Runs cancelled during the review, or that fail
before Claude returns a result, send no cost, though Anthropic still charges for them. For the
real cost of all reviews, see the federation service account's usage in the Anthropic
Console.
