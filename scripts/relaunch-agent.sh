#!/usr/bin/env bash
# relaunch-agent.sh — bring a crashed agent back to life in its pane.
# Usage: relaunch-agent.sh <role> [project_dir]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(dirname "$SCRIPT_DIR")"
source "$SCRIPT_DIR/lib.sh"

ROLE="${1:?role required}"
PROJECT_DIR="${2:-$(last_run)}"
team_load "$PROJECT_DIR"

pane=$(pane_of "$ROLE")
[ -n "$pane" ] || { echo "ERROR: role '$ROLE' not in panes.json" >&2; exit 1; }

# pane itself gone? create a replacement and remap it
if ! tmux display -p -t "$pane" '#{pane_id}' >/dev/null 2>&1; then
  echo "pane $pane is gone — creating a new one for $ROLE"
  pane=$(tmux split-window -t "$SESSION:office" -c "$WORKSPACE" -P -F '#{pane_id}')
  tmux select-layout -t "$SESSION:office" tiled
  tmux select-pane -t "$pane" -T "$ROLE"
  jq --arg r "$ROLE" --arg p "$pane" '.[$r]=$p' "$TEAM_DIR/panes.json" > "$TEAM_DIR/panes.json.tmp" \
    && mv "$TEAM_DIR/panes.json.tmp" "$TEAM_DIR/panes.json"
fi

# if something is still running in the pane, try to end it (Ctrl-C twice exits claude)
cmd=$(tmux display -p -t "$pane" '#{pane_current_command}')
if [[ "$cmd" != @(bash|sh|zsh|dash) ]]; then
  tmux send-keys -t "$pane" C-c; sleep 1
  tmux send-keys -t "$pane" C-c; sleep 2
fi

# Verified launch: never send the recovery prompt into a pane that fell back to
# a shell — the text would execute as (broken) bash instead of briefing an agent.
if ! launch_agent_verified "$pane" "$ROLE"; then
  echo "ERROR: relaunch of '$ROLE' failed — claude did not come up in pane $pane" >&2
  exit 1
fi

rf="$(base_role "$ROLE")"
send_line "$pane" "SYSTEM RECOVERY: You are '$ROLE'. Your previous session crashed and you have been restarted. Read \$TEAM_DIR/PROTOCOL.md and \$TEAM_DIR/roles/$rf.md fully, then catch up: run ticket.sh board and 'tail -30 \$TEAM_DIR/chat.log'. Resume any of your tickets left in_progress/review, and message whoever was waiting on you. Follow the FULL ticket lifecycle from the protocol exactly (including the review stage before testing when an architect is on the roster). Work autonomously, never ask the human."
echo "$ROLE relaunched in pane $pane"
