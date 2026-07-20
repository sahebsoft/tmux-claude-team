#!/usr/bin/env bash
# status.sh — snapshot of the running team: board, recent chat, per-agent state.
# Agent states (idle/working/blocked) and current activity come straight from
# herdr's integrated agent detection.
# Usage: status.sh [project_dir]
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(dirname "$SCRIPT_DIR")"
source "$SCRIPT_DIR/lib.sh"

PROJECT_DIR="${1:-$(last_run)}"
[ -n "$PROJECT_DIR" ] || { echo "usage: status.sh <project_dir>"; exit 1; }
team_load "$PROJECT_DIR"

echo "########## TICKET BOARD ##########"
TEAM_DIR="$TEAM_DIR" "$PLUGIN_DIR/scripts/ticket.sh" board 2>/dev/null || echo "(no tickets yet)"

echo ""
echo "########## LAST 15 CHAT MESSAGES ##########"
tail -15 "$TEAM_DIR/chat.log" 2>/dev/null || echo "(no chat yet)"

echo ""
echo "########## AGENTS (state + last 12 lines each) ##########"
if [ -f "$TEAM_DIR/panes.json" ]; then
  for role in $(jq -r 'keys[]' "$TEAM_DIR/panes.json"); do
    pane=$(jq -r --arg r "$role" '.[$r]' "$TEAM_DIR/panes.json")
    st=$(agent_status "$pane")
    case "$st" in
      idle|working|blocked|done|unknown)
        activity=$(agent_activity "$pane")
        echo "===== $role ($pane) — $st${activity:+ — $activity} =====";;
      GONE)
        echo "===== $role ($pane) — ⚠ DOWN (pane gone) =====";;
      *)
        echo "===== $role ($pane) — ⚠ DOWN (no live agent — shell prompt) =====";;
    esac
    pane_tail "$pane" 40 | grep -v '^\s*$' | tail -12 || echo "(pane gone)"
    echo ""
  done
fi

[ -f "$TEAM_DIR/PROJECT_COMPLETE" ] && { echo "########## PROJECT COMPLETE ##########"; cat "$TEAM_DIR/PROJECT_COMPLETE"; }
