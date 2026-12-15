# Decide and hand over

Read by `/aw-ui-design` at section 9 of its `SKILL.md` once the user has chosen a variant; section 8 points to its flow walk-through paragraph before that.

**Flow walk-through first.** When the change moves, removes or rewrites anything by itself (a rule, a trigger, a sync, a rollover) and no round walked the whole flow yet, the last round does that before the decision (a new round, section 8): the main path, each skip and edge path, absence or night work, what is written to a connection and when, and who or what triggers each change. The user confirms it; only then write `## UX decision` and cut sub-issues. A rule reversed after the build costs a day.

1. One bounded current-state-review pass of the profile's tool on the **chosen** variant only (prototype: rendered page; sketch: the frames). Unattended: one pass, no overlay, no live server. Findings that change the design go into the decision; others become "known issues" in it.
2. **Copy pass** (when the profile has a "Copy" section): one sub-agent (`model:` the default tier) runs the profile's copy pass with the chosen variant's copy inventory, its screenshots and the decision draft, in a fresh context. It returns the `### UI copy` table plus `Structure changes` (copy elements added, removed or merged, each with a reason; never layout or flow) and `Convention-only`. No new round for them: name them in the Decision comment, so the user sees every change made after their choice.
3. Write the decision into the issue body: keep the existing body, rewrite `## Solution` to the chosen shape (2-5 lines), add or replace a `## UX decision` section, and below it `## Acceptance criteria` with the UACs: observable behaviour of the chosen variant, one line per story and per state named under **States**, then the profile's default ACs for UI. Specify adds technical ACs below them and does not rewrite them.
   ```markdown
   ## UX decision
   **Chosen:** <variant name> (round <k>), because <one line>. Rejected: <names, one line each>.
   **Stories:** <the final user stories, one line each>
   **Flow:** <steps the user takes, one line each; with automatic changes also the skip and edge paths, connection writes and triggers, as confirmed in the walk-through>
   **Layout:** <structure at desktop and at mobile width; link the screenshots comment>
   **States:** empty / loading / error / first run / many items: <behaviour each>
   **Copy intent:** <only without a profile "Copy" section: what each key text says, in the UI language; final keys come in Build>
   **Patterns:** <the chosen variant's Pattern-check lines, when the profile has a Pattern check>
   **Known issues:** <from the review pass, or none>
   **Prototype:** branch `proto/<n>-<slug>` (reference only: rebuild properly, never merge or cherry-pick) · preview <url>

   ### UI copy
   <the copy pass's table, Structure changes and Convention-only lines, verbatim; Specify and Build keep it as is>
   ```
4. Relabel: `--remove-label needs-design --add-label needs-spec --add-label ux-impact` (`gh label create ux-impact --force --color C5DEF5 --description "Changes what the user sees: Look after Done"`), then `~/.claude/agent-workflow/bin/issue-status.sh phase $issue backlog` (status Backlog, `phase:design` removed; a redesign also drops the old lane label the chosen lane replaces). The issue is back in the Backlog until Specify or Build starts. Straight to `ready` only when the tech check rated the chosen variant S with no risk area **and** the UACs need no technical ACs to be buildable.
5. Post a short "Decision" comment (chosen variant, label change, the copy pass's structure changes, link to the body section) with `~/.claude/agent-workflow/bin/decide.sh note $issue "<text>"`, or from a file whose first line is `<!-- decision-note -->` (also with `--attach`): an unmarked comment reads as the user's, and `decide.sh status` then shows it as a change request.
6. Leave the proto branch pushed (it is the record) and remove its local worktree only if you created it and it is clean.
