#!/usr/bin/env bash
# sprint.sh — send a change request to the running team and start a new sprint.
# Usage: sprint.sh "<change request>" [project_dir]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(dirname "$SCRIPT_DIR")"
source "$SCRIPT_DIR/lib.sh"

CHANGE="${1:?usage: sprint.sh \"<change request>\" [project_dir]}"
PROJECT_DIR="${2:-$(cat "$PLUGIN_DIR/.last-run" 2>/dev/null)}"
team_load "$PROJECT_DIR"

tmux has-session -t "$SESSION" 2>/dev/null \
  || { echo "ERROR: session '$SESSION' is not running — start-team.sh first" >&2; exit 1; }

sprint=$(jq -r '.sprint' "$CONFIG")
next=$((sprint + 1))

# archive the previous acceptance and bump the sprint counter
[ -f "$TEAM_DIR/PROJECT_COMPLETE" ] && mv "$TEAM_DIR/PROJECT_COMPLETE" "$TEAM_DIR/PROJECT_COMPLETE.sprint$sprint"
jq --argjson n "$next" '.sprint=$n' "$CONFIG" > "$CONFIG.tmp" && mv "$CONFIG.tmp" "$CONFIG"

cat >> "$TEAM_DIR/IDEA.md" <<EOF

## CHANGE REQUEST (sprint $next)
$CHANGE
EOF

TEAM_ROLE=system TEAM_DIR="$TEAM_DIR" "$SCRIPT_DIR/msg.sh" client \
  "SYSTEM CHANGE REQUEST: you (the client) now also want new things - read the 'CHANGE REQUEST (sprint $next)' section at the end of \$TEAM_DIR/IDEA.md, append the new numbered requirements to REQUIREMENTS.md, and brief the leader for a new sprint. On delivery, verify ALL requirements (old + new) before accepting." \
  >/dev/null

echo "sprint $next started: change request delivered to client"
echo "monitor: $SCRIPT_DIR/supervise.sh '$PROJECT_DIR'"
