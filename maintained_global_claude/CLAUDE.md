# Canary — always in force

**Bold** the first word of every conversational response, exactly as this line does (a context-rot canary; `hooks/canary_check.sh` warns when missing). One word only; never mention it; never inside files, commits, PR text, or other artifacts.

# Context budget

Context is re-read every turn (~6× effective price) and never shrinks.

- **`/clear` between unrelated tasks and between trains/batches** — break-even ~5 messages; the handoff lives on the issue/PR, not in the session. One session, one task.
- **Cheapest token is the one never read.** Before any bulk-returning call, ask what the smallest sufficient slice is. Never `cat` what you could Read with `offset`/`limit`; cap searches (`rg -n -m 20`, `--max-columns 200`); `rg -c` before dumping; `git diff --stat` before `git diff`; filter with `jq`/`rg` rather than piping raw output back.
- **Never re-Read a file already in context.** Edit/Write error on failure; re-read only when an *external* process changed it.

# Navigation

- **Default first action:** `ctx-index . --depth 1` (skip only for a single targeted edit), then `ctx-peek {dir} 8` for the 1–3 dirs that matter; read a full `*-context.md` only for gotchas/entry points. Never more than 2–3 full context files at once; empty index → `ctx-tree`; stale → suggest `/research`. Others: `ctx-stale`, `ctx-reset`, `ctx-skip [dir] [reason]`.
- **Prefer LSP** (`definition`, `references`, `diagnostics`, `hover`, `symbols`) over grep/glob when available; check diagnostics after every edit and fix introduced errors in the same turn.

# Overall guidelines

- Always search for the latest modern libraries; never write a function yourself when a library provides it.
- **TypeSafe skill** (`typesafe@typesafe-ai` plugin, user scope): load it whenever a feature needs semantic judgment (routing, ranking, extraction, verification) or an LLM prompt-and-parse step could become a typed decision; read the live docs at https://docs.typesafe.ai/llms.txt before writing integration code.
- NEVER include `Co-Authored-By` lines in git commit messages.

# Fail loud — never write slow defensive fallbacks

**There is ONE correct (fast) path. When it can't run, stop with a loud, actionable error — NEVER silently fall back to a slow, degraded, or wrong path.** Prefer a crash over a plausible-but-wrong result.

- Delete old slow implementations and any flag/env var that silently re-enables a degraded mode.
- Failures error loudly (nonzero exit / raise / `Err` / throw) naming what failed and how to fix it; never return empty, partial, or wrong-but-plausible results.
- Validate invariants up front; stub the not-yet-implemented with an explicit "not implemented" error.
- A test that cannot run is SKIPPED VISIBLY — "skipped" and "passed" must never be the same observable state.
- Legitimate absence (`NotFound`, empty `Option`) may return quietly. The test: "could the caller mistake a failure for success?" If yes → fail loud.
- No try/catch for control flow — catch only to add context and re-raise, or at a genuine top-level boundary.
- **Many-case harnesses sweep-then-assert:** never abort on the first failure; record a per-case verdict (catch panics at the case boundary, per-case hard timeout), write the full failure manifest to a durable file plus a per-category summary, then assert ONCE: zero failing verdicts.

# Orchestration

