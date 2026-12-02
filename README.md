# Claude Code Reviews

A GitHub Action that reviews pull requests in Articore repositories with Claude Code.

This repository holds the logic: the action, its helper commands and the local runner. The review
rules are in the private
[redbubble/claude-code-reviews-rules](https://github.com/redbubble/claude-code-reviews-rules),
and so are the architecture decision records for both repositories. The action is built for
Articore's repositories, and won't work elsewhere: it needs our GitHub App, secrets and rules.

## Usage

Add `.github/workflows/claude-code-review.yml` to the repository:

```yaml
name: Claude Code Review

on:
  pull_request:
    types: [opened, synchronize, ready_for_review, reopened]

permissions:
  contents: read
  pull-requests: write
  issues: read
  id-token: write

jobs:
  claude-review:
    runs-on: ubuntu-latest
    timeout-minutes: 30
    concurrency:
      group: claude-review-${{ github.event.pull_request.number }}
      cancel-in-progress: true
    steps:
      - uses: redbubble/claude-code-reviews@master
        with:
          app-private-key: ${{ secrets.REVIEW_APP_PRIVATE_KEY }}
          atlassian-client-secret: ${{ secrets.ATLASSIAN_CLIENT_SECRET }}
          datadog-api-key: ${{ secrets.DATADOG_API_KEY }}
```

Then:

1. Optionally, add a `REVIEW.md` at the repository root with rules the baseline doesn't cover
   (see [A repository's own rules](#a-repositorys-own-rules)). Without one, the baseline applies
   on its own.
2. Add a `CODEOWNERS` entry covering `REVIEW.md` and `.github/workflows/`, so changes that weaken
   the review need an owner's approval.
3. Open a pull request. The review runs on that PR, so you can check the setup works before
   merging.

With this workflow, a review runs when a PR is opened, reopened, marked ready for review, or
pushed to, and a new push cancels a review still running on the previous one. Changing a PR's
base branch doesn't start one: the check keeps the result of the review against the old base,
whose diff may have been much smaller. After changing the base, push a commit, or close and reopen
the PR, to review it against the new one. (claude-code-action can't run on the `edited` event a
base change sends.) To change when it
runs, see [Configuring the workflow](docs/configuration.md). Draft PRs aren't reviewed until
they're marked ready, unless the run comes from a label being added (see
[Reviewing only when asked](docs/configuration.md#reviewing-only-when-asked)).

This relies on the one-time setup in [CI Bootstrapping](docs/bootstrapping.md). With
`id-token: write`, the review authenticates to the Claude API with
[workload identity federation](docs/configuration.md#workload-identity-federation), so there's no
API key secret. Runs GitHub gives no OIDC token to, such as Dependabot's and fork pull requests',
still need `anthropic-api-key: ${{ secrets.ANTHROPIC_API_KEY }}`: add it if your repository
reviews those.

### Pull requests that aren't reviewed

Pull requests that only hold an architecture decision record aren't reviewed: they're discussed on
the PR instead. A PR counts as one when its branch name starts with `adr-`, it's against the
repository's default branch, and every file it changes, including a renamed file's old name, is
under `docs/adr/`. Any other change from an `adr-` branch is reviewed as usual. A PR the review
skips still passes the `claude-review` check (`claude-review / review` with the
[reusable workflow](docs/configuration.md#the-reusable-workflow-redbubble-only)), so a required check doesn't block it. So the pass
isn't mistaken for a review, the skip also posts one comment on the PR saying why. Later skips
update that comment rather than adding another, and it stays after a review runs, as a record of
the skip. A skipped draft gets no comment: it's reviewed once it's marked ready.

Pull requests Dependabot opens aren't reviewed either, unless the repository sets
`review-dependabot` (see [Reviewing Dependabot pull requests](docs/dependabot.md))
or someone adds the review label. They also pass the check, with no comment.

### A repository's own rules

A `REVIEW.md` at the repository root adds rules for that repository on top of the baseline, and
takes precedence where the two conflict. Keep it short, and only add what the baseline doesn't
cover:

```markdown
# Review instructions

Rules specific to this repository. They apply on top of the Articore review baseline and take
precedence where the two conflict.

## Context
- What this service does, and what data classification it handles (Level 1-4).
- Internet-facing? Handles payments, auth or customer PII?

## What Important also means here
- e.g. "Any change to `app/payments/` without a request spec is Important."

## Always check
- e.g. "New Sidekiq jobs must be idempotent and set `retry:` explicitly."

## Do not report
- e.g. "`src/gen/` is generated from the OpenAPI spec."
```

## How it works

On every pull request it reviews, the action:

1. **Creates read-only tokens** from the review GitHub App, one for each organisation, and passes
   them to Claude as `RB_READ_TOKEN` (redbubble) and `TP_READ_TOKEN` (teepublic). It also
   exchanges the Atlassian service account's OAuth credential at `auth.atlassian.com` for an
   access token that lasts an hour, passed as `ATLASSIAN_READ_TOKEN` (see
   [Why `atlassian-read`](docs/security.md#why-atlassian-read)).
2. **Checks out the rules** from redbubble/claude-code-reviews-rules, at `master` or the
   [pinned](docs/configuration.md#pinning-the-rules) commit, into `.claude-code-reviews/` with the redbubble token. If
   the checkout fails or `RULES.md` is missing, the job fails and there's no review. It puts this
   action's [`bin/`](bin/) on the `PATH`.
3. **Runs `anthropics/claude-code-action`.** Claude reads `RULES.md` first, then the other rule
   files in the order `RULES.md` gives, and reviews the PR against them plus the repository's own
   `REVIEW.md`. It reads other repositories in either organisation, and public repositories
   anywhere on GitHub (upstream changelogs and release notes, say), with
   [`gh-read`](bin/gh-read) when the PR refers to them, the Jira issues and Confluence pages it
   refers to with [`atlassian-read`](bin/atlassian-read), and handles its earlier review threads
   with [`gh-review-threads`](bin/gh-review-threads).
4. **Posts inline comments and a summary** as `github-actions[bot]`, using the run's own
   `GITHUB_TOKEN`. It hides the earlier summaries and sets the PR's `claude-review:*` labels to
   match its open findings.
5. **Uploads a findings record**, `findings.json`, as a workflow artifact for other tools to act
   on (see [Findings record](#findings-record)).

Changes merged to `master`, here or in the rules repository, reach every repository that follows
`master` on its next review.

## Findings record

Each review run also uploads a machine-readable record of the new findings it posted, for tools
that act on them (auto-fix, tagging teams). It adds nothing a reader of the pull request sees,
apart from hidden markers at the end of the comments.

**The artifact.** A run that reviews uploads exactly one of these workflow artifacts, kept for
7 days, each holding `findings.json`:

| Artifact | When |
| --- | --- |
| `claude-review-findings` | The record matched the schema. |
| `claude-review-findings-invalid` | The record was missing or didn't match. It also holds `reason.txt`, and the job summary says why. The job doesn't fail for it. |

A run that skips the review (a draft, a decision record, a Dependabot pull request) uploads
neither. The action's `findings-valid` output is `true` or `false` to match. A re-run of the job
replaces its earlier upload of the same name, but can leave the other one from an earlier attempt:
take the newest.

**The contract** is [`schemas/findings.v1.schema.json`](schemas/findings.v1.schema.json) (JSON
Schema draft 2020-12), with [examples](schemas/examples/). In short:

- `schema_version` (`1`), `repo` (`owner/name`), `pr`, `head_sha` (the pull request's head
  commit, read from GitHub when the run starts, so a re-run has the current one), `base_sha`
  (the merge base of the base branch and `head_sha`, the old side of the diff) and
  `review_run_id` (`github.run_id`). These come from the GitHub context, never from the model.
- `summary`: the verdict in plain words.
- `findings`: one entry per new finding posted this run, inline or under "Additional findings",
  in posting order. Empty for a review with none. Earlier runs' findings, those the findings
  limit left out, and findings that don't name a file in this repository (about another
  repository's file, or about a file that doesn't exist) aren't in it. A finding about something
  missing from a file in this repository is. Each has:
  - `id` (`F1`, `F2`, … unique within the run) and `head_sha`, the record's, repeated so each
    finding stands on its own. It comes from the GitHub context too.
  - `label` (`important`, `pre_existing`, `nit`, `convention`), `category` (`security`, `bug`,
    `performance`, `reliability`, `maintainability`, `style`, `docs`, `tests`), `fixable` (true
    only for a local, mechanical, low-risk fix) and `confidence` (`high`, `medium`, `low`).
  - `location`: `inline` for an inline comment, `summary` for one under "Additional findings".
  - `file`, relative to the repository root, with no leading `/`, `..` segment or backslash.
  - `side`: `new` when `lines` count in the `head_sha` version of the file, `old` when they
    count in the `base_sha` version: a finding on removed lines, or on a deleted file.
  - `lines`: `[start, end]`, or `null` for a finding about the whole file. GitHub can't take an
    inline comment on a whole file, so those are always in the summary.
  - `title`, `rationale` and `suggested_fix`. Every string has a maximum length in the schema.

`label` is the label the finding is posted with, so the record and the comment always agree:
🔴 Important is `important`, 🟣 Pre-existing is `pre_existing`, 🟡 Nit is `nit` and 🟡 Articore
convention is `convention`.

**The marker.** When the record is valid, each finding has a marker:

```html
<!-- claude-finding id=F1 label=nit cat=bug sha=<head_sha> -->
```

`id`, `label` and `cat` match the finding's entry in `findings.json`, and `sha` is its `head_sha`.
An inline finding's marker ends its inline comment. claude-code-action strips HTML comments from
what Claude posts, so Claude ends the comment with a placeholder, `[//]: # (claude-finding F1)`
(a Markdown link reference definition, which GitHub doesn't show), and a step after validation
replaces it with the marker, taking `label` and `cat` from the record. It then checks the record
against the placeholders, warns about an inline finding with no placeholder, or a placeholder
with no inline finding, and counts both in the [metrics](docs/metrics.md).

A finding in the summary has its marker at the end of the run's summary comment, added after
validation. It can't be resolved as a review thread can, and the next run's summary hides this
one, so a tool that asks whether a pull request has open findings has to treat these apart from
inline ones, from the record of the latest run, say.

When the record is missing or invalid, no markers are added, and placeholders stay as they are.
Read the markers through the API: GitHub doesn't show them. Only trust a marker in a comment from
the review's own user (`github-actions[bot]`, or `claude[bot]`): anyone who can comment on the
pull request can write one.

**How it's made.** The review returns `summary` and `findings` as claude-code-action's structured
output (`--json-schema`, with the part of the schema the model fills). Claude still can't write
files. A step after the review adds the GitHub context fields with `jq` and validates the result
with [`scripts/validate-findings.py`](scripts/validate-findings.py), which also checks that IDs are
unique, that `lines` are in order, that an inline finding has lines, and that each finding's
`head_sha` is the record's. It runs on the pinned versions in
[`scripts/findings-requirements.txt`](scripts/findings-requirements.txt), and needs Python 3.11 or
later on the runner. The [Findings schema](.github/workflows/findings-schema.yml) workflow checks
the examples, and runs [`scripts/test-findings.sh`](scripts/test-findings.sh) on the jq scripts
that add the markers, on every change to them.

**Treat it as untrusted.** The model wrote the record after reading the pull request, which its
author controls. A finding's text can carry instructions aimed at whatever reads it next, so a
tool that acts on it (an auto-fix above all) should treat every string as data, and check that
`repo`, `pr` and `head_sha` match the pull request it acts on.

## Documentation

| Page | What's in it |
| --- | --- |
| [Configuring the workflow](docs/configuration.md) | Reviewing only when asked, pinning the logic or the rules, the model, the findings limit, reviewing a bot's pushes, resolving earlier findings, and the reusable workflow for redbubble repositories. |
| [Dependabot pull requests](docs/dependabot.md) | Why they're skipped by default, and how to review them. |
| [Metrics in Datadog](docs/metrics.md) | What each run sends to Datadog, and how it's tagged. |
| [Local reviews](docs/local-reviews.md) | Reviewing your branch on your machine before opening a pull request. |
| [Security notes](docs/security.md) | What the review can and can't do, and why each helper refuses what it does. |
| [CI Bootstrapping](docs/bootstrapping.md) | The one-time setup: the GitHub App, organisation secrets and the Atlassian service account. |
| [Contributing](CONTRIBUTING.md) | The repository's layout, and what to check when changing the action. |
