# issue-workflow profile: agent-workflow

<!-- profile-template: 2 -->
<!-- Facts the code cannot tell. Executable facts: `.claude/issue-workflow.sh`. Method: README.md; vocabulary: docs/vocabulary.md.
     No UI here (shell scripts and Markdown), so there is no Design quality, Pattern check, Design feedback, Screenshots,
     Prototype, Canvas or Components section: those steps do not apply. -->

## Labels

- lanes: needs-design → needs-spec → ready; phase:design, phase:build; hold: on-hold (no stage, no merge), on-hold-after-spec, do-not-merge
- also used: needs-direction (fog), inbox (out-of-scope finds, global CLAUDE.md), agent-decided, needs-decision, ux-impact (never set here: no UI)

## Sources

- method: `README.md`; vocabulary: `docs/vocabulary.md`; templates: `reference/project-profile.md`, `reference/project-config.sh`, `reference/global-settings.sh`; per-repo setup: `/aw-setup`
- no product doc, design system or design backlog

## Risk areas

- `~/.claude/skills/*`, `~/.claude/agent-workflow` (the skills run `bin/` and read `reference/` through it) and `~/.claude/CLAUDE.md` are symlinks into the main checkout (`install.sh`): a merge changes every session of the user as soon as the main checkout is pulled (`wf_after_merge` does that). Never edit the main checkout by hand.
- Hooks and always-loaded files (a bug breaks every session; globs in `WF_RISK_GLOBS`): `guard.sh`, `merge-pr.sh` (the merge gate: a lead's self-review missed mediums twice), `worker-done-stop.sh`, `global/CLAUDE.md`, `install.sh`. PRs touching them get a separate Opus reviewer.
- `lib.sh` is sourced by every `bin/` script and by `install.sh`; a bash-3.2-incompatible construct breaks macOS runs: run its suite with `/bin/bash` (the gate uses the `bash` on PATH).

## Branches

- name: `<type>/<n>-<slug>`, types fix|feat|test|docs|chore
- issue numbers: `#1`-`#49` in code, docs and commits refer to the private archive `juwues/agent-workflow-archive` (`gh issue view <n> -R juwues/agent-workflow-archive`).
- worktree notes: Orca worktrees live in Orca's workspace directory; no dependencies to install.

## Verification

- gate command: `bash test.sh` = every `bin/test-*.sh`, `skills/*/test-*.sh` and `.claude/test-*.sh`, one summary naming the failed suites; `wf_verify` runs it with `--fail-fast`. The suites run in parallel (`TEST_JOBS`, default half the CPUs, at most 6; `TEST_JOBS=1` serial): about 4 min alone, longer while parallel workers run suites; start it with `run_in_background` and `timeout: 3600000` (the foreground limit is 2 min); run the suites that touch your change while working, `bash test.sh` before the PR.
- CI: `.github/workflows/test.yml` runs `test.sh` on `macos-latest` (bash 3.2) and `ubuntu-latest` on every PR and on pushes to `main`; a Linux-only failure is fixed in the PR that shows it.
- leak lint: `.claude/test-generic.sh` (in the suite) fails when `skills/**/*.md` or `reference/*.md` names a stack, a file layout or a 3+-digit issue; a deliberate exception is one line with its reason in `.claude/generic-allowlist.txt`.
- shellcheck on touched scripts when installed (it was not on this machine).
- fast checks: `bash .claude/test-docs.sh` (seconds): README under 12000 bytes (a 2-line addition can cross it), the optional-skill mention lint, links; run it first for any docs, skill or README change.
- extra greps: after renaming or removing a script, skill or section, `rg` the old name in `bin/`, `skills/`, `global/`, `README.md`, `reference/` (skills point to profile sections by name: "the profile's X").

## Pull requests

- required in body: summary, ACs as a checklist with evidence (test name or command output), what was left out. No screenshots, no E2E.

## Decisions

- one-way: the default list (`reference/decisions.md`) plus anything that edits `~/.claude` settings or runs `install.sh` outside `wf_after_merge`.
- two-way: script internals, test layout, wording of skills, what goes into the profile.

## Orchestration

- runner: Orca; max workers: the default 3 (`WF_MAX_WORKERS`), 6 on the machine (`WF_MACHINE_MAX_WORKERS`)
- executable facts: `.claude/issue-workflow.sh` (risk globs, verify via `test.sh`, after-merge); no build, deploy check or PR-body check
- merge gate: no pre-merge hook; CI as under "Verification". `merge-pr.sh prep` runs `wf_verify`; `merge-pr.sh after` fast-forwards the main checkout and reruns `install.sh` when `skills/*` dirs or `install.sh` changed.
- release: `docs/releasing.md` says when one is due; the generic run-end step of `/aw-coordinate` applies: when `## [Unreleased]` has entries, `bin/release.sh --dry-run` and a question in the final report; the release itself only on the user's go.

## Retro

- running log: `.claude/retro-log.md`
- context files: `global/CLAUDE.md` (words / lines), this profile, all `skills/*/SKILL.md` (summed); no project `CLAUDE.md`
- metric sources: none
- edits land: committed on a `chore/` or `docs/` branch via PR, like any change