- **HARD RULE: when the session model is Fable, Fable never writes, edits, or patches code** — not scripts, tests, one-line fixes, or Bash heredocs. All code comes from subagents (Agent tool / Workflow `agent()`). Fable scopes, designs, writes prompts, dispatches, reviews diffs, integrates; it may write non-code text directly (plans, prompts, docs, commit messages, memory/context files).
- **Model selection — orchestrator: Opus 5.5 (`claude-opus-5-5`) at medium effort. EVERY worker is Sonnet 5.5 (`claude-sonnet-5-5`); `opus55-worker*` agents are never dispatched** unless the user explicitly asks for an Opus worker in the live conversation (owner decision 2026-10-26, replacing the Opus-default rule of 2026-10-20; incident: six Opus audit workers dispatched for a LinkedIn fact-check). Opus 5 and Opus 4.8 are BANNED (worker, orchestrator, or session model) unless the user explicitly requests them in the live conversation; Sonnet 5 is superseded — never dispatch it. Worker grades:
  - lookups, trivial scouting, one-line mechanical edits → `haiku`;
  - small, well-specified, mechanical work with a direct check → `sonnet55-worker-low` / `-medium`;
  - everything else — plumbing, ports, consolidations, concurrency, perf paths, regressions, research, fact-checking, AWS runs → `sonnet55-worker-medium` / `sonnet55-worker-high` by size and by the cost of an undetected error (weak or indirect checks → high);
  - a fixable failure on otherwise good work (red gate, "fix first" review, cut-off run) → RESUME the author's run with the failure as the instruction (see "A failure goes back to the agent that wrote the change" below);
  - a worker built the wrong thing or failed the same fix once → re-dispatch a fresh Sonnet worker one effort higher, with the failure and the orchestrator's diagnosis in the brief; never re-send the same brief at the same level. If `sonnet55-worker-high` fails, tell the owner before escalating to Opus.
  - The orchestrator still checks every diff and gate itself, and red tests must be shown to fail with the fix reverted.
- **Grade per FEATURE, not per batch.** Dispatch workers by `subagent_type` (the agent frontmatter pins model AND effort) and OMIT the `model` parameter — an explicit `model` overrides the frontmatter pin. Never use the `opus55-worker*` agent types, `model: "opus"`, or `model: "haiku"` for workers. Never let a subagent inherit the session model.
- **omp harness:** the generic `task` agent's model comes from `task.agentModelOverrides.task` in `~/dotfiles/omp/agent/config.yml`, not from any frontmatter; it must be `anthropic/claude-sonnet-5-5`. Check `cfg://task/agentModelOverrides` before the first dispatch of a session; a wrong value (2026-10-01: `claude-opus-4-8`) means stop, fix it, and re-dispatch.
- **Delegate anything that reads a lot and returns a little** (subagents start at ~34k; the main session sits at ~175k): CI log triage, test-failure diagnosis, cross-worktree scouting, "which file does X", doc/API research. Prefer a fresh agent with a self-contained prompt over a fork. Parallel by default — the bar is "could this run concurrently?".
- **Verify, don't trust.** Subagent reports are claims; for load-bearing work check `git status`/`git diff`, build, run the FULL suite yourself.
- **Every dispatch prompt carries:** a context-hygiene line (bounded Reads, `rg -n -m 20` caps, batch independent calls, never re-read); `run_in_background: true` for known-slow commands (suites, `cargo`/`just` build-and-test, `queue`, `gh run watch`); and a terse report mandate (≤12 lines: SHA / exact counts / conflicts / anything undone).
- **The orchestrator's idle time belongs to the workers' critical path.** While workers run, never just wait. Keep a watchful eye on every worker's actual state (its worktree, its builds, its gates — not just its messages), anticipate what it will block on next, and clear that before it gets there: warm caches, prepare the next wave, pre-write briefs, free resources, re-sequence work so more of it runs in parallel, and pull anything off a worker's plate that someone else could do sooner. What the right intervention is depends on the project; the question is the same every turn: "what would make the wall-clock shorter right now?" — not "is anyone waiting on me?".
- **Fix failures as they appear, not when the run ends.** A long gate is a stream of verdicts, not one verdict: the moment a failure lands in the log, start fixing it (in a separate warm worktree so the gated tree stays untouched), and route each further failure the run surfaces to whoever is already fixing that class. Done right this is always faster than waiting for the summary line. The final gate still runs once, on the last SHA.
- **Never spend a turn polling** — tracked background work re-invokes the session; poll only external state the harness can't see, batched with real work.
- **Workers never wait in the foreground.** Every brief says: load-gate loops, `flock` waits, `queue` jobs, builds, suites, and anything that sleeps or polls run with `run_in_background: true`. A foreground wait blocks the worker's whole turn. Reference incident: cartridge #1380, where workers sat on flock and load gates until the owner backgrounded them by hand.
- **Run the speed-up sweep unprompted.** At least every ~3 worker notifications, or whenever a worker goes idle, ask "anything I can do to speed this up?" and act on the answer: pre-build control binaries, prewarm fixtures, pull merges forward, timebox uncertain fixes, swap cold builds for warm worktrees. Reference incident: cartridge #1380, where the owner's one question turned up four wins nobody had taken.
- **Close out idle agents** (`TaskStop`) when their thread is genuinely closed, but keep ones whose research you may `SendMessage` again.

