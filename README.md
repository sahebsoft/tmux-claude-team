# tmux-claude-team

A Claude Code plugin that simulates an entire software company inside tmux.
Six Claude Code agents — **client, leader, architect, dev1, dev2, tester** — each live
in their own tmux pane, chat with each other through `tmux send-keys`, and coordinate
work through a JSON ticket board (a mini-Jira). You give a project idea; the company
autonomously designs, implements, tests, and delivers it — the run ends when the
client formally accepts.

```
┌────────────┬────────────┬────────────┐
│   client   │   leader   │ architect  │   each pane = one Claude Code
├────────────┼────────────┼────────────┤   instance with a role prompt
│    dev1    │    dev2    │   tester   │
└────────────┴────────────┴────────────┘
```

## How it works

- **People** = tmux panes running `claude --dangerously-skip-permissions` with a role file.
- **Chat** = `msg.sh <role> "text"` types `[MSG from X -> Y] ...` into the recipient's
  Claude prompt via `tmux send-keys` (flock-serialized per pane) and logs to `chat.log`.
- **Jira** = `ticket.sh` — JSON files in `.team/tickets/`, statuses
  `todo → in_progress → testing → done` (+ `blocked`), comments, assignees, a board view.
- **Workflow**: client writes REQUIREMENTS.md → leader asks architect → architect writes
  ARCHITECTURE.md + TICKET_PLAN.md → leader creates & assigns tickets → devs implement and
  commit (scoped `git add`) → architect **code-reviews** (`review` column) → tester
  writes/runs tests, bounces failures back → leader delivers → client verifies every
  requirement and ACCEPTS → leader writes `PROJECT_COMPLETE`.
- **Autonomy**: `supervise.sh` watches file activity; if the team stalls it nudges the
  leader, **relaunches crashed agents**, requests periodic standups into `STANDUP.md`,
  and exits when `PROJECT_COMPLETE` appears. No human input anywhere.
- **Multi-sprint**: after acceptance, `sprint.sh "<change request>"` sends new scope to
  the client and the same company runs another sprint on the existing codebase.
- **Telegram watch mode**: `--telegram` forwards briefs, deliveries, accept/reject,
  standups, crashes, and stalls to your phone.

## Install

```bash
claude plugin marketplace add sahebsoft/tmux-claude-team
claude plugin install tmux-claude-team@tmux-claude-team-marketplace
```

(or from a local clone: `claude plugin marketplace add /path/to/tmux-claude-team`)

Requires: `tmux`, `jq`, `git`, Claude Code CLI logged in.

## Use

```
/tmux-claude-team:start Build a CLI expense tracker in Python with add/list/monthly summary
/tmux-claude-team:status
/tmux-claude-team:sprint Add CSV export and a delete command
/tmux-claude-team:dashboard
/tmux-claude-team:stop
```

Or directly:

```bash
scripts/start-team.sh "idea" [project_dir] [--team client,leader,dev1,tester] [--telegram]
scripts/supervise.sh  [project_dir]     # blocks until delivery (exit 0); nudges, crash-recovery, standups
scripts/sprint.sh "change request"      # new sprint on the same running team/codebase
scripts/status.sh     [project_dir]     # board + chat + pane snapshot
scripts/dashboard.sh  [project_dir]     # self-contained HTML run report
scripts/stop-team.sh                    # kill the session
tmux attach -t claude-team              # watch the office live
```

Environment knobs:
- `TEAM_MODEL` (default `sonnet`) and per-role `TEAM_MODEL_<ROLE>` (e.g. `TEAM_MODEL_LEADER=opus TEAM_MODEL_DEV2=haiku`)
- `TEAM_SESSION` (default `claude-team`)
- `TEAM_TIMEOUT` / `TEAM_STALL_SECS` / `TEAM_MAX_NUDGES` / `TEAM_STANDUP_SECS` for the supervisor
- `--team` roster must include `client` and `leader`; devs are `dev1..devN`, `architect` optional (no architect → review stage is skipped)

## Layout of a run

```
<project_dir>/
  .team/
    IDEA.md  REQUIREMENTS.md  TICKET_PLAN.md   # brief → requirements → plan
    PROTOCOL.md  roles/                         # the company handbook
    tickets/TICKET-*.json                       # the Jira
    chat.log  panes.json  supervisor.log
    PROJECT_COMPLETE                            # written on client acceptance
  workspace/                                    # the product (git repo)
```
