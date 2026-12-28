# Configuring the workflow

Each of these is a change to the workflows in [Usage](../README.md#usage), made through a pull request like any
other workflow change. If a repository has both, set the same inputs and permissions in each.

## Asking for a review with the label

With `claude-code-review-requested.yml` from [Usage](../README.md#usage), adding the `claude-review`
label to a pull request starts a review, even of a draft or a Dependabot pull request. To ask again,
remove the label and add it again.

- **Keep the `if:`.** Without it, any label starts a review.
- **Don't make its check, `claude-review-requested / review`, required.** It only reports when someone
  adds the label, so every other pull request would wait for it.
- **It never changes the `claude-review / review` check**, so it can't pass or hold up a merge that
  needs that one.
- **Any other label adds a skipped check** to the pull request. It's harmless.
- **It doesn't cancel a review that's running.** The new review waits for it to finish. A push that
  starts an automatic review cancels either.

## Reviewing only when asked

To review a pull request only when someone asks for it, add `claude-code-review-requested.yml` from
[Usage](../README.md#usage) without `claude-code-review.yml`.

A later push isn't reviewed until someone removes the label and adds it again. That includes a push
from the follow-up fixer, so its fixes aren't checked until then.

A required check needs `claude-code-review.yml`, where every push is reviewed.

## Splitting a workflow that has both triggers

Usage used to have both triggers in `claude-code-review.yml`, with `labeled` in its `types:`. That
still works, unless `claude-review / review` is a required check. For a required check, GitHub counts
only the newest run of each workflow file. Any label starts a newer run without that check, so GitHub
waits for it again and blocks the merge until the next push.

Split the workflow before making the check required:

1. In `claude-code-review.yml`, remove `labeled` from `types:`, and the job's `name:` and `if:`.
2. Add `claude-code-review-requested.yml` from [Usage](../README.md#usage), with the first file's
   `permissions:`, and its inputs under `with:` if it has any.

The checks keep their names, so branch protection doesn't change.

## Pinning the logic

The logic can't be pinned: call `review.yml` at `master`. AWS only lets the file on `master` sign the
review App's logins, so a run of any other commit or branch of it fails. We keep it working with
every rules version, so [pin the rules](#pinning-the-rules) to choose when a repository's reviews
change.

The actions `action.yml` uses are pinned to commit SHAs there.

## Pinning the rules

The rules follow `master` of redbubble/claude-code-reviews-rules by default, so a rule change
applies everywhere on the next review. To choose when your repository takes new rules, pin a
commit with `rules-ref`:

```yaml
    with:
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
are set in `action.yml` (see
[CI Bootstrapping](bootstrapping.md#6-claude-api-login-workload-identity-federation) for how they were
created). They're identifiers, not secrets. The rule only accepts OIDC tokens from
the redbubble and teepublic organisations. `id-token: write` gives no access to the repository,
but lets the job authenticate as the repository to anything that trusts its GitHub OIDC tokens,
such as a cloud role. Claude never gets it: see [Security notes](security.md).

**It's the only way to authenticate.** Without `id-token: write`, the review fails and no metrics
are sent. The same goes for runs GitHub gives no OIDC token to even with it, such as fork pull
requests'. Dependabot's runs do get one.

**A workflow that calls the action as a step** may still pass `anthropic-api-key` or
`datadog-api-key`. The action no longer has those inputs: GitHub warns about them on each run, and
they do nothing. They go when it [moves to the reusable workflow](#moving-from-the-action-step),
which fails to start if it's passed a secret it doesn't list.

## Choosing the model

The review uses the default set in [`action.yml`](../action.yml). To use another model, add
`model` with a model ID from [Anthropic's list of models](https://platform.claude.com/docs/en/models/overview):

```yaml
    with:
      model: <model ID>
```

**We don't recommend using anything less than Opus.** Smaller models may not follow all the review
rules, so findings or labels may be missing. Use the default unless you have a reason not to. The
action prints a warning if you choose a smaller model, but still runs the review.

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
    with:
      allowed-bots: ''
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

To switch, change `contents: read` to `contents: write`, in both workflows if the repository has
both. Keep `contents: read` if branch protection doesn't require resolved conversations, or if a
leaked token's push access matters more to you than clicking *Resolve* on fixed threads.

## The reusable workflow

The job in [Usage](../README.md#usage) calls [`review.yml`](../.github/workflows/review.yml), which
holds the runner, the timeout, the concurrency and the step that runs the action. A change to any of
those reaches every repository without a pull request there. Your workflow keeps the triggers, and the
permissions, which are the most the job's token gets.

- **The inputs on this page go under `with:`**, next to `uses:`.
- **Secrets are passed by name.** `secrets: inherit` doesn't work from TeePublic: GitHub only passes
  secrets that way within an organisation, or an enterprise, which we don't have. It would also
  give `review.yml` every secret the repository can read.
- **The checks are named `claude-review / review` and `claude-review-requested / review`**: your job,
  then the job in `review.yml`.

### Moving from the action step

A workflow with `steps:` that `uses: redbubble/claude-code-reviews` needs the App's private key, as
AWS only lets `review.yml` sign. It keeps working for now, but it stops when we delete the
`REVIEW_APP_PRIVATE_KEY` secret. That includes one pinned to a commit. To move:

1. Replace the job with the one in [Usage](../README.md#usage), keeping the repository's own triggers
   and permissions. Move its inputs under the job's `with:`, except `app-private-key`,
   `atlassian-client-secret`, `anthropic-api-key` and `datadog-api-key`. `id-token: write` has to be
   in the permissions.
2. If `claude-review` is a required check, rename it to `claude-review / review` in the branch
   protection rule or ruleset at the same time. Otherwise pull requests wait for a check that never
   reports.