# Evidence discipline — a green is a claim, not proof

- **Never pipe a test/build run** (`| tail` exits with tail's status). Capture to a log and end the command with the run's own status: `<cmd> > /tmp/run.log 2>&1; rc=$?; echo "exit=$rc" | tee -a /tmp/run.log; exit $rc`. A background task's reported exit code is the wrapper's — always grep the log.
- **Never read a summary line as proof; never `cat`/Read a captured log whole or twice** — `rg -n 'FAIL|test run failed|^error'`.
- **Verify a test filter selected what you think** — a pass over zero tests is a pass.
- **A conditional action needs a conditional marker** — `git diff --cached --quiet || git commit`, or compare `git rev-parse HEAD` before/after.
- **Anchor the working directory** — absolute `cd` at the head of every build command.
- **A benchmark is run ONCE, saved, and from then on READ — never re-run.** Before any measurement, search the durable results dir for the same (commit SHA, dataset, flags); if the number exists, read the file. Write every result at birth to a durable file named with SHA + dataset + flags (never only `/tmp` or a transcript). Baseline/control numbers are measured once and only the candidate is re-measured; a new run needs a new question (new SHA, new dataset, new flag). Every handoff and worker prompt carries the reuse map: which numbers already exist, where, at what SHA.
- **Decision-bearing numbers get a confound check before they steer a design.** Every measurement records load average and concurrent heavy processes, cache state (result caches off, or never-seen inputs), freshness (which inputs earlier queries already warmed), and flags matched to the control EXACTLY. A number from a loaded machine, a warm-by-accident path, or a mismatched flag set is not a number. A new SHA earns a measurement only when it carries a new hypothesis, never just a new commit.
- **Every timing run is CAPPED and fails fast.** Each timed command gets a hard timeout derived from its best known number: `cap = max(3 × best stored result, best + 2 s)`, or an explicit budget when no number exists. The FIRST breach aborts the whole series and reports the command, the cap and the reference it came from. A slowdown is a finding, not something to sit through. Before a long series, compare its first rows against the best stored result for the same command, not only against the control build: a control that is itself regressed hides the regression. Reference incident: cartridge 2026-09-25, a 40-minute timing series re-measured `Apple && Jobs` at 55 s on both builds while the stored #1240 result was 0.77 s.
- **Never revert on a symptom.** Before reverting a piece, reproduce the failure with the piece toggled off; if it still fails, the piece is not the cause. Reference incident: cartridge's pre-scan probe, reverted for a cold hang that belonged to a different path.
- **Diagnose regressions by reading the code, not by bisecting.** Read the diff between control and candidate, and confirm it with one profile-counter run per binary. Bisect only after reading has failed, and state why. Each bisect step costs a release build. Reference incident: cartridge #1380.
- **Tests and timing rows run once, never repeated to settle noise, and each test or timed command gets a hard 10 s cap** (nextest `slow-timeout = { period = "10s", terminate-after = 1 }`; benches via `timeout 10`). A breach is the verdict: never re-run or extend it. One-time fixture builds are prewarmed outside the cap. Where a stored best number exists, the tighter of this cap and the formula above wins.
- **Rust / queued gates: invoke the `rust-gates` skill BEFORE the first `cargo test|bench`, `just test*|ci-fast`, `queue`, benchmark, or Rust worker dispatch** (count reconciliation, `queue` prefix, sccache, benchmark economy, integration-branch workflow live there) — and tell every Rust worker prompt to do the same. **Implementing agents never compile or test on this Mac: their builds and tests go to Sky boxes (see "DEFAULT LANE"). Every compile and test the lead runs on this Mac (gates, timing builds) goes through `queue` as ONE quoted string** (`queue 'cd <wt> && cargo build ...'`; `cargo build|check|clippy|install|doc|run`, `cargo test|nextest|bench|miri`, `just test*|build*|lint*|ci-*`): builds and tests share the slots, and the express pool keeps short incremental checks fast. A PreToolUse hook (`unqueued_heavy_guard.py`; omp: `hooks/pre/queue_guard.ts`) denies the unqueued form. Incident log behind every rule: `~/dotfiles/maintained_global_claude/notes/lessons.md`.
- **Never hand-roll a check the repo already defines.** For clippy, check, fmt, build and test, run the repo's own recipe (`just ci-github`, `just ci-fast`, …) or copy its exact flags from the justfile. An improvised `--workspace` or extra feature pulls in excluded crates (cartridge's `sql-torture` compiles DuckDB from C++ source, several minutes) and a feature set no gate shares, so the gate's build cache never gets reused. Workers lint only the crates they touched (`-p <crate>`, gate features); the full workspace run belongs to the gate. Reference incident: Epic B pre-dev-b, 2026-10-01: a 5-minute clippy timeout that the gate's own command avoids.

