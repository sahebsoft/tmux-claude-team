#!/usr/bin/env bash
# lib.sh — shared helpers for the claude-team scripts (herdr edition).
# The team lives as one labeled workspace inside the user's DEFAULT herdr
# session, so the whole company is visible right in their sidebar; every herdr
# call targets that session's API socket via hs(). Callers either set
# PLUGIN_DIR/TEAM_DIR/WORKSPACE/TEAM_SOCKET/TEAM_HWS themselves (start-team.sh)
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
  TEAM_SOCKET=$(jq -r '.socket' "$CONFIG")
  TEAM_HWS=$(jq -r '.herdr_workspace' "$CONFIG")
  WSLABEL=$(jq -r '.workspace_label // "claude-team"' "$CONFIG")
  TELEGRAM=$(jq -r '.telegram // false' "$CONFIG")
  VERIFY_SCRIPT=$(jq -r '.verify_script // empty' "$CONFIG")
}

# All herdr calls target the session recorded at team start (the default one).
hs() { HERDR_SOCKET_PATH="$TEAM_SOCKET" herdr "$@"; }

# Socket path of the user's default herdr session; empty when not running.
default_socket() {
  herdr session list --json 2>/dev/null \
    | jq -r '.sessions[] | select(.default and .running) | .socket_path' 2>/dev/null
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

# Full pane object as compact JSON, empty when the pane is gone.
pane_json() { hs pane get "$1" 2>/dev/null | jq -c '.result.pane // empty' 2>/dev/null; }

# herdr's integrated AI view of a pane: the claude integration reports each
# agent's live state, so we ask herdr instead of scraping the terminal.
#   idle|working|blocked|done|unknown -> a live agent, in that state
#   none                              -> pane exists but no agent detected (bare shell)
#   GONE                              -> pane no longer exists / session down
agent_status() {
  local j
  j=$(pane_json "$1")
  [ -n "$j" ] || { echo GONE; return; }
  jq -r 'if .agent then (.agent_status // "unknown") else "none" end' <<<"$j"
}

# What claude says it is doing right now (herdr captures the terminal title).
agent_activity() {
  local j
  j=$(pane_json "$1")
  [ -n "$j" ] || return 0
  jq -r '.terminal_title_stripped // empty' <<<"$j"
}

# Foreground process name in a pane ("bash", "claude", ...), GONE when the
# pane no longer exists. Ground truth under the agent-status layer.
pane_cmd() {
  local out
  out=$(hs pane process-info --pane "$1" 2>/dev/null) \
    || { echo GONE; return; }
  jq -r '.result.process_info.foreground_processes[0].name // "GONE"' <<<"$out" 2>/dev/null || echo GONE
}

# Is a live agent (or at least a non-shell process) running in the pane?
# herdr's agent detection is authoritative when it has picked the agent up;
# the process check covers the startup window before detection kicks in.
agent_alive() {
  case "$(agent_status "$1")" in
    idle|working|blocked|done|unknown) return 0;;
    GONE) return 1;;
  esac
  case "$(pane_cmd "$1")" in
    bash|sh|zsh|dash|fish|ksh|GONE) return 1;;
    *) return 0;;
  esac
}

# Last logical (unwrapped) lines of a pane — reliable to grep, unlike the
# wrapped visible screen.
pane_tail() {
  local pane="$1" n="${2:-40}"
  hs pane read "$pane" --source recent-unwrapped 2>/dev/null | tail -"$n"
}

# type a literal line into a pane's Claude prompt and submit it
send_line() {
  local pane="$1"; shift
  hs pane send-text "$pane" "$*" >/dev/null
  sleep 0.6
  hs pane send-keys "$pane" enter >/dev/null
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
  hs pane run "$pane" \
    "cd '$WORKSPACE' && env TEAM_ROLE=$role TEAM_DIR='$TEAM_DIR' PATH=\"$PLUGIN_DIR/scripts:\$PATH\" claude --dangerously-skip-permissions --model $model" >/dev/null
}

# Block until the Claude TUI in a pane is ready, auto-answering trust dialogs.
# Ready = herdr's agent detection reports a live agent (idle/working), or the
# TUI marker text appears. Returns 1 (with the pane's last lines on stderr)
# when the launch failed — callers must NOT send prompts into an unready pane:
# with no TUI the text lands in bash and the "agent" silently becomes a
# syntax error.
ready_wait() {
  local pane="$1" role="$2" t=0 cap
  while [ $t -lt 90 ]; do
    # herdr has detected a live agent past its dialogs -> ready.
    # (blocked/unknown fall through to the dialog-answering scrape below.)
    case "$(agent_status "$pane")" in
      idle|working|done) echo "  $role ready"; return 0;;
    esac
    cap=$(pane_tail "$pane" 40)
    if grep -q "Do you trust the files" <<<"$cap"; then
      hs pane send-keys "$pane" enter >/dev/null; sleep 2; t=$((t+2)); continue
    fi
    if grep -qi "bypass permissions mode" <<<"$cap" && grep -qi "accept" <<<"$cap"; then
      hs pane send-text "$pane" "2" >/dev/null; sleep 1
      hs pane send-keys "$pane" enter >/dev/null; sleep 2; t=$((t+3)); continue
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
    pane_tail "$pane" 40 | grep -v '^\s*$' | tail -6 | sed 's/^/    | /'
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
    hs pane send-keys "$pane" c-c >/dev/null 2>&1; sleep 1
    hs pane send-keys "$pane" c-c >/dev/null 2>&1; sleep 1
  done
  return 1
}
