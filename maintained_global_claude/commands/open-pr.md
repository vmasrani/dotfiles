---
description: Run fast checks and open the current issue-owned or batch branch as a PR into dev
---

# Open PR

1. Confirm the current branch is not `dev` or `main`, and read the linked
   issue — for a `batch-*` branch, every issue in the batch.
2. **What you run before the PR (owner, 2026-11-19: one issue → one branch →
   one PR → one full gate per PR).** Run only the tests related to your change
   (filtered; confirm the filter selected a non-zero count) plus the repo's
   compile-and-lint check (`just worker-check` where the justfile defines it),
   both green. Do NOT run the full suite (`just merge-gate`, `ci-fast`,
   `test-fast`, an unfiltered `cargo test` / `nextest`): in a repo with a cloud
   gate, the `pr-gate` check runs it on the PR merged with current `dev`, once
   the PR is marked ready and again on every push. Only in a repo with no cloud
   gate, or as the stated fallback when the cloud gate cannot run, run the full
   gate here once (`queue --solo 'just merge-gate'`, or `just ci-fast` plus
   `just test-fast`) and comment the reason on the PR. No `pre-dev*` branch is
   cut; if one still exists it is an old wave finishing under the old rule and
   is not yours to merge into unless your issue was started on it. A check
   that cannot run must be visibly absent from the recipe, never a step that
   prints `not applicable` and passes; a broken check must fail loudly.
3. Inspect `git diff origin/dev...HEAD`, commit only the intended files, and
   push with `git push -u origin HEAD`. On a batch branch, verify each issue's
   change is its own commit referencing that issue number before pushing.
4. Open the PR as a draft with `gh pr create --draft --base dev --fill --body-file .github/pull_request_template.md`
   and mark it ready (`gh pr ready`) once your related tests and the
   compile-and-lint check are green; ready is what starts the full gate.
   The body OPENS with the owner's section, above everything else:
   `**Summary**` (one plain-language paragraph: what the change does, what was
   wrong before, what is different after, what it leaves alone; no file or
   function names), then `**How it works**` (short scannable breakdown: how,
   why answers stay correct, cost before/after with measured vs still-to-come
   numbers, risks), then a `---` divider. Below the divider, replace template
   placeholders with the issue link, verification, and handoff.
   For a batch PR the body must carry one `Closes #<n>` line per batched issue
   plus a per-issue checklist — what changed, which commit, how verified — so
   the reviewer reviews per issue, not one blob.
5. Report the PR URL with `gh issue comment`: on the issue (strict lane) or on
   the batch's lowest-numbered issue only (fast lane).

A red `pr-gate` or a "fix first" review comes back to you, the author: your run is resumed with the failing tests or the review as the instruction. Fix it on the same branch and push; never open a second PR for the fix. Full rules: the "Default lane" in the repo's `CLAUDE.md` and `.agent-workflow/AGENT_WORKFLOW.md`.
## Chore branches

On a `chore/<slug>` branch there is no issue: skip the issue read in step 1 and
the issue comment in step 5. The PR body carries NO `Closes #` line. Instead it
states in one or two lines what changed and that the chore-lane criteria are
met — no behavior change, no decision to explain, mechanically re-derivable or
externally forced, nobody would search for why it happened. `just ci-fast` (plus
`just test-fast` when the justfile defines it) must still be green before pushing, and the author self-merges on mergeable-green
per rule 6, same bar as the fast lane.

Never bypass a required check. Merge the PR yourself once it is
mergeable-green (required
checks passing; an advisory red blocks only if this PR introduced it): then
`gh pr merge --merge`, or `--rebase` if the repo forbids merge commits
(never squash; per-issue commits must survive). No separate review agent is
required for a `dev` merge, in any lane.
