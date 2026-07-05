#!/usr/bin/env bash
# stop-team.sh — kill the DevCo tmux session.
set -uo pipefail
SESSION="${TEAM_SESSION:-claude-team}"
tmux kill-session -t "$SESSION" 2>/dev/null && echo "session '$SESSION' stopped" || echo "no session '$SESSION' running"
