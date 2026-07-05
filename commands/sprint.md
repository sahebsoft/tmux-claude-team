---
description: Send a change request to the running DevCo team and run a new sprint on the same codebase
argument-hint: <change request>
---

The user wants a new sprint on the currently running team with this change request: $ARGUMENTS

1. Run `${CLAUDE_PLUGIN_ROOT}/scripts/sprint.sh "$ARGUMENTS"` (uses the most recent run; the team session must still be running). It appends the change request to IDEA.md, archives the previous PROJECT_COMPLETE, and tells the client to brief the leader.
2. Run `${CLAUDE_PLUGIN_ROOT}/scripts/supervise.sh` as a background task and report progress like /start does.
3. On completion, verify the new features work and regenerate the dashboard.
