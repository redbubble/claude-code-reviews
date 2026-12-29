#!/bin/bash
# Prints the Claude Code version that the claude-code-action pinned in action.yml installs, so
# local reviews and the tests run the version CI does without it being written down twice.
# With --sha, prints the pinned commit instead, which needs no network.
set -euo pipefail

action="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../action.yml"
die() {
  echo "claude-code-version.sh: $*" >&2
  exit 1
}

sha=$(grep -oE 'anthropics/claude-code-action@[0-9a-f]{40}' "$action" | cut -d@ -f2) || true
[[ $sha =~ ^[0-9a-f]{40}$ ]] || die "action.yml doesn't pin claude-code-action to one commit"
if [ "${1:-}" = --sha ]; then
  echo "$sha"
  exit
fi

run_ts=$(curl -fsSL --retry 3 --max-time 30 \
  "https://raw.githubusercontent.com/anthropics/claude-code-action/$sha/src/entrypoints/run.ts") \
  || die "couldn't read claude-code-action@$sha from GitHub"
version=$(sed -nE 's/^ *const claudeCodeVersion = "([0-9]+\.[0-9]+\.[0-9]+)";$/\1/p' <<< "$run_ts")
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
  || die "can't find the Claude Code version claude-code-action@$sha installs. Has its run.ts changed?"
echo "$version"
