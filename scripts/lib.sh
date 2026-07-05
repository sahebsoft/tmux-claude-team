#!/usr/bin/env bash
# lib.sh — shared helpers for the tmux-claude-team scripts.
# Callers either set PLUGIN_DIR/TEAM_DIR/WORKSPACE/SESSION themselves (start-team.sh)
# or call team_load <project_dir> to read them from .team/config.json.

team_load() {
  PROJECT_DIR="${1:?project dir required}"
  PROJECT_DIR="$(cd "$PROJECT_DIR" && pwd)"
  TEAM_DIR="$PROJECT_DIR/.team"
  CONFIG="$TEAM_DIR/config.json"
  [ -f "$CONFIG" ] || { echo "ERROR: $CONFIG not found (is this a team project dir?)" >&2; exit 1; }
  PLUGIN_DIR=$(jq -r '.plugin_dir' "$CONFIG")
  WORKSPACE=$(jq -r '.workspace' "$CONFIG")
  SESSION=$(jq -r '.session' "$CONFIG")
  TELEGRAM=$(jq -r '.telegram // false' "$CONFIG")
}

# dev1/dev2/... -> developer, tester2 -> tester, others map to themselves
base_role() {
  case "$1" in
    dev*) echo developer;;
    tester*) echo tester;;
    client|leader|architect) echo "$1";;
    *) echo unknown;;
  esac
}

role_model() { jq -r --arg r "$1" '.models[$r] // "sonnet"' "$CONFIG"; }

pane_of() { jq -r --arg r "$1" '.[$r] // empty' "$TEAM_DIR/panes.json"; }

# type a literal line into a pane's Claude prompt and submit it
send_line() {
  local pane="$1"; shift
  tmux send-keys -t "$pane" -l -- "$*"
  sleep 0.6
  tmux send-keys -t "$pane" Enter
  sleep 0.5
}

# start claude in a pane that is sitting at a shell prompt
launch_agent() {
  local pane="$1" role="$2" model
  model=$(role_model "$role")
  tmux send-keys -t "$pane" \
    "cd '$WORKSPACE' && env TEAM_ROLE=$role TEAM_DIR='$TEAM_DIR' PATH='$PLUGIN_DIR/scripts':\$PATH claude --dangerously-skip-permissions --model $model" Enter
}

# block until the Claude TUI in a pane is ready, auto-answering trust dialogs
ready_wait() {
  local pane="$1" role="$2" t=0 cap
  while [ $t -lt 90 ]; do
    cap=$(tmux capture-pane -p -t "$pane" 2>/dev/null || true)
    if grep -q "Do you trust the files" <<<"$cap"; then
      tmux send-keys -t "$pane" Enter; sleep 2; t=$((t+2)); continue
    fi
    if grep -qi "bypass permissions mode" <<<"$cap" && grep -qi "accept" <<<"$cap"; then
      tmux send-keys -t "$pane" "2"; sleep 1
      tmux send-keys -t "$pane" Enter; sleep 2; t=$((t+3)); continue
    fi
    if grep -Eq '\? for shortcuts|bypass permissions on' <<<"$cap"; then
      echo "  $role ready"
      return 0
    fi
    sleep 2; t=$((t+2))
  done
  echo "  WARNING: $role not confirmed ready after 90s (continuing anyway)"
  return 0
}
