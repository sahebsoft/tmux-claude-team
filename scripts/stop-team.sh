#!/usr/bin/env bash
# stop-team.sh — stop the DevCo herdr session (kills every agent pane).
set -uo pipefail
SESSION="${TEAM_SESSION:-claude-team}"
if herdr session stop "$SESSION" >/dev/null 2>&1; then
  herdr session delete "$SESSION" >/dev/null 2>&1 || true
  echo "session '$SESSION' stopped"
else
  echo "no session '$SESSION' running"
fi
