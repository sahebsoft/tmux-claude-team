#!/usr/bin/env bash
# stop-team.sh — close the DevCo workspace in the default herdr session
# (kills every agent pane). Also cleans up a legacy dedicated team session.
set -uo pipefail
WSLABEL="${TEAM_WORKSPACE:-claude-team}"
found=0

SOCK=$(herdr session list --json 2>/dev/null \
  | jq -r '.sessions[] | select(.default and .running) | .socket_path' 2>/dev/null)
if [ -n "$SOCK" ]; then
  for wid in $(HERDR_SOCKET_PATH="$SOCK" herdr workspace list 2>/dev/null \
      | jq -r --arg l "$WSLABEL" '.result.workspaces[] | select(.label==$l) | .workspace_id'); do
    HERDR_SOCKET_PATH="$SOCK" herdr workspace close "$wid" >/dev/null 2>&1 \
      && { echo "workspace '$WSLABEL' ($wid) closed"; found=1; }
  done
fi

# legacy (v0.4.0): the team used to run in its own named session
if herdr session stop "$WSLABEL" >/dev/null 2>&1; then
  herdr session delete "$WSLABEL" >/dev/null 2>&1 || true
  echo "legacy session '$WSLABEL' stopped"
  found=1
fi

[ "$found" -eq 1 ] || echo "no team workspace '$WSLABEL' found"