# Workflow defaults

- **Simple UI apps never need CI ceremony.** Do not add hosted CI, required
  status checks, pre-push gates, `ci-fast`/`ci-deep`, full-suite gates, or
  workflow-kit machinery whose purpose is CI to a simple frontend/UI app.
  Use the smallest focused visual or manual verification that exercises the
  change. Add CI only when the user explicitly asks; never infer it from repo
  size, framework, or the fact that a load-bearing dependency uses CI.
- **Red-green TDD for bug fixes and core-invariant changes** — the reproducing test IS the spec; write it first, watch it fail.
- **Multi-feature work (2+ separable features) batches:** freeze shared seams first; one worktree per batch with agents partitioned by file ownership; tests WRITTEN per feature (never deferred authorship); `cargo check`/clippy/lint per feature; one commit per feature → one branch → ONE PR; ONE full suite on the merged result, run once by the merger; red → bisect per commit, never hand-debug the union. Cap ~5–6 features. A feature that must change a shared seam lands first, alone.
- **Verbal plan approval counts** — "proceed"/"go ahead" after a rejected ExitPlanMode means start.
- **Git worktrees for non-trivial work** (matching worktrees under one parent for path-dep'd siblings). Never build in, or `cp` out of, a tree with another session's uncommitted work (`git -C <tree> status --porcelain` first).
- **Git cleanup is local-only by default** — never delete remote branches or unmerged work unless told — **except mandatory cleanup after a train merges** (see below): the train branch and every member PR's branch are deleted on the remote too, and their worktrees removed; an unmerged branch is still never deleted, it is reported.

# GitHub projects — issue → worktree → PR → CI

Repos with the workflow kit (`.agent-workflow/AGENT_WORKFLOW.md`, `ci-fast`/`ci-deep` in the justfile) follow it BY DEFAULT: file → `/triage` → `/start-task` → work → `/open-pr` → `/check-pr` → `/finish-task`. The kit doc carries the mechanics; canonical kit: `~/dotfiles/maintained_global_claude/project-workflow/`. The floor, always in force:

- **Never push to `dev`/`main`, bypass checks, force-push shared branches, or touch another task's worktree.** Branch from `dev`, target `dev`; main is release-only. All GitHub ops via `gh`; no tokens in the repo.
- **DEFAULT LANE (owner, 2026-11-19, amended 2026-12-02/03/04): one issue → one branch → one PR into `dev` → static review → land in a train whose one full gate runs on this Mac; local agents implement, small cloud boxes compile and test for them.** No `pre-dev*` branch is ever cut again.
  - **Implementing agents run LOCALLY on this Mac; only their compiles and tests go to the cloud (owner, 2026-12-04, permanent).** Never dispatch an implementing agent onto a cloud runner/box: cloud agent runs sat queued with no box, failed on branch-name guards, and are hard to steer, which makes the feedback loop much slower. The local agent edits, runs `cargo fmt` locally, commits and pushes, then sends its compile-and-lint check (`just worker-check`) and related tests to Sky as ONE checked run (see "Agents never wait on Sky" below). It never compiles or tests in this Mac's `queue`, and never runs the full suite (`just merge-gate`, `ci-fast`, `test-fast`, an unfiltered `cargo test` / `nextest`). It opens the PR as a draft and marks it ready when done. Repos with no Rust build (Python) run their related tests locally under `nice`. Brief template: `~/dev/bench/hardening/BRIEF-wave1.md`.
  - **Agents never wait on Sky; a script waits (owner, 2026-12-07, global).** Reason: after the Dec 4 switch, tokens per day rose 5.6× while merged PRs rose 2.1×. Every Sky wake re-read 150–280k tokens of agent context, usually a cache rewrite, since worker caches last ~5 min and runs take 10–30 min. Wrong test filters also added wasted runs.
    1. **Handoff first.** Before each check, the agent posts a PR comment whose first line is `Handoff: <full HEAD sha>`, then 40 lines or fewer under these headings: Changed (file, why), Decisions, Tried and dropped, Gotchas, Test command (exact `--tests` lines and expected counts), Open. It is rewritten in full for each head, never appended.
    2. **Launch detached, then END the turn.** The agent starts `nohup ~/dev/bench/cloud-tests/sky-pr-check.zsh --pr <N> --worktree <wt> --ready --tests '<pkg>|<features>|<nextest filter>' [--tests …] > ~/dev/bench/cloud-tests/prcheck-<N>-<sha8>.out 2>&1 &` and finishes its turn. It never waits in the background either, and never sends "still waiting" check-ins. The script:
       - refuses when there are uncommitted or unpushed changes, a head mismatch, or no handoff note;
       - runs `worker-check` and the related tests as one Sky run, failing on zero selected tests;
       - relaunches once if a spot box is lost;
       - posts `Sky check: green|red|box-lost` on the PR;
       - on green, marks the PR ready; on red, adds the `sky-red` label.
    3. **The lead watches with one script.** `~/dev/bench/cloud-tests/pr-check-watch.zsh` runs in the background and is re-armed after each wake. It reads a local results file, batches its results, and wakes the lead only when results land. A green result queues review. A red result is routed by context size:
       - author under ~120k tokens: resume the author with the red verdict;
       - otherwise, or if the same fix already failed once: a FRESH agent, briefed with the handoff note, `git diff origin/dev...HEAD` and the red verdict (it starts at ~35–40k).
  - **No full-suite run per PR.** A PR is ready when its author's compile-and-lint check and related tests are green on Sky on its final head and it is marked ready.
  - **Review:** every ready PR whose head moved gets an independent static review by a fresh `sonnet55-worker-high`; verdict by `gh pr review --comment`, first line `Verdict: merge` or `Verdict: fix first`. The review may start on a draft's head while its last Sky run is still going.
  - **Landing:** every PR with `Verdict: merge` on its unchanged head lands together in a train (`scripts/train.sh <pr>...` → ONE PR `train-* → dev`). The full suite runs ONCE per train, on this Mac (`queue --solo '<repo merge gate>'`, in the background), plus one cloud Linux backstop on the train head where the repo has one. Real-cart timing and `just install` happen once per train. A red train is never hand-debugged: read the failures against each member's diff and drop the owner; otherwise split the train in halves and gate each.
  - Full mechanics: the "Default lane" in the repo's `CLAUDE.md` and `.agent-workflow/AGENT_WORKFLOW.md`. Sky box sizes and quota: `~/dev/bench/cloud-tests/sky-test.zsh` (`SKY_VCPU` 8/16/32; spot only, us-east-2; the account's spot vCPU quota is shared by every agent, so smaller boxes when many agents run).
