# Sprint mode

Loaded when a run sprints: by `/aw-coordinate` (the coordination rules' "Screening" points here), by `/aw-build` for a sprint build, by `/aw-setup` for the profile section. Project facts: the profile's "Sprint" (integration branch, light checks, deferred, test build, hardening checklist). Decisions and parking: [decisions.md](decisions.md).

Goal: the user tries several user-testable issues together in one test build and gets the next iteration fast. Sprint builds are quick (happy path plus the cases the issue names, production-quality code in the project's real components, the light checks only) and merge into the **integration branch**; one **hardening run** per sprint brings the whole sprint to full verification before it reaches the default branch. Sprint defers verification depth, it never reduces it.

## Switch

- `WF_SPRINT` (`settings.sh get WF_SPRINT`): `on` = a hand-off sprints unless the user says "ohne Sprint"; `off` (default) = the classic flow unless the user says "als Sprint". The user's word holds for that run only.
- No "Sprint" section in the profile: the run is classic; say in one line that `/aw-setup update` adds the section.
- One sprint per repo at a time (one integration branch). A sprint issue handed off while a sprint runs joins it until its hardening starts; after that it waits for the next sprint.

## Triage

Part of screening: each issue goes into one of three groups, shown to the user as a few lines of the plan. Then go on: the user may object, nothing waits for approval.

- **This sprint**: behaviour the user can try in the test build and where a test iteration is likely (values to taste, a new flow, a look).
- **No sprint** (classic flow, full verification): nothing user-testable (infra, docs, tooling, the workflow), a clear bug fix with nothing to taste (classic is shorter end to end, even when the user could test it; unless it shares a surface with a sprint member, then it joins the sprint), releases and other outward-facing actions, a fix that must reach the default branch now.
- **Later sprint**: no shared test session with the rest (a surface the user tests apart), the sprint already holds about 6 issues (guide: 3-6), or it depends on a sprint issue the user must accept first.

A `needs-design` issue runs Design as usual and joins the sprint once its UX decision is recorded.

## Start

1. **Tracker**: an open issue with label `sprint` whose body starts with `<!-- sprint-tracker -->` is the running sprint: resume it ("Recovery"), add the new members; one whose members are all closed or dropped is a finished sprint that the sweep closes (`sprint-close.sh`), never resumed. Else create one: `gh label create sprint --force --color FEF2C0 --description "Sprint: built into the integration branch, tested by the user, hardened together"`, then `gh issue create --title "Sprint <YYYY-MM-DD>: #a #b" --label sprint --body-file <file>` with the marker, a line `` Integration branch: `<ib>` `` (the sweep reads it) and one table row per member: `| #<n> <title> | <state> | <PRs into the integration branch> |`. States: `building`, `testing`, `change`, `passt`, `dropped`, `hardening`. You own this body and rewrite it after every change; the thread holds only test rounds, hardening questions and the hardening PR. Label each member `sprint`.
2. **Integration branch** `<ib>`, ref commands only (never switch the main checkout): `git fetch origin`; missing, or `git merge-base --is-ancestor origin/<ib> origin/<default>` holds: `git push origin origin/<default>:refs/heads/<ib>` (create or fast-forward). Commits outside the default branch and no open tracker before this run: never reset; a decision request on the tracker (keep and look first, or reset), the sprint parks.
3. **Builds**: one `spec.sh sprint <n>` per member (batches as screening says, `--batch`), in parallel within `WF_MAX_WORKERS`; tier as for a lead.

## Sprint build

What a `spec.sh sprint` worker, or `/aw-build <n>` told "als Sprint", does instead of `/aw-build`'s branch base, step 5 (its Look comment included) and steps 7.2, 7.3 and 7.5 (7.4 stays: PR link logged, status In review):

- **Branch**: the profile's name, `-<k>` appended from the second iteration on. Before the first commit: `git fetch origin` and `git reset --keep origin/<ib>` (a fresh worktree starts on the default branch). Before the first push (7.2): `git fetch` and `git rebase origin/<ib>`; after it (a retry or a continued PR), `git merge origin/<ib>`. Never the default branch. A PR of the issue already merged into `<ib>` and its branch are an earlier iteration, not work in progress.
- **Verify**: the profile's light checks; where the profile lists the design-quality gate among them (rendered scan, design review or critique), it runs per sprint build. Each AC still gets evidence (a check, a test, a manual run) or goes under "Deferred to hardening".
- **AC self-check** before `READY`: run the app once and walk each AC along the `## Try this` lines, then a short interaction check of what the build changed (keyboard focus, a double submit or two drafts open at once, a narrow window). A defect found is fixed before `READY`; a check that cannot run goes under "Deferred to hardening". Use the profile's run or test-build command; where the app cannot be started, say so under "Deferred to hardening". The pilot's duplicate-entry bug and a wrapping gap only surfaced in hardening or on main.
- **PR**: before `gh pr create --base <ib>` the issue carries `ready` (a skipped Specify is a failed build); `gh pr create --base <ib>`; body: summary, ACs as a checklist with evidence, `Closes #<n>`, a line-leading `Sprint: <ib>`, `## Try this` (2-5 lines: what the user does in the test build to see it), `## Deferred to hardening` (every skipped check, case or AC). No `## Review`, no `merge-pr.sh route`, no Look comment (the test round shows it).
- **Report** `READY #<n> PR <url> route=sprint`. Run by hand: report the PR and that the coordinator or the user merges it into `<ib>`. Never merge.

## Merge and test round

The coordinator, on each `READY … route=sprint`:

1. Holds first: a `WF_HOLD_LABELS` label (`settings.sh get WF_HOLD_LABELS`) or `needs-decision` on the PR or the member: no merge, it waits like any held merge. Then `gh pr checks <pr>`: pending, later; failed, one retry as a sprint stage on the same worktree (`--pr`, `--wt`, the failure in `--extra`). Green: `gh pr merge <pr> --squash --body "Sprint #<tracker>: #<n>"` as its own call; from a session outside the PR's repo run `merge-pr.sh gate <pr> -R <owner/repo> [-C <checkout>]` first (awaited background command) and add `--match-head-commit <sha> -R <owner/repo>` from the line it prints (guard.sh refuses the merge otherwise). No `merge-pr.sh prep` or `after`: the light checks are the gate, and the default branch's after-merge steps do not apply. The commit body names no closing keyword, so a dropped issue is never closed by a later merge. Row: `testing`, PR added. `merge-pr.sh sweep` removes the worktree later.
2. When every member in `building` or `change` is merged (one parked on a decision does not hold the round): run the profile's test-build command once, from the main checkout, with the Bash tool's `run_in_background` and `timeout: 7200000`; it builds `origin/<ib>` on its own. A failed build: a sprint stage on the member the error names; unclear, a decision request on the tracker.
3. Post the round: `decide.sh request <tracker> <file>`, line 1 `Sprint test round <k>: the test build is installed; try it, then answer per issue`, one question per member in `testing`: `1 #<n> <short title without : or |>: A ★ (passt) · B (change: say what) · C (drop)`, then the try-this lines as `+` bullets (Tandem reads `-` lines as options; more than the comment cap goes into one `<details>`). `ok` = every one passt. The digest and the sweep work as for any request.

## Answers

After `decide.sh resolve <tracker> …`, per member:

- **passt**: row `passt`.
- **change** (the text after `B`, or free text naming the issue): row `change`; the user's words verbatim onto the member (`decide.sh note <n> "Sprint round <k>, change request (user): <words>"`) and into a file for `--extra`; then a sprint build. All changes of one round are screened together (same area or each small: one batch).
- **drop**: row `dropped`; hardening reverts it.
- **no answer** (`reads as … no answer`): stays `testing`, asked again next round.

An answer the user gives in chat about a sprint member (not as a reply on the tracker) goes onto the tracker first: `decide.sh answer <tracker> "<text>"`, then `decide.sh resolve <tracker> "<text>"`, so the tracker's request is resolved and `needs-decision` is dropped; closing the member by hand does neither.

After the iterations merge, the next test round asks about the changed members only. Every member `passt` or `dropped`: hardening.

## Hardening

- One worker per sprint: `spec.sh harden <tracker> --branch <ib>` in a new worktree; tier heavy when a member was, else default. Rows: `hardening`.
- It reverts the dropped members' squash commits, merges the default branch in, runs the full verification for every accepted member plus the profile's hardening checklist (e.g. a migration or backward-compatible read for a changed persisted shape) and each PR's "Deferred to hardening" items, then opens one PR `<ib>` → default branch with `Closes` per accepted member and the tracker, and runs the review route like a lead.
- **Hardening rule**: fix only what changes no visible behaviour. A fix that restores correct behaviour nobody accepted (a bug that contradicts an AC or breaks the app, e.g. a duplicate entry, a crash, lost data; never a look or flow the user passed in a test round) may change visible state: the hardening PR names each such fix under its own heading and the tracker gets one note line (`decide.sh note <tracker> …`). A change to a flow, text or look the user accepted is a decision request on the tracker, never a silent fix.
- **Gate runs**: the full E2E gate runs once, on the final head, where the project's gate allows it (no intermediate full run plus a merge gate run of the same head; intermediate runs select only the specs a fix touches). When a sprint changed shared geometry (widths, spacing), the gate tier is widened to cover the specs that measure layout. A profile that lists the design-quality gate under "light checks" has it run per build and once more in hardening over the merged state (not also under "deferred").
- Merge it the classic way: `merge-pr.sh prep`, the merge its `ready:` line names (a session outside the repo: `merge-pr.sh gate` first, then the line the gate prints), `merge-pr.sh after`. That closes the accepted members and the tracker, and `after` deletes `<ib>` on origin with the merged head; the next sprint recreates it (Start). Dropped members stay open without `sprint`, with a note of the user's reason, and return to screening in their lane; their merged sprint PRs and branches are history, never work in progress for a later classic build.

## Recovery

The tracker is the durable state: its rows, its requests (`decide.sh status`), the PRs into `<ib>` (`gh pr list --base <ib> --state all`) and, in subagent mode, `plan.sh` (step `sprint` = an open sprint PR to merge). A row whose PR is merged is at least `testing`; a merged hardening PR closed everything. A tracker that is still open although every non-dropped member is closed and no open PR belongs to the sprint is stale: `sweep.sh` closes it (`sprint-close.sh`: it keeps any tracker it cannot prove finished, one `kept tracker` line each, among them one whose integration branch still holds commits the default branch lacks; an open decision request does not keep it); do not resume it. `merge-pr.sh prep` refuses a PR that closes a sprint member without `Closes #<tracker>`. Resume, never duplicate.
