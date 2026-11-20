---
name: rust-gates
description: Rust build/test/bench doctrine — the `queue` prefix rules, sccache/cargo-clean policy, test-count reconciliation, benchmark economy (never re-measure stored numbers), and the multi-worker workflow (small boxes implement, one large box runs the full suite per PR, a red gate goes back to its author). Load BEFORE the first cargo test/nextest/bench, `just test*|ci-fast|ci-deep`, `queue` call, benchmark/profile run, or Rust worker dispatch in a session — and put "run /rust-gates first" in every Rust worker prompt. Self-invoke; do not wait to be asked.
---

# Rust / build-gate doctrine

Binding for any Rust repo or queued build/test/bench gate. Kept out of the always-loaded `CLAUDE.md` only because most sessions never touch Rust. The incident log behind each rule: `~/dotfiles/maintained_global_claude/notes/lessons.md`.

## The job queue (`queue`)

**Add the `queue` prefix yourself** on every compile and every test run — `cargo build|check|clippy|install|doc|run`, `cargo test|nextest|bench|miri`, `just test*|bench*|ci-fast|ci-deep|build*|lint*|check*|clippy*|install*|*-release`, `maturin build|develop` — nothing rewrites your command; a PreToolUse hook only DENIES unqueued ones. `queue X` behaves exactly like `X` (waits for a free slot, streams live output, returns X's own exit code). Builds and tests share the slots (the unqueued builds of 2026-10-01 stalled the external volume); the express pool keeps short incremental checks fast. Pass compounds as one quoted string: `queue 'cd <wt> && cargo build ...'`.

- Compound commands go as ONE quoted string — `queue 'cd /repo && cargo test'`, never `queue cd /repo && cargo test` (the shell splits on `&&` first).
- A pause before output is the QUEUE, not a hang — check `queue -l`, never re-run. Run long suites detached (`run_in_background`).
- `| tail` destroys the exit code — read `queue --exit-code --last` before claiming a pass.
- ONE process runs the full suite per PR: the gate box (or, as the stated fallback, the lead on this Mac). Implementing agents compile and run only their related tests.
- Everything else — `--solo`, `--priority`, slots, how the gate works, the settled don't-re-investigate list: `~/dotfiles/maintained_global_claude/queue-reference.md`.
- **Prefer `queue cargo nextest run --workspace` over `cargo test`.** Fail-fast is off via the seeded `.config/nextest.toml` (sweep-then-assert); per-job parallelism is capped by `NEXTEST_TEST_THREADS` (cpus/`QUEUE_SLOTS` from `.zshenv`) — never pass `-j`/`--test-threads` ad hoc. Reconcile counts from nextest's `Summary [ … ] N tests run: N passed` line. `cargo nextest --version|show-config|self`, `cargo fmt|metadata|tree|update|add|search` do not compile or run tests and stay unqueued; `cargo nextest list|archive` and `cargo test --list|--no-run` compile, so they are queued.

## Cargo — never compile the same dependency twice

sccache is wired machine-wide (`~/.cargo/config.toml` → `rustc-wrapper`): it de-dupes rebuilds WITHIN one worktree+target dir (branch switch, `cargo clean -p`, profile flip), NOT across worktrees or agents: measured 2026-09-02 on fast-delta, 62 Rust units — same worktree+same target dir 62/62 hits (24 s → 8.5 s), different worktree 0 hits, same worktree but a different explicit `CARGO_TARGET_DIR` 0 hits. sccache 0.15–0.17 hashes rustc’s cwd and every `CARGO_*` env var into the key; the upstream fix (mozilla/sccache PR #2794) is unmerged. Each worktree pays its own dependency build once. Workspace crates stay incremental per target dir (`CARGO_INCREMENTAL=0` only inside `cargo-slot`; do not export it globally — it buys no cross-agent reuse and slows the edit loop). On a machine where `command -v sccache` fails, install it and add the wrapper line before any Rust work.

- **One worktree per batch** — N worktrees × cold `target/` is where the remaining rebuild time goes.
- **Never `cargo clean` to "fix" a problem** — it discards hours of workspace compilation on a hunch. The sanctioned forced rebuild (test count went DOWN → binary lacks your code) is `cargo clean -p <crate>` scoped to the suspect crate, never a full wipe.
- **Keep flags stable.** Ad-hoc `RUSTFLAGS`, feature-set changes, and profile edits invalidate caches tree-wide; flags live in `.cargo/config.toml`/justfile, never per-command env vars.
- **Pin the toolchain** (`rust-toolchain.toml`) so sibling worktrees don't silently rebuild the world on rustc drift.
- **Settled — don't re-investigate a shared `CARGO_TARGET_DIR` across worktrees:** cargo's target-dir lock would serialize the queued `check`/`clippy` calls that the express pool keeps fast; sccache already de-dupes the expensive part without lock contention.

## Test-binary layout — one integration harness per crate

Cargo links every top-level `tests/*.rs` file into its own executable (each one carries the whole crate graph + debug info: ~70 MB in cartridge), and nextest spawns every executable twice (`--list`, `--list --ignored`) per invocation before a single test runs. Incident 2026-09-07 (cartridge, 76 flat test files → 198 binaries): a 10-min `ci-fast` took 1.5–2.5 h because under RAM starvation each spawn paged a 70 MB binary in (~24 s at 0% CPU; the same binary lists in 0.00 s by hand). Rules:

- **One harness per crate:** `tests/main.rs` (or `tests/<suite>/main.rs` per coherent suite) declaring the former files as `mod`s; `autotests = false` + explicit `[[test]]` in that crate's `Cargo.toml`; shared helpers become ordinary modules, never `#[path = "…/mod.rs"]` re-includes. Test bodies do not change. nextest still runs every test in its own process, so isolation and parallelism are unchanged — only link count, list count, and disk shrink. A flat `tests/foo.rs` next to a harness is a layout regression: the kit's `_test-binary-layout` recipe fails on it.
- **One compile tuple per gate:** every `cargo build|nextest|clippy` line reachable from `ci-fast` uses the SAME `(--features, profile, target)` tuple as `test-fast` unless a recorded reason forces another (e.g. a shipped-binary leak audit). Each distinct tuple is a full recompile of every workspace crate in the same target dir (P2 in cartridge#417/#426: ≈60 s/141 units per flip, far more under load). Before adding a recipe, `rg -n -- '--features' justfile` and reuse an existing spelling verbatim.
- **nextest once per gate.** A filtered check (`-E 'test(=name)'`) still lists every binary of its `-p` set; fold such checks into the main run's filter set or run them against the main run's `--list` output, never as a second `cargo nextest run`.
- **Diagnose a "hung" gate before killing it:** `ps -eo pid,etime,pcpu,command | rg 'nextest|--list'`. Children that are `<test-bin> --list --format terse` at 0% CPU, one every ~20–30 s, plus `sysctl vm.swapusage` > 50 % used = memory starvation (close idle agents/sessions; each Claude Code agent process holds 250–530 MB RSS regardless of task), not a deadlock. Killing and resubmitting re-pays the whole run.

## Evidence discipline for build/test gates

The language-agnostic core (never pipe a run, grep the log, conditional markers) lives in `CLAUDE.md`. These are the gate-specific additions:

- **Reconcile the test COUNT against an explicit baseline every run** (e.g. `main @ 4ee8817 = 1502`). A count that goes DOWN without deletions means the binary doesn't contain your code — force a rebuild (`cargo clean -p <crate>`).
- **Capture in full and end the command with the run's own status:**

      <cmd> > /tmp/run.log 2>&1; rc=$?; echo "exit=$rc" | tee -a /tmp/run.log; exit $rc

  The `echo "exit=$?"`-only form leaves the SHELL exiting 0, and a `run_in_background` completion notification carries only that process status — it will announce success for failed runs. The trailing `exit $rc` is the entire fix; a `( … )` subshell does not help.
- **A background task's reported exit code is the wrapper's, not the command's.** Grep the log for both the status line and `rg -n 'FAIL|test run failed|^error'`.
- **Verify a test filter selected what you think.** A pass over zero tests is a pass. Prefer positional filters; with `-E` expressions, confirm a non-zero expected count first.
- **Re-run the full suite on the MERGED result** — per-branch greens don't cover the combination. Run it ONCE, by the agent who merges; never two identical full gates on the same SHA.

## Benchmark economy — never re-measure what you already have

Every solo-queue benchmark/profile run must be justified by a question ONLY that run can answer — an unnecessary 30–60 min solo job stalls every session on the machine, twice over when it later gets re-run.

- **Before enqueueing any expensive run, check for existing numbers first** — search the durable results dir (experiment CSVs/logs) for the same (commit SHA, corpus, flags). Re-measuring stored results is a bug, not diligence.
- **Baseline (control) runs are gated on evidence the change can affect them.** Run the treatment build FIRST with mechanism counters enabled; run the baseline ONLY for inputs where the counters show the changed code path actually executed. A pre/post pair where the diff'd code never runs measures noise at full price.
- **Persist every expensive result durably at birth** — CSV/log named with commit SHA + corpus + flags, in the shared experiment dir, never only /tmp or a session transcript. A number that isn't stored WILL be re-bought at full price.
- **Plans and handoffs must carry the reuse map:** which numbers already exist, where, and at what SHA — so the next session extends the dataset instead of regenerating it.

## Multi-worker work — small boxes implement, one large box tests (owner, 2026-11-19)

This replaces "pre-dev integration first" (the wave lane of 2026-08-20). No `pre-dev*` branch is cut; ones that still exist finish under the old rule.

- **One issue → one branch → one PR into `dev` → one full gate per PR.** Mechanics: the "Default lane" in the repo's `CLAUDE.md` / `.agent-workflow/AGENT_WORKFLOW.md`.
- **The implementing agent (16-vCPU cloud box, one agent per box) never runs the full suite.** It compiles and runs FILTERED tests only (`-p <crate>`, the gate's feature spelling, a test-name filter; confirm the filter selected a non-zero count) plus `just worker-check`, all through `queue` in the background. `just merge-gate`, `ci-fast`, `test-fast` and unfiltered `cargo test` / `nextest` belong to the gate box.
- **The full suite runs on the large gate box (64 vCPU, local NVMe)** as the `pr-gate` check on the PR merged with current `dev`, and once more as `train-gate` on the combination being landed. On this Mac the full gate runs only as the stated fallback (`queue --solo 'just merge-gate'`, reason commented on the PR), or in a repo with no cloud gate boxes.
- **A red gate goes back to the agent that wrote the change:** resume its run (`resume_run=<run id>`, conversation intact) with the failing tests and their output as the instruction. A fresh agent one effort higher is for an agent that built the wrong thing, failed that fix once already, or has a very long conversation.
- **Measure once per train, not per PR:** the HEADLINE measurement (release benchmark / real-cart ladder) runs on the train head before the train PR merges; review effort is never spent on a result that doesn't move the number. `just install` once per train.
- **Tests must fit the gate box, not only the Mac:** a test near the 10 s per-test limit on the Mac is over it on cloud cores. Aim for well under 3 s per test alone.
- **No author≠merger rule.** The agent that wrote a PR may review and merge it into `dev` itself once its gate is green. The ONLY merge that needs someone else is `dev → main`, which remains the user's alone. Repos still carrying the old "separate review agent" clause in `.agent-workflow/AGENT_WORKFLOW.md` are stale — sync the kit policy rather than obeying them.
