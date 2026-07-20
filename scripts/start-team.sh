#!/usr/bin/env bash
# start-team.sh — spawn the DevCo simulated software company in herdr.
#
# Usage: start-team.sh "<project idea>" [project_dir] [--team r1,r2,...] [--telegram] [--verify <script>]
#   --team      comma list of roles (default: client,leader,architect,dev1,dev2,tester)
#               roles: client, leader, architect (optional), dev1..devN, tester[N]
#   --telegram  forward key events (brief/delivery/accept/standups/crashes) to Telegram
#   --verify    machine acceptance gate: a script/command the supervisor runs when
#               PROJECT_COMPLETE appears; nonzero exit REJECTS the completion and
#               sends the failure back to the leader (see supervise.sh)
#
# Env: TEAM_MODEL (default sonnet), TEAM_MODEL_<ROLE> per-role override (e.g.
#      TEAM_MODEL_LEADER=opus TEAM_MODEL_DEV2=haiku), TEAM_WORKSPACE (label of the
#      team's herdr workspace, default claude-team), TEAM_HOME (default
#      ~/.claude-team — where runs live)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(dirname "$SCRIPT_DIR")"
source "$SCRIPT_DIR/lib.sh"

IDEA="" PROJECT_DIR="" TEAM_CSV="client,leader,architect,dev1,dev2,tester" TELEGRAM=false VERIFY_SCRIPT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --team) TEAM_CSV="$2"; shift 2;;
    --telegram) TELEGRAM=true; shift;;
    --verify) VERIFY_SCRIPT="$2"; shift 2;;
    *) if [ -z "$IDEA" ]; then IDEA="$1"; elif [ -z "$PROJECT_DIR" ]; then PROJECT_DIR="$1"; else echo "unexpected arg: $1" >&2; exit 1; fi; shift;;
  esac
done
[ -n "$IDEA" ] || { echo "usage: start-team.sh \"<project idea>\" [project_dir] [--team r1,r2,...] [--telegram] [--verify <script>]"; exit 1; }
command -v herdr >/dev/null 2>&1 || { echo "ERROR: herdr not found on PATH (https://herdr.dev)" >&2; exit 1; }
# Runs live under TEAM_HOME, NOT inside the plugin dir — the plugin cache is
# replaced wholesale on every plugin update, which would orphan all run history.
PROJECT_DIR="${PROJECT_DIR:-$TEAM_HOME/runs/run-$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$PROJECT_DIR"; PROJECT_DIR="$(cd "$PROJECT_DIR" && pwd)"   # everything downstream needs absolute paths
WSLABEL="${TEAM_WORKSPACE:-claude-team}"
DEFAULT_MODEL="${TEAM_MODEL:-sonnet}"

IFS=',' read -r -a ROLES <<< "$TEAM_CSV"
grep -qw client <<<"${ROLES[*]}" && grep -qw leader <<<"${ROLES[*]}" \
  || { echo "ERROR: --team must include at least 'client' and 'leader'" >&2; exit 1; }
for r in "${ROLES[@]}"; do
  [ "$(base_role "$r")" != "unknown" ] || { echo "ERROR: unknown role '$r'" >&2; exit 1; }
done
HAS_ARCHITECT=false; grep -qw architect <<<"${ROLES[*]}" && HAS_ARCHITECT=true

TEAM_DIR="$PROJECT_DIR/.team"
WORKSPACE="$PROJECT_DIR/workspace"

echo "== DevCo starting =="
echo "project dir : $PROJECT_DIR"
echo "workspace   : $WSLABEL (in your default herdr session)   team: ${ROLES[*]}   telegram: $TELEGRAM"

