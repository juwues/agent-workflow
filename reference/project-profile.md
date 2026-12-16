# issue-workflow profile: <project>

<!-- profile-template: 2 -->

<!-- Read by the agent-workflow skills; /aw-setup writes and updates it. Project facts only
     (docs/vocabulary.md "Generic vs project"): reference CLAUDE.md instead of copying it; delete a section that does not apply (a missing
     section means the step does not apply). A "ui" tag comment under a heading marks a section only a project with a
     UI needs. Settings (models, max workers, digest cap): settings.sh show.

     Template version: the `profile-template` line above; /aw-setup update bumps it. `settings.sh show` and
     `settings.sh profile` print one line when a profile has an older version or none.
     Budget: warn above 15 KB, limit 20 KB (`settings.sh profile` prints the section sizes). Over the budget, split.
     Partials: every `##` heading stays; a section over about 3 KB shrinks to one line,
     `Full text: .claude/issue-workflow/<slug>.md (read when: <stage/step>)`. The skills say "the profile's X" and follow
     the pointer only when the step needs it. Which stage reads which section: reference/stage-sections.md.
     Routing a project lesson: about files -> path-scoped `.claude/rules/` (`paths:`); about a workflow step -> this profile. -->

## Labels

- lanes: needs-design → needs-spec → ready
- hold: <e.g. on-hold-after-spec = stop after Specify>; `on-hold` always stops every stage start and the merge
- context labels triage may add: <e.g. new-feature, polish, a11y>

## Sources

- product: <PRODUCT.md, vision doc>
- design system: <DESIGN.md, token files>
- design backlog / audits: <paths, and how an issue names an entry>

## Jobs

<!-- The user's main jobs that every issue names (`reference/issue-rules.md`, "Issue standard"). -->
- list: <path and section, e.g. PRODUCT.md "Jobs to be done", with the IDs>

## Risk areas

<paths and concepts where changes are expensive or fragile; drives the tech check and model tiers>

## Branches

- name: <type>/<n>-<slug>, types fix|feat|test|docs|chore
- worktree notes: <setup quirks in prose; what a script can run belongs in the config's wf_setup>

## Verification

- gate command: <e.g. npm run verify>
- tests: <unit, E2E rules, visual baselines, ports>
- repeat-run command: <how to run one timing or flake test `<n>` times without retries, e.g. `npx playwright test <spec> --repeat-each=<n> --retries=0 --workers=4`; the skills ask for 10 runs for a new timing test, 30 for a flake proof>
- fast checks: <optional; checks that run in seconds and catch what only the full gate would find late (a docs lint, a size budget); Build runs them early and again before the PR>
- extra greps: <checks that caught real misses before>

## Evals

<!-- Optional: only a project with ranking, matching or AI output, where a unit test says "runs" but not "better or worse". Absent: no evals. -->
- measure: <command that scores the cases and prints the metrics>
- cases: <where they live (may be outside the repo when confidential), how a case is added>
- baseline: <metrics and their current values, where recorded>
- regression rule: <when a PR counts as worse, e.g. a metric down by more than a stated margin>
- cost: <only when measuring needs AI or paid calls>

## Pull requests

- screenshots: <how to embed without committing images>
- required in body: <ACs with evidence, review scores, …>

## Decisions

- one-way (ask the user; everything else the agent decides and records): <list; default: the list in `~/.claude/agent-workflow/reference/decisions.md`>
- explicitly two-way: <calls the user trusts agents with, e.g. internal structure, data shape changes with migration>

## Design quality
<!-- ui -->

<!-- Which tool fills each slot. Commands as the agent types them. -->
- brief: <command that produces a confirmed UX brief>
- current-state review: <critique / audit commands for an existing surface>
- variant lenses: <commands or checklists that push variants apart>
- element look: <tool that hot-swaps element variants in the running app, if any>
- build: <how UI is built, refinement verbs>
- gate: <before/after review that must pass before a PR; the full tier, for a new or restructured surface (an isolated sub-agent where it is a long procedure)>
- gate (light): <optional; the check for a state, style or content change of an existing component, e.g. light and dark screenshots against the design doc; absent: `gate` applies to every change>
- polish / detector: <final pass and static detector command>
- design records: <how pattern extraction and design-doc updates happen>

## Components
<!-- ui -->

