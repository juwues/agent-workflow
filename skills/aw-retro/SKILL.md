---
name: aw-retro
description: Use when an agent session or orchestration run ends and its friction ledgers should become fixes, or when asked for a retro, "what slowed us down", "too many rules", or to shrink skills, CLAUDE.md or the profile.
argument-hint: "[run_id | ledger dir | ledger file]"
---

# Workflow retro

Turn what agents logged *while* working (`ledger.sh`, global CLAUDE.md) into fewer round trips, fewer errors and checks sized to the change, without growing the instructions. Workers only hand over their ledger. A retro whose only output is deleting or merging rules is a good retro; zero edits is a fine outcome.

**Due, and in a fresh context.** The session owner first runs `bash <this skill's dir>/ledger.sh due [run ledger dir]`. Exit 1 (under 5 minutes of friction, nothing `escaped` or `wrong-instruction`): no retro, say so in one line; the ledgers stay and count towards the next one. Exit 0: the owner does not run the steps below in its own long context but starts one `Agent` on the default tier (`model:` = `bash ~/.claude/agent-workflow/bin/settings.sh get WF_MODEL_DEFAULT`, sonnet unless set) and the prompt `/aw-retro <ledger dir or file>` plus the run's `measures` line and anything the ledgers do not hold, then relays its report. Run it inline only when no `Agent` tool exists or the user asks for the retro directly.

## 1. Collect

