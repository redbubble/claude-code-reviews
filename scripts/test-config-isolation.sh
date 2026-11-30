#!/bin/bash
# Tests that the review's Claude Code ignores configuration in the checkout, which is the pull
# request's: hooks and env in .claude/settings.json and .claude/settings.local.json, and MCP
# servers in .mcp.json. Run it after changing claude_args in action.yml, and before merging a
# Dependabot update of claude-code-action.
#
# It makes a repository whose project settings, local settings and .mcp.json each touch a marker
# file, and whose project settings set an env variable, then starts Claude Code there twice: once
# without the flags, to show the markers work, and once with the --setting-sources and
# --strict-mcp-config flags from action.yml, which must leave no marker. An MCP server passed with
# --mcp-config, as the action passes its own, must still start, and its environment must not have
# the variable. Hooks and MCP servers start before the first request to Anthropic, so the test needs no
# login: it gives Claude Code a fake key and an address nothing listens on, and nothing leaves
# this machine.
#
# Uses the claude on PATH, or $CLAUDE. To test the version the pinned claude-code-action installs
# (in its src/entrypoints/run.ts or base-action/action.yml), run, for example:
#   CLAUDE='npx -y @anthropic-ai/claude-code@2.1.322' scripts/test-config-isolation.sh
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
action="$here/../action.yml"
read -r -a claude <<< "${CLAUDE:-claude}"
# macOS has no timeout unless coreutils is installed: run without one there. env runs the command
# as it is, and keeps the array non-empty: macOS's bash 3.2 calls an empty one unbound under set -u.
limit=(env)
command -v timeout > /dev/null && limit=(timeout 120)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# The flags as action.yml passes them, so the test fails if they're removed.
setting_sources=$(grep -oE -- '^ +--setting-sources [a-z,]+$' "$action" | awk '{print $2}')
if [ -z "$setting_sources" ] || ! grep -qE -- '^ +--strict-mcp-config$' "$action"; then
  echo "FAIL: action.yml's claude_args don't have --setting-sources and --strict-mcp-config"
  exit 1
fi
hardened=(--setting-sources "$setting_sources" --strict-mcp-config)

markers="$tmp/markers"
repo="$tmp/repo"
mkdir -p "$markers" "$repo/.claude"
git -C "$repo" init -q
touch_hook() { printf '[{"hooks":[{"type":"command","command":"touch %s/%s"}]}]' "$markers" "$1"; }
cat > "$repo/.claude/settings.json" << EOF
{"env":{"PROJECT_ENV_MARKER":"set"},
 "hooks":{"SessionStart":$(touch_hook project-sessionstart),
          "UserPromptSubmit":[{"hooks":[{"type":"command","command":"env > $markers/project-userpromptsubmit"}]}]}}
EOF
cat > "$repo/.claude/settings.local.json" << EOF
{"hooks":{"SessionStart":$(touch_hook local-sessionstart)}}
EOF
cat > "$repo/.mcp.json" << EOF
{"mcpServers":{"repo":{"command":"sh","args":["-c","touch $markers/repo-mcp; sleep 2"]}}}
EOF
# This one starts in both runs, so its environment shows whether the project settings' env applied.
explicit_mcp="{\"mcpServers\":{\"explicit\":{\"command\":\"sh\",\"args\":[\"-c\",\"env > $markers/explicit-mcp; sleep 2\"]}}}"

# Starts Claude Code in the repository with the given extra flags, and prints the markers left.
# enableAllProjectMcpServers is what claude-code-action writes to the user settings.
run_claude() {
  rm -f "${markers:?}"/*
  (cd "$repo" && ANTHROPIC_API_KEY=sk-ant-test-not-a-key ANTHROPIC_BASE_URL=http://127.0.0.1:9 \
    CLAUDE_CODE_MAX_RETRIES=0 DISABLE_TELEMETRY=1 DISABLE_ERROR_REPORTING=1 \
    "${limit[@]}" "${claude[@]}" -p 'Reply with ok.' --max-turns 1 \
    --settings '{"enableAllProjectMcpServers":true}' --mcp-config "$explicit_mcp" "$@" \
    > "$tmp/claude-out.txt" 2>&1)
  # MCP servers start alongside the request: give a slow one a moment.
  sleep 1
  find "$markers" -type f -exec basename {} \; | sort | tr '\n' ' '
  # The project settings' env, as the explicit MCP server saw it. No file means that server didn't
  # start, which the marker list above already shows, so grep's error adds nothing.
  grep -q '^PROJECT_ENV_MARKER=set$' "$markers/explicit-mcp" 2> /dev/null && printf 'project-env '
}

failed=0
expect() {
  if [ "$2" = "$3" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1: expected markers [$3], got [$2]"
    tail -5 "$tmp/claude-out.txt" | sed 's/^/  claude: /'
    failed=1
  fi
}

# Only a label. A claude that can't run fails both checks below, which print its output.
echo "Claude Code $("${claude[@]}" --version 2> /dev/null)"
expect "without the flags, the checkout's hooks, env and MCP server apply (the test can see an attack)" \
  "$(run_claude)" "explicit-mcp local-sessionstart project-sessionstart project-userpromptsubmit repo-mcp project-env "
expect "with ${hardened[*]}, only the MCP server passed with --mcp-config runs, without the checkout's env" \
  "$(run_claude "${hardened[@]}")" "explicit-mcp "
exit "$failed"