# ---------- 1. project scaffolding ----------
mkdir -p "$TEAM_DIR/tickets" "$TEAM_DIR/roles" "$WORKSPACE"
echo "$IDEA" > "$TEAM_DIR/IDEA.md"
touch "$TEAM_DIR/chat.log" "$TEAM_DIR/STANDUP.md"
cp "$PLUGIN_DIR"/roles/*.md "$TEAM_DIR/roles/"
rm -f "$TEAM_DIR/PROJECT_COMPLETE"

ROSTER_STR=$(printf '`%s`, ' "${ROLES[@]}"); ROSTER_STR="${ROSTER_STR%, }"
sed "s|{{ROSTER}}|$ROSTER_STR|" "$PLUGIN_DIR/PROTOCOL.md" > "$TEAM_DIR/PROTOCOL.md"

if [ ! -d "$WORKSPACE/.git" ]; then
  git -C "$WORKSPACE" init -q
  git -C "$WORKSPACE" -c user.name=devco -c user.email=devco@local commit -q --allow-empty -m "DevCo project start"
fi

# per-role models (env TEAM_MODEL_<ROLE> beats TEAM_MODEL beats sonnet)
models_json="{"
for r in "${ROLES[@]}"; do
  up=$(tr '[:lower:]' '[:upper:]' <<<"$r")
  var="TEAM_MODEL_$up"
  models_json+="\"$r\":\"${!var:-$DEFAULT_MODEL}\","
done
models_json="${models_json%,}}"

if [ -n "$VERIFY_SCRIPT" ]; then
  # resolve to an absolute path when it is a file, so the supervisor can run it from anywhere
  [ -f "$VERIFY_SCRIPT" ] && VERIFY_SCRIPT="$(cd "$(dirname "$VERIFY_SCRIPT")" && pwd)/$(basename "$VERIFY_SCRIPT")"
fi

# ---------- 2. pre-trust the workspace so no dialogs block the agents ----------
CFG="$HOME/.claude.json"
if [ -f "$CFG" ]; then
  jq --arg ws "$WORKSPACE" '
    .bypassPermissionsModeAccepted = true
    | .projects[$ws] = ((.projects[$ws] // {}) + {hasTrustDialogAccepted: true, hasCompletedProjectOnboarding: true})
  ' "$CFG" > "$CFG.tmp" && mv "$CFG.tmp" "$CFG"
  echo "pre-trusted workspace in ~/.claude.json"
fi

# ---------- 3. team workspace in YOUR default herdr session ----------
# The company appears as one labeled workspace right in the session you look
# at every day — the agent sidebar shows every teammate with live states.
TEAM_SOCKET=$(default_socket)
if [ -z "$TEAM_SOCKET" ]; then
  echo "herdr is not running — starting a headless default server (attach any time with: herdr)"
  # setsid detaches the server from this process group, so the team survives
  # the launching terminal/agent session being torn down (SIGHUP on WSL/logind).
  if command -v setsid >/dev/null 2>&1; then
    setsid herdr server >/dev/null 2>&1 &
  else
    herdr server >/dev/null 2>&1 &
  fi
  for _ in $(seq 1 25); do
    TEAM_SOCKET=$(default_socket)
    [ -n "$TEAM_SOCKET" ] && break
    sleep 0.4
  done
  [ -n "$TEAM_SOCKET" ] || { echo "ERROR: could not start the default herdr server" >&2; exit 1; }
fi

# tear down a previous team workspace with the same label before recreating it
for wid in $(hs workspace list 2>/dev/null | jq -r --arg l "$WSLABEL" '.result.workspaces[] | select(.label==$l) | .workspace_id'); do
  echo "closing previous '$WSLABEL' workspace ($wid)"
  hs workspace close "$wid" >/dev/null 2>&1 || true
done

# every role gets its own labeled tab (full-size pane) inside the workspace
PANE_IDS=()
out=$(hs workspace create --cwd "$WORKSPACE" --label "$WSLABEL" --focus)
HWS=$(jq -r '.result.workspace.workspace_id' <<<"$out")
first_tab=$(jq -r '.result.tab.tab_id' <<<"$out")
PANE_IDS+=("$(jq -r '.result.root_pane.pane_id' <<<"$out")")

jq -n --arg pd "$PLUGIN_DIR" --arg proj "$PROJECT_DIR" --arg ws "$WORKSPACE" \
      --arg wl "$WSLABEL" --arg hws "$HWS" --arg sock "$TEAM_SOCKET" \
      --argjson tg "$TELEGRAM" --argjson models "$models_json" \
      --arg roles "$(IFS=,; echo "${ROLES[*]}")" --arg verify "$VERIFY_SCRIPT" \
  '{plugin_dir:$pd, project_dir:$proj, workspace:$ws, workspace_label:$wl,
    herdr_workspace:$hws, socket:$sock, telegram:$tg,
    sprint:1, roles:($roles|split(",")), models:$models}
   + (if $verify != "" then {verify_script:$verify} else {} end)' > "$TEAM_DIR/config.json"
CONFIG="$TEAM_DIR/config.json"

hs tab rename "$first_tab" "${ROLES[0]}" >/dev/null
for ((i=1; i<${#ROLES[@]}; i++)); do
  out=$(hs tab create --workspace "$HWS" --cwd "$WORKSPACE" --label "${ROLES[$i]}" --no-focus)
  PANE_IDS+=("$(jq -r '.result.root_pane.pane_id' <<<"$out")")
done
[ "${#PANE_IDS[@]}" -eq "${#ROLES[@]}" ] || { echo "ERROR: expected ${#ROLES[@]} panes, got ${#PANE_IDS[@]}"; exit 1; }

json="{"
for idx in "${!ROLES[@]}"; do
  role="${ROLES[$idx]}"; pane="${PANE_IDS[$idx]}"
  hs pane rename "$pane" "$role" >/dev/null
  json+="\"$role\":\"$pane\","
done
json="${json%,}}"
echo "$json" | jq . > "$TEAM_DIR/panes.json"
echo "panes: $(jq -c . "$TEAM_DIR/panes.json")"

# ---------- 4. launch claude in every pane (verified — abort on failure) ----------
# A dead pane must never receive a kickoff: the prompt would land in bash and the
# run would "start" with silent zombie agents. Fail loudly here instead.
for idx in "${!ROLES[@]}"; do
  launch_agent "${PANE_IDS[$idx]}" "${ROLES[$idx]}"
done

echo "waiting for agents to boot (herdr agent detection confirms each one)..."
failed=()
for idx in "${!ROLES[@]}"; do
  # first pass already launched; ready_wait verifies. One retry via verified relaunch.
  if ! ready_wait "${PANE_IDS[$idx]}" "${ROLES[$idx]}"; then
    echo "  retrying ${ROLES[$idx]} launch..."
    hs pane send-keys "${PANE_IDS[$idx]}" c-c >/dev/null 2>&1; sleep 1
    if ! launch_agent_verified "${PANE_IDS[$idx]}" "${ROLES[$idx]}"; then
      failed+=("${ROLES[$idx]}")
    fi
  fi
done
if [ "${#failed[@]}" -gt 0 ]; then
  echo "" >&2
  echo "ERROR: agent(s) failed to launch: ${failed[*]}" >&2
  echo "The '$WSLABEL' workspace is left in place for inspection (herdr sidebar)." >&2
  echo "Common cause on WSL: 'claude' not on PATH inside a non-login shell." >&2
  exit 1
fi

# ---------- 5. kickoff (leader first, client LAST so team is ready for the brief) ----------
COMMON="Read \$TEAM_DIR/PROTOCOL.md and your role file fully NOW, then follow them exactly. Work autonomously, never ask the human anything, never wait for human input."

kickoff_role() {
  local role="$1" pane text
  pane=$(pane_of "$role")
  case "$(base_role "$role")" in
    leader)    text="SYSTEM KICKOFF: You are 'leader' (role file \$TEAM_DIR/roles/leader.md). $COMMON Then wait for the client's brief.";;
    architect) text="SYSTEM KICKOFF: You are 'architect' (role file \$TEAM_DIR/roles/architect.md). $COMMON Then wait for the leader's design request.";;
    developer) text="SYSTEM KICKOFF: You are '$role', a developer (role file \$TEAM_DIR/roles/developer.md). $COMMON Then wait for ticket assignments.";;
    tester)    text="SYSTEM KICKOFF: You are '$role', QA (role file \$TEAM_DIR/roles/tester.md). $COMMON Then wait for tickets to reach testing.";;
    client)    text="SYSTEM KICKOFF: You are 'client' (role file \$TEAM_DIR/roles/client.md). $COMMON Then IMMEDIATELY read \$TEAM_DIR/IDEA.md, write \$TEAM_DIR/REQUIREMENTS.md and brief the leader as your role file says.";;
  esac
  send_line "$pane" "$text"
}

kickoff_role leader
for role in "${ROLES[@]}"; do
  [ "$role" = leader ] || [ "$role" = client ] || kickoff_role "$role"
done
sleep 3
kickoff_role client

echo ""
echo "== DevCo is running =="
echo "watch     : the '$WSLABEL' workspace in your herdr sidebar (one tab per teammate, live agent states) — run 'herdr' if not attached"
echo "monitor   : $PLUGIN_DIR/scripts/supervise.sh '$PROJECT_DIR'   (safe to re-run after a crash — it resumes)"
echo "board     : TEAM_DIR='$TEAM_DIR' $PLUGIN_DIR/scripts/ticket.sh board"
echo "dashboard : $PLUGIN_DIR/scripts/dashboard.sh '$PROJECT_DIR'"
remember_run "$PROJECT_DIR"
