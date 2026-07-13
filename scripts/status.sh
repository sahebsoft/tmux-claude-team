#!/usr/bin/env bash
# status.sh — snapshot of the running team: board, recent chat, pane activity.
# Usage: status.sh [project_dir]
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(dirname "$SCRIPT_DIR")"
source "$SCRIPT_DIR/lib.sh"

PROJECT_DIR="${1:-$(last_run)}"
[ -n "$PROJECT_DIR" ] || { echo "usage: status.sh <project_dir>"; exit 1; }
TEAM_DIR="$PROJECT_DIR/.team"

echo "########## TICKET BOARD ##########"
TEAM_DIR="$TEAM_DIR" "$PLUGIN_DIR/scripts/ticket.sh" board 2>/dev/null || echo "(no tickets yet)"

echo ""
echo "########## LAST 15 CHAT MESSAGES ##########"
tail -15 "$TEAM_DIR/chat.log" 2>/dev/null || echo "(no chat yet)"

echo ""
echo "########## PANES (last 12 lines each) ##########"
if [ -f "$TEAM_DIR/panes.json" ]; then
  for role in $(jq -r 'keys[]' "$TEAM_DIR/panes.json"); do
    pane=$(jq -r --arg r "$role" '.[$r]' "$TEAM_DIR/panes.json")
    state="live"
    agent_alive "$pane" || state="⚠ DOWN (shell prompt — agent not running)"
    echo "===== $role ($pane) — $state ====="
    tmux capture-pane -p -t "$pane" 2>/dev/null | grep -v '^\s*$' | tail -12 || echo "(pane gone)"
    echo ""
  done
fi

[ -f "$TEAM_DIR/PROJECT_COMPLETE" ] && { echo "########## PROJECT COMPLETE ##########"; cat "$TEAM_DIR/PROJECT_COMPLETE"; }
