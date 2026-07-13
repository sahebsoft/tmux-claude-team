#!/usr/bin/env bash
# lib.sh — shared helpers for the tmux-claude-team scripts.
# Callers either set PLUGIN_DIR/TEAM_DIR/WORKSPACE/SESSION themselves (start-team.sh)
# or call team_load <project_dir> to read them from .team/config.json.

# Durable home for run state (survives plugin cache updates).
TEAM_HOME="${TEAM_HOME:-$HOME/.claude-team}"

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
  VERIFY_SCRIPT=$(jq -r '.verify_script // empty' "$CONFIG")
}

# Most recent run dir: durable location first, then the legacy in-plugin file.
last_run() {
  cat "$TEAM_HOME/last-run" 2>/dev/null || cat "$PLUGIN_DIR/.last-run" 2>/dev/null
}

remember_run() {
  mkdir -p "$TEAM_HOME"
  echo "$1" > "$TEAM_HOME/last-run"
  echo "$1" > "$PLUGIN_DIR/.last-run" 2>/dev/null || true   # legacy readers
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

# Is a live (non-shell) process running in the pane? Shell prompt = dead agent.
agent_alive() {
  local pane="$1" cmd
  cmd=$(tmux display -p -t "$pane" '#{pane_current_command}' 2>/dev/null) || return 1
  case "$cmd" in
    bash|sh|zsh|dash|fish|ksh) return 1;;
    *) return 0;;
  esac
}

# type a literal line into a pane's Claude prompt and submit it
send_line() {
  local pane="$1"; shift
  tmux send-keys -t "$pane" -l -- "$*"
  sleep 0.6
  tmux send-keys -t "$pane" Enter
  sleep 0.5
}

# start claude in a pane that is sitting at a shell prompt.
# NOTE: the PATH prepend is expanded INSIDE the pane and must stay inside
# double quotes there — user PATHs routinely contain spaces (WSL mounts
# /mnt/c/Program Files/...) and an unquoted expansion word-splits, so `env`
# tries to execute a PATH fragment and claude never starts.
launch_agent() {
  local pane="$1" role="$2" model
  model=$(role_model "$role")
  tmux send-keys -t "$pane" \
    "cd '$WORKSPACE' && env TEAM_ROLE=$role TEAM_DIR='$TEAM_DIR' PATH=\"$PLUGIN_DIR/scripts:\$PATH\" claude --dangerously-skip-permissions --model $model" Enter
}

# Block until the Claude TUI in a pane is ready, auto-answering trust dialogs.
# Returns 1 (with the pane's last lines on stderr) when the launch failed —
# callers must NOT send prompts into an unready pane: with no TUI the text
# lands in bash and the "agent" silently becomes a syntax error.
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
    # Launch command already came back to a shell prompt -> claude died on start.
    # Give it a few polls (slow starts), then report the actual error.
    if [ $t -ge 8 ] && ! agent_alive "$pane"; then
      {
        echo "  ERROR: $role failed to launch (pane fell back to a shell). Last pane output:"
        grep -v '^\s*$' <<<"$cap" | tail -6 | sed 's/^/    | /'
      } >&2
      return 1
    fi
    sleep 2; t=$((t+2))
  done
  {
    echo "  ERROR: $role not ready after 90s. Last pane output:"
    tmux capture-pane -p -t "$pane" 2>/dev/null | grep -v '^\s*$' | tail -6 | sed 's/^/    | /'
  } >&2
  return 1
}

# Launch + verify, with one automatic retry. Success is the only way out with 0;
# on failure the caller decides (abort the whole start, or report a dead agent).
launch_agent_verified() {
  local pane="$1" role="$2" attempt
  for attempt in 1 2; do
    launch_agent "$pane" "$role"
    if ready_wait "$pane" "$role"; then
      return 0
    fi
    [ $attempt -eq 1 ] && echo "  retrying $role launch..." >&2
    # clear whatever half-state the pane is in before retrying
    tmux send-keys -t "$pane" C-c 2>/dev/null; sleep 1
    tmux send-keys -t "$pane" C-c 2>/dev/null; sleep 1
  done
  return 1
}