<how to look up component APIs; never guess props>

## Pattern check
<!-- ui -->

<!-- Optional. Before a UI element is created or changed, the agent finds the existing recurring solution to the same user job and decides reuse / align / diverge alone. -->
- rule: <always-on, path-scoped rule file that holds the procedure, so ad-hoc edits are covered too>
- record: <one line per decision and its grammar; where it goes (PR body for lane work, final report for ad-hoc work)>
- gate: <PR-body check in `wf_pr_body_check`, if any>

## Design feedback
<!-- ui -->

<!-- Optional. A design reason from the user ("because...") builds the design framework only through a proposal the user adopts. -->
- channels: <chat, PR/issue comments, prototype comments, canvas threads, diverge reasons>
- flow: <challenge the reason against convention, product principles and the design system; one verdict; propose; unattended runs file a candidate issue>
- writes: <nothing is written before the user's explicit yes>

## Copy
<!-- ui -->

<!-- Optional. UI copy as its own step: Design decides what text goes where and why (a copy inventory), a copy pass in a fresh context writes the final wording once structure and look are decided. -->
- draft rules: <the few rules prototype copy follows; real draft wording, never lorem ipsum>
- copy inventory: <what Design records per text element: where, purpose, or `convention`>
- copy pass: <skill or procedure that turns the inventory into the `### UI copy` table; rules and vocabulary files>
- Build: <implement the table verbatim; without a table, run the copy pass before the PR>

## Screenshots
<!-- ui -->

- tool: <browser automation skill or command>
- widths: <e.g. 1280 and 390>; themes: <light only | light and dark>
- entry URL: <dev URL with seeded data>

## Prototype
<!-- ui -->

- host: <dev command, URL with seed data, how variants mount>
- switcher: <component path, created on the first proto branch>
- branch: proto/<n>-<slug>, own worktree, never merged
- relaxed: <which hooks or lint rules skip proto branches>
- share: <preview deploys for proto branches, if any>
- data: <local or stub data only>

## Canvas
<!-- ui -->

<!-- Optional. -->
<canvas skill and its profile path, or "none">

## Sprint

<!-- Optional: only a project that sprints (reference/sprint.md). WF_SPRINT sets the coordinator's default, a run's
     "als Sprint" / "ohne Sprint" overrides it; without this section no run sprints. /aw-setup drafts it. -->
- integration branch: <e.g. next; never deployed; created from the default branch at each sprint start>
- light checks: <what a sprint build runs, e.g. lint, typecheck, unit tests for logic and risk areas, one smoke E2E; how hooks and the gate recognise a PR into the integration branch; optionally the design-quality gate (rendered scan, design review/critique): it then runs per sprint build and hardening runs one final pass>
- deferred: <what waits for hardening, e.g. visual baselines, other viewports, the copy pass, the review>
- test build: <one command that builds origin/<integration branch> in a worktree of its own and installs the test app; how long it takes>
- hardening checklist: <the project's steps beyond its full Verification, e.g. a migration or backward-compatible read for a changed persisted shape>

## Devices

<!-- Optional: only a project with WF_DEVICE_GLOBS (the device-check helper, .claude/issue-workflow.sh). -->
- matrix: <the device classes a device check covers, e.g. one phone and one tablet simulator, one emulator>
- may touch: <the simulators, devices and apps the helper may use, e.g. only a dev build>; never: <the user's own apps and data>

## Orchestration

- runner: <Orca, subagents or other>; max workers come from `WF_MAX_WORKERS` (settings): note here only why this repo differs
- executable facts (ports, risk globs, verify, after-merge, deploy check, PR-body check): `.claude/issue-workflow.sh` (template `reference/project-config.sh`)
- merge gate: <what the pre-merge hook runs, overrides, CI status note>
- release: <optional; a repo with a Keep-a-Changelog `CHANGELOG.md` that cuts releases: at a run's end `/aw-coordinate` dry-runs `~/.claude/agent-workflow/bin/release.sh` and asks the user; the project's release rules, e.g. when a release is due>

## Retro

- running log: <committed path, e.g. .claude/retro-log.md>
- context files: <instruction files a run loads: global and project CLAUDE.md, the profile, its partials, rules, skills>
- metric sources: <hook or CI logs with check tier, duration and result>
- edits land: <where and how project-fact edits are committed>