- Ledgers: the run's dir (`bash <this skill's dir>/ledger.sh dir <run_id>`), or this session's file (`ledger.sh path`), plus your own.
- Usage: `python3 <this skill's dir>/usage.py summary --since <run or session start date>` (sessions, estimated cost and peak context per role, skills invoked).
- Metrics: per stage wall time (orchestrated: `orca orchestration task-list --run <id> --json --full` (the concise view has no timestamps), `created_at` → `completed_at`), fix rounds, review findings by severity, every `[check]` line, and the profile's "Retro" metric sources (e.g. hook logs).
- The running log (path in the profile's "Retro") and the last context-size row.

## 2. Find causes

1. Group entries by **root cause**, not symptom. The same cause in two workers' ledgers is the strongest signal of the run.
2. Attribute each to the stage or file that could have prevented it. A Build `spec-gap` is a Specify or spec-template fix; a review finding is an `escaped` against the check that should have caught it.
3. **Scope against checks**, per PR: diff size and area against what ran (`[check]` lines, gate tier) and how long. Record both directions: `overkill` (time spent where nothing could break) and `escaped` (defects a cheaper check would have caught). Loosen a check only where its area shows no escapes.

## 3. Decide with the running log

Update each matching watch-list row (seen count, last run) or add one; find rows with `grep` by cause or id, never by reading the whole log. Then:

- **Act** on a cause seen in 2+ runs, or once when it cost ≥ 15 min or an instruction was plainly wrong.
- **Effect check**: a `fixed` row whose cause shows up again means the fix did not work; mark it `recurred` and pick a stronger action below, never a second sentence of the same rule.
- **Drop** rows not seen in the last 5 retros.
- **No endless watching**: a `watching` row seen 5 times gets a decision now: an action from the list below, or `accepted: <why the current handling is enough>`.
- **Trials**: a line in the profile that starts with `trial` names its own end condition and what is recorded. Check each one; when it has ended, put the comparison in the report and delete the line.

Choose the action in this order; the first that works wins:
1. Delete or correct a wrong or unused instruction.
2. Merge into an instruction that already covers the area.
3. Mechanism: script, hook, lint rule, template slot, default flag. Required when a written rule was broken twice.
4. New prose rule, naming what it replaces or why nothing could.

## 4. Converge

Measure the files in the profile's "Context files" (`wc -w`; `wc -c` too for each `CLAUDE.md`) and what a session really starts with: `python3 <this skill's dir>/usage.py start-context` (tokens of the first model call, median of the latest interactive sessions). Add a row to the running log, the measured value in its note as `start <tokens>`. When it grew by more than 2,000 tokens against the last row that has one, the same command shows where (tool definitions, skill listing, instruction files): name the cause in the report and fix it or hand it to the user, because every 1,000 tokens here are paid on every call of every session. Run a convergence pass when the total grew since the last row, an always-loaded `CLAUDE.md` reaches the size budget (global CLAUDE.md "Budget", which also binds step 5 edits), a ledger has `rule-overload` entries, or the last pass is 5+ retros old:

- merge rules that say the same thing in two places (one home, pointers elsewhere);
- delete rules that restate the code, a tool's `--help` or another skill, and rules with no hit (no ledger entry, no `win`) whose failure would be cheap; an instruction to invoke a skill that `usage.py summary` shows was never invoked is dead: delete the call and keep its one-line rule inline;
- move out of always-loaded files to the targets "Budget" names, and workflow facts to the profile;
- profile budget: `bash ~/.claude/agent-workflow/bin/settings.sh profile` (warns above 15 KB, limit 20 KB). Over 20 KB, or growing past 15 KB, propose the split of `/aw-setup` update mode (pointer partials, headings stay), never a deletion of project facts.
- keep anything a `win` entry vouches for.

## 5. Apply and record

- **Never switch a checkout's branch.** The main checkout is what `~/.claude/skills/*` and `~/.claude/agent-workflow` link to; a branch switch there serves unmerged files to every session at once. Edits to a repo go in a worktree on their own branch (`git worktree add <path> -b chore/retro-<run> origin/<default>`), committed and pushed from there via PR (the body carries a line-leading `No-issue: retro of <run>`, or merge-pr.sh prep refuses it; and a `## Review` section of the lines `route: lead · by: <your model>` and `- none (self-review of the diff: ...)`, checked by `merge-pr.sh review-check` before you report); run the project's verify command (the profile's gate) before the push, since a single suite misses the tests that guard the edited file; remove the worktree after the merge.
- Small, certain edits: apply now with the writing rules of `harvesting-session-knowledge` (if installed; otherwise these two: read first, replace don't append). Method changes go to the agent-workflow repo (`~/.claude/agent-workflow`, a link to its checkout; commit and push); project facts go where the profile's "Retro" says.
- Routing: a lesson that names a framework, a tool's flags, a file layout or a project issue is a project fact, however general it feels. It goes to the project's path-scoped `.claude/rules/` (`paths:`) when it is about files, else to the profile. The skill keeps only the generic sentence, with no issue number and no cost note (the agent-workflow suite's `test-generic.sh` fails on such a leak).
- Larger or uncertain ones: an `inbox` issue in the repo that owns the target (global CLAUDE.md rules).
- A retro-log row names a filed issue only by its number. When a filing is denied, retry once as a plain `gh issue create ... --body-file <file>` call (no chaining, no inline body) that differs from the denied one; a second denial, or none to retry, becomes "not filed: <reason>" in the row, reported.
- Watch-list rows you acted on get `fixed <date> <file>` plus the expected effect, so the next retro can check it.
- `ledger.sh close <the paths you processed>` (moves the ledgers into `processed/`, kept 30 days; never `rm` them). Then `ledger.sh due` on the same paths must say skipped: a ledger left behind would trigger a retro at every session end.
- Report one line per change (what, where, which cause) plus the context-size delta. Spell ids out for the user ("watch list item 7", not "W7").

## Running log format

```markdown
## Context size (words)
| date | run | <file> | <file> | ... | total | note |
```

`CLAUDE.md` cells are `<words> / <bytes>`; rows before 2026-11-13 hold `<words> / <lines>` or words only.

```markdown

## Watch list
| id | root cause | kind | target | seen | last | status |
```

`status`: `watching` | `fixed <date> <file>: expect <effect>` | `recurred` | `dropped`.
