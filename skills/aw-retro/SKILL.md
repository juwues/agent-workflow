---
name: aw-retro
description: Use when a session or run ends and its friction ledgers should become fixes, when `ledger.sh due` asks for a deep retro, or when asked for a retro, "what slowed us down", "too many rules", or to shrink the instructions.
argument-hint: "[deep] [run_id | ledger dir | ledger file]"
---

# Workflow retro

Turn what agents logged *while* working (`ledger.sh`, global CLAUDE.md) into fewer round trips, fewer errors and checks sized to the change, without growing the instructions. The product is the whole instruction set an agent reads, not the single fix: many small, locally sensible rules add up to a context that buries the important ones. Judge every edit by what it does to that total. A retro whose only output is deleting or merging rules is a good retro; zero edits is a fine outcome. Workers only hand over their ledger.

**Two kinds.** A *session retro* (after a run or session) processes its ledgers: it logs causes, corrects wrong instructions and adds mechanisms, but writes no prose rule for a cause seen once. A *deep retro* (every 7 days or 10 retros, `ledger.sh` tracks it) reads the whole watch list, decides the recurring causes and runs the convergence pass: the big picture is judged there.

**Due, and in a fresh context.** The session owner runs `bash <this skill's dir>/ledger.sh due [run ledger dir]`. Exit 1 (under 5 minutes of friction, nothing `escaped` or `wrong-instruction`, no deep retro due): no retro, say so in one line; the ledgers stay. Exit 0 (a `retro due` or a `deep retro due` line): the owner does not run the steps below in its own long context but starts one `Agent`. When `due` printed `deep retro due`, first `ledger.sh deep-start` (claims it, so a parallel session does not start a second one for 24 hours), then `model:` = `bash ~/.claude/agent-workflow/bin/settings.sh get WF_MODEL_STRONG` and the prompt `/aw-retro deep <ledger dir or file>`; otherwise `WF_MODEL_DEFAULT` and `/aw-retro <ledger dir or file>`; plus the run's `measures` line and anything the ledgers do not hold. Relay its report. Run it inline only when no `Agent` tool exists or the user asks for the retro directly.

## 1. Collect

