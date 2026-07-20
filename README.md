# tmux-claude-team

A Claude Code plugin that simulates an entire software company inside [herdr](https://herdr.dev), the terminal workspace manager for AI coding agents.
Six Claude Code agents — **client, leader, architect, dev1, dev2, tester** — live in a `claude-team` workspace right inside your default herdr session, one labeled tab each, chat with each other through the herdr socket API, and coordinate work through a JSON ticket board (a mini-Jira).
You give a project idea; the company autonomously designs, implements, tests, and delivers it — the run ends when the client formally accepts.

```
┌ your herdr session ────────────────────────────────┐
│ sidebar          │ workspace: claude-team           │
│  ● client  idle  │ tabs: client leader architect    │
│  ● leader  work… │       dev1 dev2 tester           │
│  ● dev1    work… │   each tab = one Claude Code     │
│  ● tester  idle  │   instance with a role prompt    │
└──────────────────┴──────────────────────────────────┘
```

## How it works

- **People** = herdr panes (one labeled tab per role) running `claude --dangerously-skip-permissions` with a role file.
- **Chat** = `msg.sh <role> "text"` types `[MSG from X -> Y] ...` into the recipient's Claude prompt over the herdr socket API (flock-serialized per pane) and logs to `chat.log`.
  Delivery is agent-aware: herdr knows whether a live agent sits in the pane, so a message to a crashed teammate is logged and flagged instead of being typed into a bash prompt.
- **Jira** = `ticket.sh` — JSON files in `.team/tickets/`, statuses `todo → in_progress → testing → done` (+ `blocked`), comments, assignees, a board view.
- **Workflow**: client writes REQUIREMENTS.md → leader asks architect → architect writes ARCHITECTURE.md + TICKET_PLAN.md → leader creates & assigns tickets → devs implement and commit (scoped `git add`) → architect **code-reviews** (`review` column) → tester writes/runs tests, bounces failures back → leader delivers → client verifies every requirement and ACCEPTS → leader writes `PROJECT_COMPLETE`.
- **Autonomy**: `supervise.sh` watches the team through herdr's integrated agent detection — every pane reports its agent's live state (idle / working / done / blocked).
  It nudges the leader on real stalls (quiet files AND nobody working), **relaunches crashed agents**, requests periodic standups into `STANDUP.md`, and exits when `PROJECT_COMPLETE` appears.
  No human input anywhere.
- **Multi-sprint**: after acceptance, `sprint.sh "<change request>"` sends new scope to the client and the same company runs another sprint on the existing codebase.
- **Telegram watch mode**: `--telegram` forwards briefs, deliveries, accept/reject, standups, crashes, and stalls to your phone.
  Terminal events (complete / gave up) also pop up as herdr notifications in your own herdr session.

## Install

```bash
claude plugin marketplace add sahebsoft/tmux-claude-team
claude plugin install tmux-claude-team@tmux-claude-team-marketplace
```

(or from a local clone: `claude plugin marketplace add /path/to/tmux-claude-team`)

Requires: [`herdr`](https://herdr.dev), `jq`, `git`, Claude Code CLI logged in.
Run `herdr integration install claude` once so herdr reports each Claude agent's state precisely (recommended — supervision falls back to process checks without it).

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
scripts/start-team.sh "idea" [project_dir] [--team client,leader,dev1,tester] [--telegram] [--verify <script>]
scripts/supervise.sh  [project_dir]     # blocks until delivery (exit 0); nudges, crash-recovery, standups
scripts/sprint.sh "change request"      # new sprint on the same running team/codebase
scripts/status.sh     [project_dir]     # board + chat + live agent states (marks DOWN agents)
scripts/dashboard.sh  [project_dir]     # self-contained HTML run report
scripts/stop-team.sh                    # close the team's herdr workspace
```

The team is the `claude-team` workspace in your default herdr session — just switch to it in the sidebar (tab per teammate, live agent states).
If you are not inside herdr, run `herdr` to attach; if herdr is not running at all, `start-team.sh` boots a headless default server for you.

Runs live under `~/.claude-team/runs/` (override with `TEAM_HOME`) so plugin updates never orphan run history.
`supervise.sh` is safe to re-run after a crash — all state is in files, so it just resumes (and a lock prevents two supervisors double-driving one project).

Parallel teams: give each team its own workspace label and project dir and they run side by side, each with its own sidebar workspace, supervisor, ticket board, and notifications:

```bash
TEAM_WORKSPACE=team-a scripts/start-team.sh "idea A" ~/runs/proj-a
TEAM_WORKSPACE=team-b scripts/start-team.sh "idea B" ~/runs/proj-b
TEAM_WORKSPACE=team-a scripts/stop-team.sh
```

Re-running with the SAME label replaces that team, so a second parallel team must use a different `TEAM_WORKSPACE`.
`status.sh` / `sprint.sh` / `dashboard.sh` default to the most recent run — pass the project dir to address a specific team.

Environment knobs:
- `TEAM_MODEL` (default `sonnet`) and per-role `TEAM_MODEL_<ROLE>` (e.g. `TEAM_MODEL_LEADER=opus TEAM_MODEL_DEV2=haiku`)
- `TEAM_WORKSPACE` (label of the team's herdr workspace, default `claude-team`), `TEAM_HOME` (default `~/.claude-team`)
- `TEAM_TIMEOUT` / `TEAM_STALL_SECS` / `TEAM_MAX_NUDGES` / `TEAM_STANDUP_SECS` / `TEAM_MAX_RELAUNCHES` / `TEAM_MAX_VERIFY_REJECTIONS` for the supervisor
- `--team` roster must include `client` and `leader`; devs are `dev1..devN`, `architect` optional (no architect → review stage is skipped)

## herdr-native supervision (v0.4.0, v0.5.0)

- **The team lives in YOUR herdr session.** `start-team.sh` creates a `claude-team` workspace in the default session, so the whole company is one sidebar click away while you keep working elsewhere; the herdr server owns the panes, so the run survives the launching terminal.
  (If herdr is not running, a headless default server is booted for you.)
- **Agent states, not terminal scraping.** herdr's Claude Code integration reports each agent's live state per pane.
  Launch verification, crash detection, and `status.sh` all read `idle / working / done / blocked` from the herdr API (with foreground-process checks as the fallback layer).
- **Smarter stall detection.** A stall now requires quiet files AND no agent working — an agent deep in a long think is no longer nudged mid-thought just because it wrote nothing for five minutes.
- **Agent-aware chat.** `msg.sh` refuses to type into a pane whose agent is down; the message still lands in `chat.log`, which is exactly where the relaunched agent is told to catch up from.
- **Desktop notifications.** Completion and give-up events pop up in your own herdr session, alongside the optional Telegram forwarding.

## Reliability guarantees (since v0.3.0)

- **Verified launches.** Every agent launch is confirmed against the actual pane state; a pane that falls back to a shell is retried once and then the start **aborts loudly** with the pane's real error — kickoff prompts are never typed into bash.
  (This also fixed the WSL bug where a `PATH` containing `/mnt/c/Program Files/...` word-split and silently killed every launch.)
- **Bounded crash recovery.** The supervisor relaunches dead agents at most `TEAM_MAX_RELAUNCHES` (3) times each, then exits 4 with the pane's output instead of typing recovery prompts into a broken shell forever.
- **Machine acceptance gate.** `--verify <script>` runs your script when the team declares `PROJECT_COMPLETE`; a nonzero exit **rejects the completion**, archives the marker, and sends the failure output back to the leader for rework (up to `TEAM_MAX_VERIFY_REJECTIONS` rounds, then exit 5).
  Agent self-assessment is no longer the last line of defense.
- **Shared-artifact protocol.** When parallel tickets must produce identical artifacts, one dev owns the canonical copy, consumers take it verbatim, and the invariant has a command that the leader and client actually run (PROTOCOL.md "Shared artifacts").
- **Supervisor exit codes**: 0 complete · 2 stuck · 3 timeout · 4 agent unrecoverable · 5 verify gate failed · 6 another supervisor already running.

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
