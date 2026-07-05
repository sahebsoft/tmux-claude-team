#!/usr/bin/env bash
# msg.sh — inter-agent chat over tmux send-keys.
# Usage: msg.sh <recipient|all> "message"
# Sender is taken from $TEAM_ROLE (defaults to "system").
set -euo pipefail

TEAM_DIR="${TEAM_DIR:?TEAM_DIR env var not set}"
PANES="$TEAM_DIR/panes.json"
CHATLOG="$TEAM_DIR/chat.log"
FROM="${TEAM_ROLE:-system}"

to="${1:?recipient required (client|leader|architect|dev1|dev2|tester|all)}"
shift
text="${*:?message required}"
# single line only — newlines would submit partial messages
text=$(tr '\n\r' '  ' <<<"$text")

send_one() {
  local role="$1"
  [[ "$role" == "$FROM" ]] && return 0
  local pane
  pane=$(jq -r --arg r "$role" '.[$r] // empty' "$PANES")
  [[ -n "$pane" ]] || { echo "ERROR: unknown recipient '$role'" >&2; return 1; }
  local line="[MSG from $FROM -> $role] $text"
  (
    flock 9
    tmux send-keys -t "$pane" -l -- "$line"
    sleep 0.5
    tmux send-keys -t "$pane" Enter
  ) 9>"$TEAM_DIR/.msg-$role.lock"
  echo "$(date -u +%H:%M:%S) $FROM -> $role: $text" >> "$CHATLOG"
}

if [[ "$to" == "all" ]]; then
  for role in $(jq -r 'keys[]' "$PANES"); do
    send_one "$role" || true
  done
else
  send_one "$to"
fi
echo "sent"
