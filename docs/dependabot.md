# Reviewing Dependabot pull requests

Pull requests Dependabot opens are skipped by default. Most only change a version and a lockfile:
the repository's tests say more about an update than a review can, and a long lockfile diff
still costs a full review. To review them, add `review-dependabot`:

```yaml
        with:
          # ...the inputs as in the README's Usage
          review-dependabot: true
```

Dependabot's runs only get the secrets added under *Secrets and variables → Dependabot*, not the
Actions secrets, so add `REVIEW_APP_PRIVATE_KEY` there too, and `ATLASSIAN_CLIENT_SECRET` if you use
it (see [CI Bootstrapping](bootstrapping.md#3-add-the-secrets-to-both-organisations)). Without the
first, every Dependabot review fails.

The API keys aren't needed there: with `id-token: write`, GitHub gives Dependabot's runs an OIDC
token, so they use
[workload identity federation](configuration.md#workload-identity-federation) like any other run.

## Reviewing one pull request

Without the input, a person can ask for a review of one Dependabot pull request in two ways. Either
run is started by that person rather than Dependabot, so it gets the Actions secrets and needs none
under Dependabot. Dependabot's later pushes are skipped again: to review one, ask again.

| How | Needs | Check |
| --- | --- | --- |
| Convert the pull request to a draft, then mark it *Ready for review* | `ready_for_review` in the workflow's `types:`, as every automatic workflow from [Usage](../README.md#usage) has | `claude-review`, so a required check waits for the review |
| Add the `claude-review` label. To ask again, remove it and add it again | The label trigger: see [Asking for a review with the label](configuration.md#asking-for-a-review-with-the-label), or [Reviewing only when asked](configuration.md#reviewing-only-when-asked) for a workflow with nothing else | `claude-review-requested`, which doesn't hold up a merge, or `claude-review` in a label-only workflow |

Only a person marking it ready counts, not a bot. If the run fails with no Claude API credential,
the branch may be from before the workflow had `id-token: write`: the run uses the workflow in the
pull request's merge commit. Rebase the branch, then ask again.

## Pull requests someone else has pushed to

A Dependabot pull request that someone else has pushed to is reviewed as usual: the skip only
applies while every commit is Dependabot's own, signed by GitHub.

## Grouping updates

Fewer, larger Dependabot pull requests cost less to review and to test. Group them in
the repository's `.github/dependabot.yml`, for example every minor and patch update in one
weekly pull request:

```yaml
version: 2
updates:
  - package-ecosystem: bundler   # or npm, pip, github-actions, ...
    directory: /
    schedule:
      interval: weekly
    groups:
      minor-and-patch:
        update-types: [minor, patch]
```
