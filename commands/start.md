---
description: Start the DevCo simulated dev team in herdr with a project idea, and supervise it to completion
argument-hint: <project idea> [--team client,leader,dev1,tester] [--telegram]
---

Start the autonomous herdr dev-company simulation for: $ARGUMENTS

1. Run `${CLAUDE_PLUGIN_ROOT}/scripts/start-team.sh "<idea>" [--team ...] [--telegram]` (pass through any --team/--telegram flags the user included; the rest of $ARGUMENTS is the idea). It creates a `claude-team` workspace in the user's default herdr session with one Claude agent per role (one tab each) and kicks them off. Note the printed project dir.
   - `--team` customizes the roster (must include client+leader; e.g. `client,leader,dev1,tester` for a cheap run). `--telegram` forwards key events to the user's Telegram.
   - Per-role models via env: `TEAM_MODEL` (default sonnet), `TEAM_MODEL_<ROLE>` (e.g. `TEAM_MODEL_LEADER=opus TEAM_MODEL_DEV2=haiku`).
   - Parallel teams: `TEAM_WORKSPACE=<label>` gives the team a different herdr workspace, letting several teams run side by side (re-using a label replaces that team; pass each team's project dir to status/sprint/dashboard, and the label to stop).
2. Run `${CLAUDE_PLUGIN_ROOT}/scripts/supervise.sh "<project_dir>"` as a background task. It nudges on stalls, relaunches crashed agents, requests standups, and exits 0 when the client accepts (PROJECT_COMPLETE).
3. While it runs, show progress with `${CLAUDE_PLUGIN_ROOT}/scripts/status.sh "<project_dir>"`.
4. When the supervisor exits: on success, verify the product in `<project_dir>/workspace` actually runs (execute it and its tests), generate the report with `${CLAUDE_PLUGIN_ROOT}/scripts/dashboard.sh "<project_dir>"`, and summarize. On failure (exit 2/3), show supervisor.log tail + the board.

Tell the user the team is the `claude-team` workspace in their herdr sidebar (one tab per teammate, live agent states) — no attach needed if they are already inside herdr.
