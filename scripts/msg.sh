#!/usr/bin/env bash
# msg.sh — inter-agent chat over the herdr socket API.
# Usage: msg.sh <recipient|all> "message"
# Sender is taken from $TEAM_ROLE (defaults to "system").
set -euo pipefail

TEAM_DIR="${TEAM_DIR:?TEAM_DIR env var not set}"
PANES="$TEAM_DIR/panes.json"
CHATLOG="$TEAM_DIR/chat.log"
FROM="${TEAM_ROLE:-system}"
# Always target the team's own herdr session, no matter who calls us
# (agents inherit the right socket, but the supervisor/user may not).
SOCKET=$(jq -r '.socket' "$TEAM_DIR/config.json")
hs() { HERDR_SOCKET_PATH="$SOCKET" herdr "$@"; }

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
    # herdr tracks the agent in each pane; refuse to type into a dead one —
    # the text would land in bash. The message still goes to chat.log, which
    # is exactly where the relaunched agent is told to catch up from.
    if hs pane get "$pane" 2>/dev/null | jq -e '.result.pane.agent' >/dev/null 2>&1; then
      hs pane send-text "$pane" "$line" >/dev/null
      sleep 0.5
      hs pane send-keys "$pane" enter >/dev/null
    else
      echo "WARN: '$role' has no live agent right now — message logged to chat.log; the supervisor will relaunch them and they will catch up" >&2
    fi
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
