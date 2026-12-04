# agents

Tools for watching Claude Code agents. Install links them into `~/bin`.

| Command | What it does |
|---|---|
| `agents` | fzf browser. Agents view: ONE list of cloud agents, local Claude Code sessions and SkyPilot test boxes. Actions view (ctrl-t): every workflow run, aligned, with a rendered preview |
| `agent-peek <issue> [N] [--follow]` | one cloud agent's session as of its last checkpoint |
| `agent-render` | render a Claude Code session `.jsonl` (stdin) the way the terminal shows it |
| `agent-sources local\|sky` | rows for the two local sources (used by `agents`' background loop) |
| `actions-render <run id>` | preview of one workflow run: header, jobs/steps tree, failed-step log tail (used by `agents`) |
| `agent-health [--watch N]` | table of running agent runs, their boxes and ages |

`agents`, `agent-peek`, `agent-render`, `agent-health` are linked by the dotfiles installer. `agent-sources` and
`actions-render` are found next to `agents` (no link needed); `ln -s` them into `~/bin` to run them by hand.

## The agents list

Each row starts with a coloured one-glyph status, then a fixed-width source marker, the title, and a dim stage tag.

| Marker | Source | Status | Preview | Enter |
|---|---|---|---|---|
| `GH` (blue) | cloud agents: `claude-agent.yml` runs | `●` running `✓` PR / done `✗` failed `!` blocked `⊘` cancelled | last checkpoint (`agent-peek`) | follow the checkpoint |
| `LOCAL` (green) | Claude Code sessions and subagents on this machine whose `.jsonl` changed in the last `AGENTS_LOCAL_WINDOW_MIN` minutes; a subagent row shows `↳` and its parent's title | `●` written in the last 2 min, else `○` idle | `tail -n 4000` of the file through `agent-render` | re-render every 5 s |
| `SKY` (yellow) | SkyPilot clusters named `t-<name>-<sha8>` (from `sky status`, local state only) | `●` building/testing `✓` passed `✗` failed `○` stopped | last 60 lines of `<AGENTS_SKY_LOGDIR>/<name>-<sha8>-sky.log`, latest `Summary [` / `job-wall=` line in bold above | `less +F` on the log |

Stage tag: GH shows the PR (`PR #N draft`, `PR #N ready`, `merged`), the newest review verdict of a ready PR,
`BLOCKED` when the issue has a `BLOCKED:` comment newer than the run's start (newest run of the issue only),
else `working`. SKY shows `building`, `testing`, `passed N/N`, `failed K`. LOCAL shows `running` or `idle Nm`.
The preview border repeats the status and stage.

The line above the list shows totals (`● running  ✓ PR ready  ✗ failed  ! blocked  SKY n up  LOCAL n active`).

Rows are sorted running first, then newest. A source that fails (no `sky`, `gh` error, ...) shows one red row
naming the source and the reason; a source never just disappears.

Keys: `enter` follow · `ctrl-o` open on GitHub · `ctrl-r` refresh now · `ctrl-a` include finished ·
`ctrl-s` source filter (all, GH, LOCAL, SKY; shown in the prompt) · `ctrl-t` agents/actions ·
`ctrl-n` (actions) include board-sync and skipped runs.

Actions view: icon, workflow (padded, stable colour), title, branch, age, duration. board-sync and `skipped`
runs are hidden until `ctrl-n`. Claude agent runs show `#issue title`; enter opens the agent's session.

## Speed

`agents --cat` only reads a cache in `~/.cache/agents/`. A background loop refreshes every 45 s (the three
sources in parallel: GitHub runs/PRs/reviews/comments, local sessions, `sky status`), prefetches checkpoints in one
`git fetch` and the top 15 runs' preview data, then pushes the new list and header into fzf (`--listen`).
Previews read local data only; a finished run's preview data is cached forever.

## Private settings

They live in `~/.config/agents/env` (not in this repo):

```
AGENTS_REPO=owner/name              # repo whose workflow runs are listed
AGENTS_GITDIR=/path/to/clone        # local clone; checkpoints are fetched into refs/remotes/peek/*
AGENTS_SKY_LOGDIR=/path/to/logs     # test-run logs, one file per cluster: <name>-<sha8>-sky.log
AGENTS_LOCAL_WINDOW_MIN=15          # optional: how recently a local session must have changed to be listed
```

Local sessions are read from `~/.claude/projects/*/*.jsonl` and `<session>/subagents/*.jsonl`; the session
running `agents` itself is left out (via `$CLAUDE_CODE_SESSION_ID`) when that is set.
