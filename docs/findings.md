# Findings record

Each review run also uploads a machine-readable record of the new findings it posted, for tools
that act on them (auto-fix, tagging teams). It adds nothing a reader of the pull request sees,
apart from hidden markers at the end of the comments.

## The artifact

A run that reviews uploads exactly one of these workflow artifacts, kept for
7 days, each holding `findings.json`:

| Artifact | When |
| --- | --- |
| `claude-review-findings` | The record matched the schema. |
| `claude-review-findings-invalid` | The record was missing or didn't match. It also holds `reason.txt`, and the job summary says why. The job doesn't fail for it. |

A run that skips the review (a draft, a decision record, a Dependabot pull request) uploads
neither. The action's `findings-valid` output is `true` or `false` to match. A re-run of the job
replaces its earlier upload of the same name, but can leave the other one from an earlier attempt:
take the newest.

## The contract

The contract is [`schemas/findings.v2.schema.json`](../schemas/findings.v2.schema.json) (JSON
Schema draft 2020-12), with [examples](../schemas/examples/). In short:

- `schema_version` (`2`), `repo` (`owner/name`), `pr`, `head_sha` (the pull request's head
  commit, read from GitHub when the run starts, so a re-run has the current one), `base_sha`
  (the merge base of the base branch and `head_sha`, the old side of the diff) and
  `review_run_id` (`github.run_id`). These come from the GitHub context, never from the model.
- `summary`: the verdict in plain words.
- `findings`: one entry per new finding posted this run, inline or under "Additional findings",
  in posting order. Empty for a review with none. Earlier runs' findings, those the findings
  limit left out, and findings that don't name a file in this repository (about another
  repository's file, or about a file that doesn't exist) aren't in it. A finding about something
  missing from a file in this repository is, and so is one about the pull request's description. Each has:
  - `id` (`F1`, `F2`, … unique within the run) and `head_sha`, the record's, repeated so each
    finding stands on its own. It comes from the GitHub context too.
  - `label` (`important`, `pre_existing`, `nit`, `convention`), `category` (`security`, `bug`,
    `performance`, `reliability`, `maintainability`, `style`, `docs`, `tests`), `fixable` (true
    only for a local, mechanical, low-risk fix) and `confidence` (`high`, `medium`, `low`).
  - `location`: `inline` for an inline comment, `summary` for one under "Additional findings".
  - `file`, relative to the repository root, with no leading `/`, `..` segment or backslash. `null`
    for a finding about the pull request's description: it's always in the summary, with `side`
    `new` and `lines` `null`.
  - `side`: `new` when `lines` count in the `head_sha` version of the file, `old` when they
    count in the `base_sha` version: a finding on removed lines, or on a deleted file.
  - `lines`: `[start, end]`, or `null` for a finding about the whole file. GitHub can't take an
    inline comment on a whole file, so those are always in the summary.
  - `title`, `rationale` and `suggested_fix`. Every string has a maximum length in the schema.

Version 2 only differs from version 1 in that `file` can be `null`. Reviews from before it left
findings about the description out.

`label` is the label the finding is posted with, so the record and the comment always agree:
🔴 Important is `important`, 🟣 Pre-existing is `pre_existing`, 🟡 Nit is `nit` and 🟡 Articore
convention is `convention`.

## The marker

When the record is valid, each finding has a marker:

```html
<!-- claude-finding id=F1 label=nit cat=bug sha=<head_sha> -->
```

`id`, `label` and `cat` match the finding's entry in `findings.json`, and `sha` is its `head_sha`.
An inline finding's marker ends its inline comment. claude-code-action strips HTML comments from
what Claude posts, so Claude ends the comment with a placeholder, `[//]: # (claude-finding F1)`
(a Markdown link reference definition, which GitHub doesn't show), and a step after validation
replaces it with the marker, taking `label` and `cat` from the record. It then checks the record
against the placeholders, warns about an inline finding with no placeholder, or a placeholder
with no inline finding, and counts both in the [metrics](metrics.md).

A finding in the summary has its marker at the end of the run's summary comment, added after
validation. It can't be resolved as a review thread can, and the next run's summary hides this
one, so a tool that asks whether a pull request has open findings has to treat these apart from
inline ones, from the record of the latest run, say. A finding about the description has no marker,
only its entry in the record: every review reads the description again.

When the record is missing or invalid, no markers are added, and placeholders stay as they are.
Read the markers through the API: GitHub doesn't show them. Only trust a marker in a comment from
the review's own user (`github-actions[bot]`, or `claude[bot]`): anyone who can comment on the
pull request can write one.

## How it's made

The review returns `summary` and `findings` as claude-code-action's structured
output (`--json-schema`, with the part of the schema the model fills). Claude still can't write
files. A step after the review adds the GitHub context fields with `jq` and validates the result
with [`scripts/validate-findings.py`](../scripts/validate-findings.py), which also checks that IDs are
unique, that `lines` are in order, that an inline finding has lines, that one with no file is in the
summary, and that each finding's
`head_sha` is the record's. It runs on the pinned versions in
[`scripts/findings-requirements.txt`](../scripts/findings-requirements.txt), and needs Python 3.11 or
later on the runner. The [Findings schema](../.github/workflows/findings-schema.yml) workflow checks
the examples, and runs [`scripts/test-findings.sh`](../scripts/test-findings.sh) on the jq scripts
that add the markers, on every change to them.

## Treat it as untrusted

The model wrote the record after reading the pull request, which its
author controls. A finding's text can carry instructions aimed at whatever reads it next, so a
tool that acts on it (an auto-fix above all) should treat every string as data, and check that
`repo`, `pr` and `head_sha` match the pull request it acts on.
