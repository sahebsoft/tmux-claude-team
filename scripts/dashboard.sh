#!/usr/bin/env bash
# dashboard.sh — generate a self-contained HTML report of a team run.
# Usage: dashboard.sh [project_dir]   -> writes <project_dir>/.team/dashboard.html
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(dirname "$SCRIPT_DIR")"
source "$SCRIPT_DIR/lib.sh"

PROJECT_DIR="${1:-$(last_run)}"
team_load "$PROJECT_DIR"
OUT="$TEAM_DIR/dashboard.html"

esc() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

idea=$(esc < "$TEAM_DIR/IDEA.md")
shopt -s nullglob; tfiles=("$TEAM_DIR/tickets"/TICKET-*.json); shopt -u nullglob
total="${#tfiles[@]}"
if [ "$total" -eq 0 ]; then done_n=0; else
  done_n=$(jq -rs '[.[] | select(.status=="done")] | length' "${tfiles[@]}")
fi
msgs=$(wc -l < "$TEAM_DIR/chat.log")
# supervisor health stats (empty-safe when no supervisor ran)
sup_nudges=$(grep -c "stall detected" "$TEAM_DIR/supervisor.log" 2>/dev/null || echo 0)
sup_relaunches=$(grep -c "— relaunching" "$TEAM_DIR/supervisor.log" 2>/dev/null || echo 0)
commits=$(git -C "$WORKSPACE" rev-list --count HEAD 2>/dev/null || echo 0)
sprint=$(jq -r '.sprint' "$CONFIG")
roster=$(jq -r '.roles | join(", ")' "$CONFIG")
first_ts=$(head -1 "$TEAM_DIR/chat.log" | awk '{print $1}')
last_ts=$(tail -1 "$TEAM_DIR/chat.log" | awk '{print $1}')
complete="in progress"
[ -f "$TEAM_DIR/PROJECT_COMPLETE" ] && complete="ACCEPTED ✅"

test_summary="(no python test suite found)"
if [ -d "$WORKSPACE/tests" ]; then
  test_summary=$( (cd "$WORKSPACE" && timeout 120 python3 -m unittest discover 2>&1 || true) | tail -3 | esc)
fi

{
cat <<EOF
<title>DevCo run — sprint $sprint</title>
<style>
  body{font-family:system-ui,sans-serif;margin:2rem auto;max-width:1100px;padding:0 1rem;color:#1a1a2e;background:#f7f7fb}
  h1{font-size:1.5rem} h2{font-size:1.1rem;margin-top:2rem;border-bottom:2px solid #d8d8e8;padding-bottom:.3rem}
  .cards{display:flex;flex-wrap:wrap;gap:1rem;margin:1rem 0}
  .card{background:#fff;border:1px solid #e2e2ee;border-radius:10px;padding:.9rem 1.3rem;min-width:120px}
  .card .v{font-size:1.5rem;font-weight:700} .card .k{font-size:.75rem;color:#666;text-transform:uppercase;letter-spacing:.05em}
  table{border-collapse:collapse;width:100%;background:#fff;font-size:.85rem}
  th,td{border:1px solid #e2e2ee;padding:.45rem .6rem;text-align:left;vertical-align:top}
  th{background:#ececf5} tr:nth-child(even) td{background:#fafaff}
  .st{padding:.1rem .5rem;border-radius:99px;font-size:.75rem;font-weight:600;white-space:nowrap}
  .st.done{background:#d9f2e3;color:#166534}.st.testing,.st.review{background:#fdf0d5;color:#92400e}
  .st.in_progress{background:#dbeafe;color:#1e40af}.st.todo{background:#e5e7eb;color:#374151}.st.blocked{background:#fde2e2;color:#991b1b}
  pre{background:#fff;border:1px solid #e2e2ee;border-radius:8px;padding:1rem;overflow-x:auto;font-size:.8rem}
  .chat{max-height:420px;overflow-y:auto}
  .who{font-weight:600;white-space:nowrap}
</style>
<h1>🏢 DevCo run report <small style="color:#666;font-weight:400">— $complete</small></h1>
<pre>$idea</pre>
<div class="cards">
  <div class="card"><div class="v">$done_n/$total</div><div class="k">tickets done</div></div>
  <div class="card"><div class="v">$sprint</div><div class="k">sprint</div></div>
  <div class="card"><div class="v">$commits</div><div class="k">commits</div></div>
  <div class="card"><div class="v">$msgs</div><div class="k">chat messages</div></div>
  <div class="card"><div class="v">$first_ts–$last_ts</div><div class="k">chat span (utc)</div></div>
  <div class="card"><div class="v">$sup_nudges</div><div class="k">stall nudges</div></div>
  <div class="card"><div class="v">$sup_relaunches</div><div class="k">agent relaunches</div></div>
</div>
<p><b>Team:</b> $roster</p>
<h2>Ticket board</h2>
<table><tr><th>ID</th><th>Title</th><th>Type</th><th>Assignee</th><th>Status</th><th>Comments</th></tr>
EOF

for f in $(ls "$TEAM_DIR/tickets"/TICKET-*.json 2>/dev/null | sort -t- -k2 -n); do
  jq -r '"<tr><td>\(.id)</td><td>\(.title)</td><td>\(.type)</td><td>\(.assignee)</td><td><span class=\"st \(.status)\">\(.status)</span></td><td>" +
         ([.comments[] | "<b>\(.author):</b> \(.text)"] | join("<br>")) + "</td></tr>"' "$f" \
    | sed -e 's/&amp;/\&/g' # jq already emits plain text; minimal handling
done

cat <<EOF
</table>
<h2>Test suite</h2>
<pre>$test_summary</pre>
<h2>Commits</h2>
<pre>$(git -C "$WORKSPACE" log --oneline 2>/dev/null | esc)</pre>
<h2>Chat timeline ($msgs messages)</h2>
<div class="chat"><table><tr><th>Time</th><th>From → To</th><th>Message</th></tr>
EOF

while IFS= read -r line; do
  ts=$(awk '{print $1}' <<<"$line")
  who=$(awk '{print $2" "$3" "$4}' <<<"$line" | sed 's/:$//')
  msg=$(cut -d' ' -f5- <<<"$line" | esc)
  echo "<tr><td>$ts</td><td class=who>$(esc <<<"$who")</td><td>$msg</td></tr>"
done < "$TEAM_DIR/chat.log"

echo "</table></div>"
echo "<p style='color:#888;font-size:.75rem'>generated $(date -u +"%Y-%m-%d %H:%M UTC") by tmux-claude-team</p>"
} > "$OUT"

echo "dashboard written: $OUT"
