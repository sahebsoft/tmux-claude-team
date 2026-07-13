#!/usr/bin/env bash
# ticket.sh — minimal JSON ticket system (mini-Jira) for the tmux claude team.
# Tickets live in $TEAM_DIR/tickets/TICKET-<n>.json
set -euo pipefail

TEAM_DIR="${TEAM_DIR:?TEAM_DIR env var not set}"
TICKETS="$TEAM_DIR/tickets"
LOCK="$TEAM_DIR/.tickets.lock"
COUNTER="$TEAM_DIR/.ticket-counter"
mkdir -p "$TICKETS"

VALID_STATUS="todo in_progress review testing done blocked"

now() { date -u +"%Y-%m-%dT%H:%M:%SZ"; }

usage() {
  cat <<'EOF'
Usage:
  ticket.sh create --title "T" --desc "D" [--type feature|bug|task] [--priority high|medium|low] [--assignee WHO] [--reporter WHO]
  ticket.sh list [--status S] [--assignee A]
  ticket.sh show TICKET-N
  ticket.sh assign TICKET-N WHO
  ticket.sh status TICKET-N (todo|in_progress|review|testing|done|blocked)
  ticket.sh comment TICKET-N AUTHOR "text"
  ticket.sh board
EOF
  exit 1
}

tfile() {
  local id="$1"
  [[ "$id" =~ ^TICKET-[0-9]+$ ]] || { echo "ERROR: bad ticket id '$id' (expected TICKET-N)" >&2; exit 1; }
  local f="$TICKETS/$id.json"
  [[ -f "$f" ]] || { echo "ERROR: $id not found" >&2; exit 1; }
  echo "$f"
}

cmd="${1:-}"; shift || usage

case "$cmd" in
  create)
    title="" desc="" type="task" priority="medium" assignee="unassigned" reporter="${TEAM_ROLE:-system}"
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --title) title="$2"; shift 2;;
        --desc) desc="$2"; shift 2;;
        --type) type="$2"; shift 2;;
        --priority) priority="$2"; shift 2;;
        --assignee) assignee="$2"; shift 2;;
        --reporter) reporter="$2"; shift 2;;
        *) echo "ERROR: unknown flag $1" >&2; exit 1;;
      esac
    done
    [[ -n "$title" ]] || { echo "ERROR: --title required" >&2; exit 1; }
    (
      flock 9
      n=$(( $(cat "$COUNTER" 2>/dev/null || echo 0) + 1 ))
      echo "$n" > "$COUNTER"
      id="TICKET-$n"
      jq -n --arg id "$id" --arg title "$title" --arg desc "$desc" --arg type "$type" \
            --arg priority "$priority" --arg assignee "$assignee" --arg reporter "$reporter" --arg ts "$(now)" \
        '{id:$id, title:$title, desc:$desc, type:$type, priority:$priority, status:"todo",
          assignee:$assignee, reporter:$reporter, created:$ts, updated:$ts, comments:[]}' \
        > "$TICKETS/$id.json"
      echo "$id created (assignee: $assignee)"
    ) 9>"$LOCK"
    ;;

  list)
    fstatus="" fassignee=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --status) fstatus="$2"; shift 2;;
        --assignee) fassignee="$2"; shift 2;;
        *) shift;;
      esac
    done
    found=0
    for f in $(ls "$TICKETS"/TICKET-*.json 2>/dev/null | sort -t- -k2 -n); do
      line=$(jq -r --arg s "$fstatus" --arg a "$fassignee" \
        'select(($s=="" or .status==$s) and ($a=="" or .assignee==$a)) |
         "\(.id)\t[\(.status)]\t\(.assignee)\t\(.priority)\t\(.title)"' "$f")
      [[ -n "$line" ]] && { echo -e "$line"; found=1; }
    done
    [[ $found -eq 0 ]] && echo "(no tickets match)"
    ;;

  show)
    jq . "$(tfile "${1:?ticket id required}")"
    ;;

  assign)
    f=$(tfile "${1:?ticket id required}"); who="${2:?assignee required}"
    ( flock 9
      jq --arg w "$who" --arg ts "$(now)" '.assignee=$w | .updated=$ts' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    ) 9>"$LOCK"
    echo "$1 assigned to $who"
    ;;

  status)
    f=$(tfile "${1:?ticket id required}"); st="${2:?status required}"
    grep -qw "$st" <<<"$VALID_STATUS" || { echo "ERROR: invalid status '$st' (valid: $VALID_STATUS)" >&2; exit 1; }
    ( flock 9
      jq --arg s "$st" --arg ts "$(now)" '.status=$s | .updated=$ts' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    ) 9>"$LOCK"
    echo "$1 -> $st"
    ;;

  comment)
    f=$(tfile "${1:?ticket id required}"); author="${2:?author required}"; text="${3:?text required}"
    ( flock 9
      jq --arg a "$author" --arg t "$text" --arg ts "$(now)" \
        '.comments += [{author:$a, text:$t, at:$ts}] | .updated=$ts' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    ) 9>"$LOCK"
    echo "comment added to $1"
    ;;

  board)
    echo "=== BOARD $(now) ==="
    # NB: guard the globs — with zero tickets, `jq ... TICKET-*.json || echo 0`
    # prints "0" from the empty slurp AND "0" from the fallback ("(0\n0)" bug).
    shopt -s nullglob; tfiles=("$TICKETS"/TICKET-*.json); shopt -u nullglob
    for st in todo in_progress review testing blocked done; do
      if [ "${#tfiles[@]}" -eq 0 ]; then count=0; else
        count=$(jq -rs --arg s "$st" '[.[] | select(.status==$s)] | length' "${tfiles[@]}")
      fi
      echo "--- $st ($count)"
      for f in $(ls "$TICKETS"/TICKET-*.json 2>/dev/null | sort -t- -k2 -n); do
        jq -r --arg s "$st" 'select(.status==$s) | "  \(.id) [\(.assignee)] \(.title)"' "$f"
      done
    done
    total="${#tfiles[@]}"
    if [ "$total" -eq 0 ]; then done_n=0; else
      done_n=$(jq -rs '[.[] | select(.status=="done")] | length' "${tfiles[@]}")
    fi
    echo "=== $done_n/$total done ==="
    ;;

  *) usage;;
esac
