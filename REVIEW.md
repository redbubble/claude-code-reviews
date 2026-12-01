# Review rules for this repository

Read with the Articore review rules: these add to them, and win where they conflict.

## Context

- This repository is a GitHub Action: `action.yml` runs the Claude Code review with
  `anthropics/claude-code-action`. Its own checks run on GitHub Actions, next to the action they
  check, and it has no Buildkite pipeline.

## Do not report

- A workflow under `.github/workflows/` that checks this repository's own files (the action, its
  scripts, schemas and examples), under "CI/CD platform": it belongs with the action, like the
  review workflow itself.
