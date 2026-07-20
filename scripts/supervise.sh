#!/usr/bin/env bash
# supervise.sh — watch the team until the project completes.
# Nudges on stalls, relaunches crashed agents, requests periodic standups,
# gates completion through the optional --verify acceptance script,
# and (if enabled) forwards key events to Telegram.
# Herdr's integrated agent detection drives the health checks: each pane
# reports its claude agent's live state (idle/working/blocked), so crash
# and stall decisions come from the agent layer, not terminal scraping.
# Safe to re-run after a crash: all state lives in files, so it resumes.
# Usage: supervise.sh [project_dir]
# Exit: 0 = PROJECT_COMPLETE (and verify passed, when configured)
#       2 = too many nudges (stuck)      3 = global timeout
#       4 = an agent is unrecoverable    5 = verify gate failed repeatedly
#       6 = another supervisor is already running for this project
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(dirname "$SCRIPT_DIR")"
source "$SCRIPT_DIR/lib.sh"

PROJECT_DIR="${1:-$(last_run)}"
[ -n "$PROJECT_DIR" ] || { echo "usage: supervise.sh <project_dir>"; exit 1; }
team_load "$PROJECT_DIR"
LOG="$TEAM_DIR/supervisor.log"
STANDUP="$TEAM_DIR/STANDUP.md"

# One supervisor per project — a second copy would double-nudge and double-relaunch.
exec 8>"$TEAM_DIR/.supervisor.lock"
flock -n 8 || { echo "another supervisor already runs for $PROJECT_DIR"; exit 6; }

STALL_SECS="${TEAM_STALL_SECS:-300}"
MAX_NUDGES="${TEAM_MAX_NUDGES:-12}"
TIMEOUT="${TEAM_TIMEOUT:-3600}"
STANDUP_SECS="${TEAM_STANDUP_SECS:-600}"
POLL=20
TG_SCRIPT="${TEAM_TELEGRAM_SCRIPT:-$HOME/.claude/channels/telegram/send.sh}"
[ "${TEAM_TELEGRAM:-}" = "1" ] && TELEGRAM=true

say() { echo "$(date -u +%H:%M:%S) $*" | tee -a "$LOG"; }
tg()  { [ "$TELEGRAM" = "true" ] && [ -f "$TG_SCRIPT" ] && bash "$TG_SCRIPT" "🏢 DevCo: $*" >/dev/null 2>&1 || true; }

# Desktop notification in the user's herdr session for terminal events —
# complete / gave up. Best-effort: silent when no default session runs.
notify() {
  local sock
  sock=$(default_socket)
  [ -n "$sock" ] || return 0
  HERDR_SOCKET_PATH="$sock" herdr notification show "🏢 DevCo [$WSLABEL]" --body "$*" >/dev/null 2>&1 || true
}

latest_activity() {
  find "$TEAM_DIR/tickets" "$TEAM_DIR/chat.log" "$WORKSPACE" \
    -not -path '*/.git/*' -printf '%T@\n' 2>/dev/null | sort -rn | head -1 | cut -d. -f1
}

# Is any agent of THIS team actively working right now (per herdr)? Scoped to
# the team's own herdr workspace — the session also holds the user's personal
# agents (and possibly other teams), which must never count as our activity.
team_working() {
  hs agent list 2>/dev/null \
    | jq -e --arg w "$TEAM_HWS" \
        '.result.agents[] | select(.workspace_id==$w and .agent_status=="working")' >/dev/null 2>&1
}

# "role=status role=status ..." for log lines.
team_states() {
  local role out=""
  for role in $(jq -r 'keys[]' "$TEAM_DIR/panes.json"); do
    out+="$role=$(agent_status "$(pane_of "$role")") "
  done
  echo "${out% }"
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
      *"Brief ready"*|*ACCEPTED*|*REJECTED*|*delivered*|*BLOCKED*|*blocked*)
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

# ---- crash detection: herdr no longer sees a live agent in a role's pane ----
# agent_status is the primary signal; the foreground-process check keeps us
# from racing a normal claude restart that herdr has not re-detected yet.
MAX_RELAUNCHES="${TEAM_MAX_RELAUNCHES:-3}"
declare -A dead_count relaunches
check_agents() {
  local role pane st cmd
  for role in $(jq -r 'keys[]' "$TEAM_DIR/panes.json"); do
    pane=$(pane_of "$role")
    st=$(agent_status "$pane")
    case "$st" in
      idle|working|blocked|done|unknown) dead_count[$role]=0; continue;;
    esac
    cmd=$(pane_cmd "$pane")
    case "$cmd" in
      bash|sh|zsh|dash|fish|ksh|GONE)
        dead_count[$role]=$(( ${dead_count[$role]:-0} + 1 ))
        # require 2 consecutive sightings to avoid racing a normal restart
        if [ "${dead_count[$role]}" -ge 2 ]; then
          relaunches[$role]=$(( ${relaunches[$role]:-0} + 1 ))
          if [ "${relaunches[$role]}" -gt "$MAX_RELAUNCHES" ]; then
            # Relaunch keeps failing — the environment is broken (bad PATH, expired
            # auth, ...). Looping forever just types prompts into bash; stop loudly.
            say "agent '$role' failed to relaunch $MAX_RELAUNCHES times — unrecoverable, giving up"
            say "last pane output for '$role':"
            pane_tail "$pane" 40 | grep -v '^\s*$' | tail -6 | sed 's/^/  | /' | tee -a "$LOG"
            tg "supervisor gave up: agent '$role' unrecoverable after $MAX_RELAUNCHES relaunches"
            notify "gave up: agent '$role' unrecoverable after $MAX_RELAUNCHES relaunches"
            exit 4
          fi
          say "agent '$role' is down (agent: $st, pane cmd: $cmd) — relaunching (attempt ${relaunches[$role]}/$MAX_RELAUNCHES)"
          tg "agent '$role' crashed, relaunching it"
          "$SCRIPT_DIR/relaunch-agent.sh" "$role" "$PROJECT_DIR" >>"$LOG" 2>&1 \
            && { say "agent '$role' relaunched"; relaunches[$role]=0; } \
            || say "relaunch of '$role' FAILED (${relaunches[$role]}/$MAX_RELAUNCHES)"
          dead_count[$role]=0
        fi;;
      *) dead_count[$role]=0;;
    esac
  done
}

