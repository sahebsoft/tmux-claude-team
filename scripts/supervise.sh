#!/usr/bin/env bash
# supervise.sh — watch the team until the project completes.
# Nudges on stalls, relaunches crashed agents, requests periodic standups,
# and (if enabled) forwards key events to Telegram.
# Usage: supervise.sh [project_dir]
# Exit: 0 = PROJECT_COMPLETE, 2 = too many nudges (stuck), 3 = global timeout
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(dirname "$SCRIPT_DIR")"
source "$SCRIPT_DIR/lib.sh"

PROJECT_DIR="${1:-$(cat "$PLUGIN_DIR/.last-run" 2>/dev/null)}"
[ -n "$PROJECT_DIR" ] || { echo "usage: supervise.sh <project_dir>"; exit 1; }
team_load "$PROJECT_DIR"
LOG="$TEAM_DIR/supervisor.log"
STANDUP="$TEAM_DIR/STANDUP.md"

STALL_SECS="${TEAM_STALL_SECS:-300}"
MAX_NUDGES="${TEAM_MAX_NUDGES:-12}"
TIMEOUT="${TEAM_TIMEOUT:-3600}"
STANDUP_SECS="${TEAM_STANDUP_SECS:-600}"
POLL=20
TG_SCRIPT="${TEAM_TELEGRAM_SCRIPT:-$HOME/.claude/channels/telegram/send.sh}"
[ "${TEAM_TELEGRAM:-}" = "1" ] && TELEGRAM=true

say() { echo "$(date -u +%H:%M:%S) $*" | tee -a "$LOG"; }
tg()  { [ "$TELEGRAM" = "true" ] && [ -f "$TG_SCRIPT" ] && bash "$TG_SCRIPT" "🏢 DevCo: $*" >/dev/null 2>&1 || true; }

latest_activity() {
  find "$TEAM_DIR/tickets" "$TEAM_DIR/chat.log" "$WORKSPACE" \
    -not -path '*/.git/*' -printf '%T@\n' 2>/dev/null | sort -rn | head -1 | cut -d. -f1
}

# ---- forward notable chat events (client brief, delivery, accept/reject) ----
chat_lines=0
scan_chat() {
  local total new
  total=$(wc -l < "$TEAM_DIR/chat.log" 2>/dev/null || echo 0)
  [ "$total" -gt "$chat_lines" ] || { chat_lines=$total; return; }
  new=$(sed -n "$((chat_lines + 1)),${total}p" "$TEAM_DIR/chat.log")
  chat_lines=$total
  while IFS= read -r line; do
    case "$line" in
      *"Brief ready"*|*ACCEPTED*|*REJECTED*|*delivered*)
        say "event: $line"; tg "$line";;
    esac
  done <<<"$new"
}

# ---- forward new standup lines ----
standup_lines=0
scan_standup() {
  local total new
  total=$(wc -l < "$STANDUP" 2>/dev/null || echo 0)
  [ "$total" -gt "$standup_lines" ] || { standup_lines=$total; return; }
  new=$(sed -n "$((standup_lines + 1)),${total}p" "$STANDUP")
  standup_lines=$total
  while IFS= read -r line; do
    [ -n "$line" ] && { say "standup: $line"; tg "standup: $line"; }
  done <<<"$new"
}

# ---- crash detection: a role pane sitting at a bare shell = dead agent ----
declare -A dead_count
check_agents() {
  local role pane cmd
  for role in $(jq -r 'keys[]' "$TEAM_DIR/panes.json"); do
    pane=$(pane_of "$role")
    cmd=$(tmux display -p -t "$pane" '#{pane_current_command}' 2>/dev/null || echo GONE)
    case "$cmd" in
      bash|sh|zsh|dash|GONE)
        dead_count[$role]=$(( ${dead_count[$role]:-0} + 1 ))
        # require 2 consecutive sightings to avoid racing a normal restart
        if [ "${dead_count[$role]}" -ge 2 ]; then
          say "agent '$role' is down (pane cmd: $cmd) — relaunching"
          tg "agent '$role' crashed, relaunching it"
          "$SCRIPT_DIR/relaunch-agent.sh" "$role" "$PROJECT_DIR" >>"$LOG" 2>&1 \
            && say "agent '$role' relaunched" || say "relaunch of '$role' FAILED"
          dead_count[$role]=0
        fi;;
      *) dead_count[$role]=0;;
    esac
  done
}

start=$(date +%s)
nudges=0
last_standup=$start
chat_lines=$(wc -l < "$TEAM_DIR/chat.log" 2>/dev/null || echo 0)
standup_lines=$(wc -l < "$STANDUP" 2>/dev/null || echo 0)
say "supervisor started (stall=${STALL_SECS}s nudges<=$MAX_NUDGES timeout=${TIMEOUT}s standup=${STANDUP_SECS}s telegram=$TELEGRAM)"

while true; do
  now=$(date +%s)

  if [ -f "$TEAM_DIR/PROJECT_COMPLETE" ]; then
    say "PROJECT_COMPLETE detected — success"
    tg "PROJECT COMPLETE ✅ $(head -1 "$TEAM_DIR/PROJECT_COMPLETE")"
    exit 0
  fi

  if [ $((now - start)) -ge "$TIMEOUT" ]; then
    say "global timeout reached"
    tg "supervisor gave up: global timeout after ${TIMEOUT}s"
    exit 3
  fi

  scan_chat
  scan_standup
  check_agents

  # periodic standup request to the leader
  if [ $((now - last_standup)) -ge "$STANDUP_SECS" ]; then
    last_standup=$now
    TEAM_ROLE=system TEAM_DIR="$TEAM_DIR" "$SCRIPT_DIR/msg.sh" leader \
      "SYSTEM STANDUP: append exactly ONE line to \$TEAM_DIR/STANDUP.md: '<UTC time> | <done>/<total> tickets done | current focus | blockers or none'. Use ticket.sh board first. No reply needed, keep working after." \
      >/dev/null 2>&1 || say "standup request failed"
    say "standup requested"
  fi

  # stall detection
  last=$(latest_activity); last=${last:-$start}
  idle=$((now - last))
  if [ "$idle" -ge "$STALL_SECS" ]; then
    nudges=$((nudges + 1))
    if [ "$nudges" -gt "$MAX_NUDGES" ]; then
      say "exceeded $MAX_NUDGES nudges — giving up"
      tg "supervisor gave up: team stuck after $MAX_NUDGES nudges"
      exit 2
    fi
    say "stall detected (idle ${idle}s) — nudge #$nudges to leader"
    tg "stall: no activity ${idle}s, nudging leader (#$nudges)"
    TEAM_ROLE=system TEAM_DIR="$TEAM_DIR" "$SCRIPT_DIR/msg.sh" leader \
      "SYSTEM NUDGE #$nudges: no team activity for ${idle}s. Run ticket.sh board, read the tail of chat.log, find who is stuck and message them a direct next action. If everything is done, drive delivery/acceptance now." \
      >/dev/null 2>&1 || say "nudge send failed"
    sleep 60
  fi

  sleep $POLL
done