- Ledgers: the run's dir (`ledger.sh dir <run_id>`) or this session's file (`ledger.sh path`), plus your own.
- Usage: `python3 <this skill's dir>/usage.py summary --since <run or session start date>` (sessions, cost and peak context per role, skills invoked).
- Metrics: per stage wall time (orchestrated: `orca orchestration task-list --run <id> --json --full`, `created_at` → `completed_at`), fix rounds, review findings by severity, every `[check]` line, the profile's "Retro" metric sources.
- The running log (path in the profile's "Retro").

## 2. Find causes

1. Group entries by **root cause**, not symptom. The same cause in two workers' ledgers is the strongest signal of the run.
2. Attribute each to the stage or file that could have prevented it. A Build `spec-gap` is a Specify or spec-template fix; a review finding is an `escaped` against the check that should have caught it.
3. **Scope against checks**, per PR: diff size and area against what ran (`[check]` lines, gate tier) and how long. Record `overkill` (time spent where nothing could break) and `escaped` (defects a cheaper check would have caught). Loosen a check only where its area shows no escapes.

## 3. Decide

Update each matching watch-list row (seen count, last run) or add one; find rows with `grep` by cause, family or id. Then, per cause, the first that fits:

1. **Wrong or unused instruction**: correct or delete it now.
2. **Mechanism**: a script, hook, lint rule, test, gate mapping, template slot or default flag that makes the failure impossible or makes it explain itself (a fact needed only when a command fails belongs in that command's error message, not in prose everyone reads). Apply it when it is small and certain, at any seen count. Required when a written rule was broken twice.
3. **Prose** (a new sentence or clause in any instruction file): only for a cause seen in 2+ runs, merged into the instruction that already covers the area or replacing one (name it). Before writing, ask whether most sessions that load the file need it; a rare case goes where only that case looks (the script's message, a path-scoped rule, the watch row).
4. Otherwise **watch**: the row keeps the fix idea. A single sighting stays here however costly, unless 1 or 2 fits.

- **Effect check**: a `fixed` row whose cause shows up again means the fix did not work; mark it `recurred` and pick a mechanism, never a second sentence of the same rule.
- **No history in rules**: a rule states the instruction and, when not obvious, its reason in a few words. Issue numbers, run ids and minutes lost stay in the watch row and the commit (`retro-check.sh residue <files>` flags cost notes).
- **Size**: before the commit, `bash <this skill's dir>/retro-check.sh delta origin/<default>` per repo; its net bytes go into the report. A file over its cap may not grow (exit 1; `delta` compares against the merge base and skips `docs/` and READMEs): remove at least as much in that file, or leave the fix in the row for the deep retro.
- An always-loaded `CLAUDE.md` over the global "Budget", or a `rule-overload` entry: run step 4.4 on that file now.

## 4. Deep retro

Only when the prompt says `deep` (a session retro skips to step 5). Steps 1 to 3 on the ledgers handed over (if any), then:

1. **Read the whole watch list**, the one place it is read whole (pruning keeps it short). Cluster rows into families by root cause across runs (different ids, same mechanism of failure); a family's seen counts add up.
2. **Recurring causes first.** Rank families by seen count and total minutes. Every family seen 5+ times, and the top 5, gets a decision now: a mechanism that removes the failure class (one more sentence is no decision), an `inbox` issue when that mechanism is too big for a retro, or `accepted: <why the current handling is enough>`. Nothing stays `watching` past a deep retro at 5+ sightings.
3. **Single-sighting rules**: prose added for a row seen once, `fixed` 30+ days ago, never recurred, no `win`: delete it when its failure would be cheap or the code or a tool now makes it obvious.
4. **Convergence pass** over the profile's "Context files", always-loaded and on-demand alike:
   - `retro-check.sh caps <files>`: shrink every file over its cap below it; `retro-check.sh residue <files>`: strip the history;
   - merge rules that say the same thing in two places (one home, pointers elsewhere);
   - delete rules that restate the code, a tool's `--help` or another skill, and rules with no hit (no ledger entry, no `win`) whose failure would be cheap; an instruction to invoke a skill that `usage.py summary` shows was never invoked is dead: delete the call, keep its one-line rule inline;
   - move out of always-loaded files to the targets "Budget" names, and workflow facts to the profile; profile over 15 KB (`bash ~/.claude/agent-workflow/bin/settings.sh profile`): propose the split of `/aw-setup` update mode, never a deletion of project facts;
   - keep anything a `win` entry vouches for.
5. **Prune the log**: rows `fixed`, `accepted` or `dropped` whose last sighting is 30+ days old, and `watching` rows not seen in the last 5 retros, move to `retro-archive.md` beside the running log (grep only, never read whole). `recurred` rows stay.
6. **Trials**: a profile line that starts with `trial` names its end condition and what is recorded. When it has ended, put the comparison in the report and delete the line.
7. `ledger.sh deep-done` before step 6's `due` check. The report names each family decided, the files over cap before and after, and the net bytes (a deep retro should come out negative).

## 5. Measure

Measure the files in the profile's "Context files" (`wc -c`) and what a session really starts with: `python3 <this skill's dir>/usage.py start-context` (tokens of the first model call, median of the latest interactive sessions). Add a row to `retro-size.md` beside the running log, the measured value in its note as `start <tokens>`. When it grew by more than 2,000 tokens against the last row that has one, the same command shows where (tool definitions, skill listing, instruction files): name the cause in the report and fix it or hand it to the user, because every 1,000 tokens here are paid on every call of every session.

## 6. Apply and record

- **Never switch a checkout's branch.** The main checkout is what `~/.claude/skills/*` and `~/.claude/agent-workflow` link to; a branch switch there serves unmerged files to every session at once. Edits to a repo go in a worktree on their own branch (`git worktree add <path> -b chore/retro-<run> origin/<default>`), committed and pushed from there via PR (the body carries a line-leading `No-issue: retro of <run>`, or merge-pr.sh prep refuses it; and a `## Review` section of the lines `route: lead · by: <your model>` and `- none (self-review of the diff: ...)`, checked by `merge-pr.sh review-check` before you report); run the project's verify command (the profile's gate) before the push; remove the worktree after the merge.
- Small, certain edits: apply now with the writing rules of `harvesting-session-knowledge` (if installed; otherwise read first, replace don't append). Method changes go to the agent-workflow repo (`~/.claude/agent-workflow`); project facts go where the profile's "Retro" says.
- Routing: a lesson that names a framework, a tool's flags, a file layout or a project issue is a project fact, however general it feels. It goes to the project's path-scoped `.claude/rules/` (`paths:`) when it is about files, else to the profile. The skill keeps only the generic sentence (the agent-workflow suite's `test-generic.sh` fails on a leak).
- Larger or uncertain ones: an `inbox` issue in the repo that owns the target (global CLAUDE.md rules). A row names a filed issue only by its number. When a filing is denied, retry once as a plain `gh issue create ... --body-file <file>` call (no chaining, no inline body); a second denial becomes "not filed: <reason>" in the row, reported.
- Watch-list rows you acted on get `fixed <date> <file>: expect <effect>`, so the next retro can check it.
- `ledger.sh close <the paths you processed>`, never a bare `close` (it would take the live ledgers of other sessions; a deep retro without ledgers closes nothing) (moves the ledgers into `processed/`, kept 30 days; never `rm` them; records the retro for the deep cadence). Then `ledger.sh due` on the same paths must not say `retro due` again; a `deep retro due` line goes into the report (the next `due` starts it).
- Report one line per change (what, where, which cause), the net bytes from `retro-check.sh delta` and the context-size delta. Spell ids out for the user ("watch list item 7", not "W7").

## Running log format

The running log holds the watch list only; context sizes go to `retro-size.md`, pruned rows to `retro-archive.md`, both beside it. New rows go at the end of their table.

```markdown
## Watch list
| id | root cause | kind | target | seen | last | status |
```

`status`: `watching` | `fixed <date> <file>: expect <effect>` | `recurred` | `accepted: <why>` | `dropped`.

```markdown
## Context size (bytes)
| date | run | <file> | <file> | ... | total | note |
```