# ---- machine acceptance gate (--verify): completion only counts if it passes ----
verify_rejections=0
MAX_VERIFY_REJECTIONS="${TEAM_MAX_VERIFY_REJECTIONS:-3}"
run_verify_gate() {
  [ -n "$VERIFY_SCRIPT" ] || return 0
  say "verify gate: running $VERIFY_SCRIPT"
  local out rc
  out=$( cd "$WORKSPACE" && timeout 600 bash -c "$VERIFY_SCRIPT" 2>&1 ); rc=$?
  if [ $rc -eq 0 ]; then
    say "verify gate PASSED"
    tg "verify gate passed ✅"
    return 0
  fi
  verify_rejections=$((verify_rejections + 1))
  say "verify gate FAILED (rc=$rc, rejection $verify_rejections/$MAX_VERIFY_REJECTIONS)"
  printf '%s\n' "$out" | tail -15 | sed 's/^/  | /' | tee -a "$LOG"
  tg "verify gate FAILED (rejection $verify_rejections) — completion rejected"
  if [ "$verify_rejections" -ge "$MAX_VERIFY_REJECTIONS" ]; then
    say "verify gate failed $MAX_VERIFY_REJECTIONS times — giving up"
    notify "gave up: verify gate failed $MAX_VERIFY_REJECTIONS times"
    exit 5
  fi
  # reject the completion: archive the marker and send the evidence to the leader
  mv "$TEAM_DIR/PROJECT_COMPLETE" "$TEAM_DIR/PROJECT_COMPLETE.rejected-$verify_rejections"
  local tail_out
  tail_out=$(printf '%s' "$out" | tail -5 | tr '\n\r"' '  '\''')
  TEAM_ROLE=system TEAM_DIR="$TEAM_DIR" "$SCRIPT_DIR/msg.sh" leader \
    "SYSTEM VERIFY GATE: completion REJECTED - the machine acceptance check failed (exit $rc). Output tail: $tail_out -- fix the failures, redeliver to the client, and only rewrite PROJECT_COMPLETE after the client re-accepts." \
    >/dev/null 2>&1 || say "verify rejection message failed"
  return 1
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
    if run_verify_gate; then
      say "PROJECT_COMPLETE detected — success"
      tg "PROJECT COMPLETE ✅ $(head -1 "$TEAM_DIR/PROJECT_COMPLETE")"
      notify "PROJECT COMPLETE ✅ $(head -1 "$TEAM_DIR/PROJECT_COMPLETE")"
      exit 0
    fi
    # gate rejected the completion — keep supervising the rework
  fi

  if [ $((now - start)) -ge "$TIMEOUT" ]; then
    say "global timeout reached"
    tg "supervisor gave up: global timeout after ${TIMEOUT}s"
    notify "gave up: global timeout after ${TIMEOUT}s"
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

  # stall detection: quiet files AND nobody working. herdr's agent states
  # cover the file check's blind spot — an agent deep in a long think writes
  # nothing for minutes, and nudging it mid-thought only derails it.
  last=$(latest_activity); last=${last:-$start}
  idle=$((now - last))
  if [ "$idle" -ge "$STALL_SECS" ]; then
    if team_working; then
      say "files quiet ${idle}s but an agent is still working — not a stall ($(team_states))"
    else
      nudges=$((nudges + 1))
      if [ "$nudges" -gt "$MAX_NUDGES" ]; then
        say "exceeded $MAX_NUDGES nudges — giving up"
        tg "supervisor gave up: team stuck after $MAX_NUDGES nudges"
        notify "gave up: team stuck after $MAX_NUDGES nudges"
        exit 2
      fi
      say "stall detected (idle ${idle}s, $(team_states)) — nudge #$nudges to leader"
      tg "stall: no activity ${idle}s, nudging leader (#$nudges)"
      TEAM_ROLE=system TEAM_DIR="$TEAM_DIR" "$SCRIPT_DIR/msg.sh" leader \
        "SYSTEM NUDGE #$nudges: no team activity for ${idle}s. Run ticket.sh board, read the tail of chat.log, find who is stuck and message them a direct next action. If everything is done, drive delivery/acceptance now." \
        >/dev/null 2>&1 || say "nudge send failed"
      sleep 60
    fi
  fi

  sleep $POLL
done