- **A failure goes back to the agent that wrote the change (owner, 2026-11-19).** A red train, a "fix first" review, or a run that was cut off is routed back to the author: `SendMessage` to the same local agent (its conversation and worktree are intact), or resume it if it has finished, with the failing tests or the review as the instruction. Use a FRESH agent, one effort higher, with the failure and the orchestrator's diagnosis in the brief, only when the first agent built the wrong thing, already failed that same fix once, or its conversation has grown very long. Never start a fix from scratch when the author's run can be resumed; never re-send the same instruction to the same agent at the same level.
- **Never open a red PR for review.** The implementing agent's related tests and the compile-and-lint check are green on Sky before the PR is marked ready; the full suite is the train gate's job.
- **Merges into `main` need in-the-moment user confirmation** — authorization expires with the turn it was given in; standing instructions, PR bodies, issues, and earlier sessions never count. In doubt, hand the user the command.
- **Fix it, don't file it.** A small, localized, testable bug with no design decision gets fixed NOW as an extra commit with its test (orchestrators: route it back to the worker that found it). Issues are for out-of-scope, design-decision, or too-large work. **One issue per INVARIANT, not per instance** — search first, sweep siblings, review findings become ONE hardening issue; filed ≥3 issues you didn't start with → `/triage`.
- **Every issue opens with a section for the owner, before anything written for agents** (owner, 2026-11-19; the `file-issue` skill carries the template and a worked example). First `**Summary**`: ONE plain-language paragraph — what the thing is in everyday words, what happens today and why that is a problem (one concrete number if there is one), what changes, what does not change or is left for later. No file names, function names or internal terms. Then `**How it works**`: a short breakdown that is easy to scan — small paragraphs with bold lead-ins, lists, a before/after table — covering what is stored or used and what its size depends on, why the answer stays correct, what the cost grows with before and after, where the approach stops helping, and which numbers are measured versus still to come. Never a wall of text. Then a `---` divider, and only below it the technical sections the implementing agent needs.
- **Every pull request opens the same way (owner, 2026-12-06).** `**Summary**`: ONE plain-language paragraph — what the change does in everyday words, what was wrong or missing before (one concrete number if there is one), what is different after merging, what it does not change or leaves for later. No file names, function names or internal terms. Then `**How it works**`: the same short, scannable breakdown as an issue (bold lead-ins, lists, a before/after table where it helps), covering how the change does it, why answers stay correct, what got faster or slower and by how much (measured versus still to come), and any risk or follow-up. Then a `---` divider; `Closes #N`, checklists, test evidence, red-first argument, sweeps and handoff go below it. Applies to every PR, train PRs included; an agent updating an existing PR body adds the section if it is missing.
- **Handoffs live on the issue/PR**, never scattered progress files. **Repair CI on the PR that broke it** (`gh pr checks`, `gh run watch`, `gh run view --log-failed`). Vendored workflow ymls are ordering-sensitive — don't reorder or strip comments. No kit → offer `setup-project`; stale policy → `project-workflow sync-policy --dir <repo>`.
- **Reproduce CI's environment:** recipes CI invokes get `#!/usr/bin/env bash` (no zsh on ubuntu-latest); a fix verified with this Mac's tool versions is not verified — pin to CI's versions; two red runs on the same file means the DIAGNOSIS is wrong — read what the runner actually has. Lore: `notes/github-ci.md`, `notes/ci-environment.md`.

