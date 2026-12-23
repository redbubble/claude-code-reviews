# Configuring the workflow

Each of these is a change to the workflow in [Usage](../README.md#usage), made through a pull request like any
other workflow change.

## Asking for a review with the label

The workflow in [Usage](../README.md#usage) reviews automatically, and also when someone adds the
`claude-review` label, which reviews a draft or a Dependabot pull request too. To ask again, remove
the label and add it again. A workflow set up before this was in Usage needs two changes: `labeled`
in `types:`, and the job's `name:` and `if:`:

```yaml
on:
  pull_request:
    types: [opened, synchronize, ready_for_review, reopened, labeled]

jobs:
  claude-review:
    name: ${{ github.event.action == 'labeled' && 'claude-review-requested' || 'claude-review' }}
    if: github.event.action != 'labeled' || github.event.label.name == 'claude-review'
    # ...the rest of the job as in the README's Usage
```

Keep both lines. Without the `if:`, any label starts a review. Without the `name:`, any other label
passes a required `claude-review` check without a review, as GitHub counts a job its `if:` skips as
passed. With it:

- A review from the label reports as `claude-review-requested`, and never changes the
  `claude-review` check. So it doesn't hold up a merge that check already allows, such as a
  Dependabot pull request's. Don't make `claude-review-requested` required: it only reports when
  someone adds the label.
- Any other label adds a skipped check to the pull request, named after the whole `name:`
  expression, as GitHub doesn't evaluate it for a skipped job. It's harmless.
- Adding the label while an automatic review is running cancels that review. If `claude-review` is
  required, the pull request can't merge until that run is re-run, or a push starts another.

## Reviewing only when asked

To review a pull request only when someone asks for it, replace the `on:` block with a `labeled`
trigger, and skip every other label:

```yaml
on:
  pull_request:
    types: [labeled]

jobs:
  claude-review:
    if: github.event.label.name == 'claude-review'
    # ...the rest of the job as in the README's Usage
```

Add the `claude-review` label to a pull request to review it, draft or not. To review a later
push, remove the label and add it again. The `if:` matters: without it, adding any other label
starts a job that cancels a review in progress.

Don't make the `claude-review` check required with this workflow. GitHub counts a job its `if:`
skips as passed, so adding any other label to a pull request passes the check without a review.
A required check needs the workflow in [Usage](../README.md#usage), where every push is reviewed.

## Pinning the logic

`@master` runs the latest action on every review. To choose when the action changes, use a full
40-character commit SHA from this repository's `master` instead:

```yaml
      - uses: redbubble/claude-code-reviews@0123456789abcdef0123456789abcdef01234567
```

We keep the action working with every rules version, so most repositories leave this on
`master` and pin the rules instead.

Either way, the actions this one uses are pinned to commit SHAs in `action.yml`, so a pinned
commit of this action always runs the same code. Pinning the
[reusable workflow](#the-reusable-workflow-redbubble-only) doesn't do this: it calls the action
at `master` whatever commit of it you use.

A repository whose review job already has `id-token: write`, for example from workflow-level
`permissions:` for a deploy, switches to
[workload identity federation](#workload-identity-federation) on its first run with an action
commit that has it, and its `anthropic-api-key` is ignored from then on. That's as soon as it
reaches `master` for a repository on `master` or a caller of the reusable workflow, and when it
moves its pin for a pinned one. If the token exchange is refused, the review fails rather than
falling back to the key.

## Pinning the rules

The rules follow `master` of redbubble/claude-code-reviews-rules by default, so a rule change
applies everywhere on the next review. To choose when your repository takes new rules, pin a
commit with `rules-ref`:

```yaml
        with:
          # ...the inputs as in the README's Usage
          rules-ref: 0123456789abcdef0123456789abcdef01234567  # review baseline v0.11
```

Use the merge commit on `master` of the baseline version you want: the version is in the title of
`RULES.md` and in the commit message. Use the full 40-character SHA: a short one won't check out.
Say which version it is in a comment.

To update, change the SHA in a pull request. The review on that pull request uses the new rules,
so you see how they behave on your code before merging. To go back to following every change,
remove `rules-ref`. A pinned repository gets no rule changes until it updates, fixes included,
and nothing tells it a newer version exists.

## Workload identity federation

By default, the review authenticates to the Claude API with
[workload identity federation](https://platform.claude.com/docs/en/manage-claude/workload-identity-federation):
the workflow in [Usage](../README.md#usage) has `id-token: write`, and claude-code-action
exchanges the job's GitHub OIDC token for a short-lived Claude API token. There's no long-lived key
to leak or rotate, and no `ANTHROPIC_API_KEY` secret to pass.

That's all the setup: the Anthropic organisation, workspace, federation rule and service account
are set in `action.yml`. They're identifiers, not secrets. The rule only accepts OIDC tokens from
the redbubble and teepublic organisations. `id-token: write` gives no access to the repository,
but lets the job authenticate as the repository to anything that trusts its GitHub OIDC tokens,
such as a cloud role. Claude never gets it: see [Security notes](security.md). With the
[reusable workflow](#the-reusable-workflow-redbubble-only), it goes in the calling workflow's
permissions.

**An API key is still supported.** Pass `anthropic-api-key: ${{ secrets.ANTHROPIC_API_KEY }}`
and the review uses it on runs that GitHub gives no OIDC token to: possibly Dependabot's (see
[Reviewing Dependabot pull requests](dependabot.md)) and fork pull requests'. On every run that has
one, the key is ignored, and the run's log says so. A repository that reviews those kinds of run
keeps the key; one that doesn't can leave it out. Without `id-token: write`, the review uses the
key on every run, and with neither the review fails.

**A repository set up before federation** passes `anthropic-api-key` and has no
`id-token: write`. To switch, add it to the workflow's `permissions:`:

```yaml
permissions:
  contents: read
  pull-requests: write
  issues: read
  id-token: write
```

Then remove `anthropic-api-key` once the log of each kind of run your repository reviews says it
used workload identity federation.

## Choosing the model

The review uses `claude-opus-5-5`. To use another model, add `model` with a model ID:

```yaml
        with:
          # ...the inputs as in the README's Usage
          model: claude-sonnet-5-5
```

The value is pasted into `claude_args`, which the action splits into separate flags, so the
review fails unless it's a single model ID with no spaces or quotes. Otherwise it could add flags
such as a wider `--allowedTools`. A model ID that doesn't exist also fails the review rather than
falling back to the default.

## Limiting the findings

A review posts at most 5 new findings, of every severity together. Important findings come
first and are always posted, even past the limit; the rest fill what's left, most impactful
first. The summary says how many were left out. To set your own limit, add `max-findings`:

```yaml
        with:
          # ...the inputs as in the README's Usage
          max-findings: 8
```

It must be a number from 1 to 999, and it's a hard limit: Important findings still come first,
but no more than that are posted, even when that leaves some Important ones out. Rules versions
up to v0.14 ignore it and cap Nits at 5 instead. For local reviews, set
`CLAUDE_REVIEW_MAX_FINDINGS`.

## Reviewing pushes from a bot

claude-code-action refuses a run that a bot started, and a push from a GitHub App counts: its
`synchronize` event names the App's bot as the actor, and re-running the job keeps that actor.
The `allowed-bots` input lists the bot logins whose pushes are reviewed anyway. Its default is
the review's follow-up fixer App, `claude-code-review-org-handler`, so a fix it pushes gets a
fresh review, which hides the findings it fixed. To review no bot's pushes, set it empty:

```yaml
      - uses: redbubble/claude-code-reviews@master
        with:
          allowed-bots: ''
          # ...the other inputs as in the README's Usage
```

`'*'` isn't accepted: it would let any App that can push to the repository start a review.

## Resolving or minimising earlier findings

When a later push fixes an issue the review raised, the review closes its thread. How it closes it
depends on one permission in the workflow, and each repository chooses:

| | `contents: read` (the default in the README's Usage) | `contents: write` |
| --- | --- | --- |
| A fixed finding's thread | Stays open. Its first comment is hidden as *Resolved*, so it collapses on the PR. | Is resolved. |
| "Require conversation resolution before merging" | Each fixed thread still needs a person to resolve it before the PR can merge. | Fixed threads no longer block the merge. |
| If a prompt injection leaks the run's token | Whoever has it can comment on, label or edit pull requests in this repository until the job ends. | They can also push branches and commits to this repository until the job ends. |

GitHub won't resolve threads without `contents: write`. The review can't push with it: none of its
allowed tools write files or push. But it can read its own environment and post what it reads,
so a prompt injection in what it reviews (a PR description, a dependency's release notes, code
from another repository) could leak the token while the job runs.

To switch, change `contents: read` to `contents: write`. Keep `contents: read` if branch
protection doesn't require resolved conversations, or if a leaked token's push access matters
more to you than clicking *Resolve* on fixed threads.

## The reusable workflow (redbubble only)

The workflow in [Usage](../README.md#usage) is what we recommend everywhere. A repository in the **redbubble**
organisation can instead call [`review.yml`](../.github/workflows/review.yml), a reusable workflow
that holds the job: its runner, timeout, concurrency and which secrets the review uses. A change
to any of those, like adding a new secret, then reaches the repository without a pull request
there. The job in your workflow becomes:

```yaml
jobs:
  claude-review:
    uses: redbubble/claude-code-reviews/.github/workflows/review.yml@master
    secrets: inherit
    with:                   # optional: the inputs on this page, or `review-dependabot`
      model: claude-sonnet-5-5
```

Keep your `on:` and `permissions:` blocks: the permissions are the most the job's token gets.
The label triggers in [Asking for a review with the label](#asking-for-a-review-with-the-label) and
[Reviewing only when asked](#reviewing-only-when-asked) work the same way, with `name:` and `if:`
next to `uses:`.

Before you switch:

- **It's for redbubble repositories.** GitHub only passes secrets with `secrets: inherit` to a
  reusable workflow in the same organisation, or the same enterprise, which we don't have. A
  teepublic repository can still call it by listing each secret under `secrets:`, but then a new
  secret needs a pull request there anyway, and it gains little over the step. We recommend the
  step so a repository is set up the same way whichever organisation it's in: see
  redbubble/claude-code-reviews-rules' decision record on this.
- **`secrets: inherit` passes every secret the repository can read**, not only the review's.
  `review.yml` hands the action only the ones it uses, but a change to `review.yml` on `master`
  could read the rest. To pass only the review's, list them instead:

  ```yaml
      secrets:
        ANTHROPIC_API_KEY: ${{ secrets.ANTHROPIC_API_KEY }}   # only for runs with no OIDC token
        REVIEW_APP_PRIVATE_KEY: ${{ secrets.REVIEW_APP_PRIVATE_KEY }}
        ATLASSIAN_CLIENT_SECRET: ${{ secrets.ATLASSIAN_CLIENT_SECRET }}
        DATADOG_API_KEY: ${{ secrets.DATADOG_API_KEY }}
  ```

- **The check is named `claude-review / review`**: your job, then the job in `review.yml`. If
  `claude-review` is a required check, rename it in the branch protection rule or ruleset in the
  same change, or pull requests wait for a check that never reports.
- **It can't be pinned.** `review.yml@<SHA>` fixes the job, but it calls the action at `master`.
  To [pin the logic](#pinning-the-logic), call the action as a step.
