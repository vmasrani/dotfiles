# agents

Tools for watching Claude Code agents. Install links them into `~/bin`.

| Command | What it does |
|---|---|
| `agents` | fzf browser: running cloud agents (preview = the agent's session, rendered like Claude Code); ctrl-t = every workflow run |
| `agent-peek <issue> [N] [--follow]` | one agent's session as of its last checkpoint |
| `agent-render` | render a Claude Code session `.jsonl` (stdin) the way the terminal shows it |
| `agent-health [--watch N]` | table of running agent runs, their boxes and ages |

Private settings live in `~/.config/agents/env` (not in this repo):

```
AGENTS_REPO=owner/name          # repo whose claude-agent.yml runs are listed
AGENTS_GITDIR=/path/to/clone    # local clone; checkpoints are fetched into refs/remotes/peek/*
```