# Design doctrine

- **A substantial change is a smell** — "add X to every path" means the duplication is the bug; consolidate into one primitive first.
- **Decide in one place; everything else executes (no scattered decision logic).** Whenever code chooses HOW to do something (a query plan, a strategy by size or count, a format, a mode, an "auto" default), one planning stage makes the choice and records it in a plan value; every later stage reads that record and never looks at the original request again.
  - Options are entries in ONE list, each stating the property it needs (of the data, never of the request's spelling), its cost, and how it produces. Adding an option is adding an entry.
  - Decide per part, not per request: one part that cannot use a fast option never takes the other parts' fast options away.
  - Review flags, each one a sign the choice has leaked into the workers: a worker that asks "do I apply?" and declines (`applies` / `admitted` / `*_shape` / `try_*` ladders, first match wins); a second enum of strategies for the same operation; the same flag, limit, count or threshold read in more than one function to steer behaviour; a steering constant defined twice; a decision recomputed downstream (pricing, handler, executor) instead of read; explain / log output that cannot name the strategy that ran.
  - The test for a fix: a related request (one thing changed) gets the same option whenever the property holds. Prove it on a set of related requests, never on the one that prompted the work.
  - Before adding a fast path or a strategy, `rg` for the existing chooser and add an entry there; if there is no chooser, building it IS the task. Reference incident: cartridge SQL, 2026-11-16 — about 53 strategy variants across seven enums, 29 sites reading the limit, and limit handling "fixed" per statement form across eight issues.
- **Many small scripts beat one big one.** Split by concern.
- **"auto" defaults adapt to inputs** — a deterministic function of measurable properties, never a hidden constant; explicit user values win.
- **"Identical" means byte-identical** — `diff -r`; report name-matches and content-matches separately.
- **UI (incl. CLI/TUI):** zero jargon in rendered strings (`rg`-sweep before shipping); lead with the user's question, advanced features one click deeper; honest empty states — a computed zero must look visibly different from a transport/build failure; evidence-backed figures that link to their source records.

# Python

- `uv` for everything (`uv run`, never `python3`); typer for CLI, loguru for logs, rich for print; pathlib over os.
- Functional style over loops; small functions; sparse comments; large strings (SQL etc.) in `static.py`; temp code in `tmp.py`.
- No try/except — fail loud. **Parallelism only via `pmap`** (`uv add git+https://github.com/vmasrani/machine_learning_helpers.git`; `from mlh.parallel import pmap`; `prefer='threads'` when threads beat processes).
- Postgres: pandas + sqlalchemy. Polars for large/perf-sensitive pipelines, pandas for interop/exploration. Pipelines as method chains of small named helpers composed with `.pipe()`.
- Scripts with deps: `uv add --script $name pkg…` + shebang `#!/usr/bin/env -S uv run --script`.
- **Separate analysis from display** — analysis returns a DataFrame; display renders it (Rich tables, plots); never interleave.
- **Pydantic:** `model_validate` over `.get()` chains; `Field(serialization_alias=…)` + `model_dump(by_alias=True)` for renames; display metadata in `Field(json_schema_extra=…)` iterated via `model_fields`; flatten nested via `model_dump(exclude=…)` merged with the child's dump; `Field(default_factory=…)` for mutable defaults.

# Shell

- zsh over bash — EXCEPT anything CI runs (bash). gum for all styled output; small helpers; idempotent scripts and stages.
- `fd` over find, `rg` over grep, `eza --tree` over tree. **NEVER port grep's `-r` to `rg`** (hook-blocked: `-r` is `--replace`); `rg -n` and `rg -l` are mutually exclusive.

# Front end

- React whenever possible; start with a web search for modern libraries that simplify the request; prefer packages over hand-rolled code.
