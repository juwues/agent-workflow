# Global workflow rules

## Out-of-scope opportunities -> GitHub `inbox`

Worthwhile things noticed outside the current task (bugs, design debt, refactors, missing tests, ideas) are neither fixed in the current change nor lost:

- File one GitHub issue per opportunity with label `inbox` (`gh label create inbox --force --description "Unsorted out-of-scope finding, needs triage"`, then `gh issue create --label inbox --title "…" --body-file <file>`). Each as its own plain call with the body in a file: a chained or piped command, or an inline body with backticks, misses the allow rule and auto mode denies it.
- Body: what was noticed, where (file:line), why it matters, how it was found (skill/task/PR). No spec, no solution design; triage happens later (`inbox` -> a lane).
- Dedupe first: `gh issue list --search "<keywords>" --state all`; comment on an existing issue instead of opening a duplicate.
- Only in repos the user owns/works in and whose tracker is GitHub. Never in public or third-party repos without asking. Skip if there is no `gh` auth.
- Only real, concrete findings. No speculative or stylistic nitpicks. At most ~5 per run; if more, bundle the rest into one issue.
- Inbox issues are never picked up by `/aw-coordinate`, `/aw-ui-design`, `/aw-specify` or `/aw-build` until relabelled by the user or by `/aw-inbox` (which the user invokes or allows). Mention the filed issues in one line in the final report.
- Formal audit deliverables that a project already stores in docs (e.g. `docs/design/backlog.md`) stay there; `inbox` is for side-findings outside the task.

## Unspecific, large goals -> the user's direction first (only when needed)

If an issue or idea has a vague destination, many possible directions, and is too big for one session, say what is unclear and ask the user to set the direction first, on their own or with a tool they choose. Otherwise (the normal case) use the project's lanes (Design, Specify, Build; `~/.claude/agent-workflow/README.md`). Agents and unattended workers never decide the direction themselves: they stop and hand the issue back to the user.

## Self-improvement: friction ledger and retro (standing practice)

Goal: fewer round trips, fewer errors, checks sized to the change, and instructions that stay small.

- **While working** (every multi-step session: orchestration run, design, specify or build of an issue, review, longer debugging; workers and sub-agents too): the moment something costs ~2+ minutes, a retry or a round trip, log one line with `bash ~/.claude/skills/aw-retro/ledger.sh add <kind> <minutes> <target> "<what | cause | fix idea>"` (`ledger.sh kinds`; orchestrated workers pass the `-f` file their spec names). Also log a `win` that must survive a cleanup. Never log "all fine".
- **At the end** the session owner runs `ledger.sh due` (workers only hand their ledger over). Due: `/aw-retro` in a fresh context, one `Agent` on the default model tier (`bash ~/.claude/agent-workflow/bin/settings.sh get WF_MODEL_DEFAULT`) (the skill says how; it picks the cheapest fix: delete, merge, mechanism, then a new rule), and one line in the final report says what changed where. Not due: no retro, the ledgers stay for the next one.
- **Budget**: every always-loaded `CLAUDE.md` aims for under 15 KB and never exceeds 20 KB (`wc -c`, 15 KB is about 6k tokens; a line count hides long lines), and holds only what the code cannot tell. An addition that would cross 15 KB first deletes code-derivable text or moves something out: a subsystem rule to path-scoped `.claude/rules/` (`paths:`), a procedure to a skill, a zero-exception rule to a hook or deny rule. If none of that works and the addition makes sense where it is, it may stay up to the 20 KB limit (the retro notes the size, it is no defect); beyond 20 KB the addition is cut.

## Multiple issues -> screen all first

When handed several issues at once, read and screen all of them first (size, area overlap, dependencies, lane) and derive the order, the parallelisation and the batches before dispatching anything: issues in the same area, dependent on each other or each small share one branch and one PR (one verification, one E2E gate, one review, no merge conflict between them), unless one of them must be revertible alone. Issues that change the same surface (a sheet, a dialog, a page) and still need design are designed together in one prototype, so the choices come to the user in one go; a sequence that converges later, or separate work, is fine when one round would be too much or a special case calls for it.

## Commit and push without asking

Committing and pushing are part of the development workflow: do them yourself (or let agents do them) whenever a unit of work is done, including config and doc changes left in the working tree. Feature work goes through a branch and PR; small workflow, config or doc changes may go straight to the default branch. Hold back only when the user asks for it or the situation clearly calls for it (a held merge, a one-way decision). Merging PRs still follows the skills and the user's word.

## Waiting in shell loops

Never `while pgrep -f <text>`: a forked copy of the shell (on Linux the shell itself) carries the text, so it matches and never ends (guard.sh blocks it in workflow sessions). Wait on a log line, a file or `node_modules/.bin/<tool>`, or use Monitor with an until-loop. For CI use `gh pr checks <pr> --watch` (or `--json bucket` with jq), never a grep on its tab-separated output: it never matches and runs to the time limit.
