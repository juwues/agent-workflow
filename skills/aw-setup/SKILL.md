---
name: aw-setup
description: "Set up or update agent-workflow in the current repo: detect scripts and CI, draft the profile, create labels, open a PR. Use when the profile is missing or when asked to set up, initialise, onboard or update the workflow."
argument-hint: "[update]"
allowed-tools: Bash(gh auth status*) Bash(gh repo view *) Bash(gh label *) Bash(gh pr create *) Bash(gh pr list *) Bash(git status *) Bash(git diff *) Bash(git log *) Bash(git switch *) Bash(git add *) Bash(git commit *) Bash(git push *) Bash(git remote *)
---

# Set up agent-workflow in this repo

Outcome: the repo has a committed profile (`.claude/issue-workflow.md`, the facts the skills leave open) and config (`.claude/issue-workflow.sh`, the executable facts), the workflow labels exist, and the user knows the next command. The user answers only what the repo cannot tell. Method: `~/.claude/agent-workflow/README.md`, vocabulary: `~/.claude/agent-workflow/docs/vocabulary.md`; templates: `~/.claude/agent-workflow/reference/project-profile.md` and `project-config.sh`.

## 1. Preflight

1. In a git checkout with a GitHub `origin` and `gh auth status` passing; otherwise say what is missing (labels and the PR need both) and continue with files only.
2. `bash ~/.claude/agent-workflow/bin/settings.sh show`: the global settings (models, max workers) apply to every repo; this repo overrides them only where the user wants.
3. A profile or config exists, or the argument is `update`: update mode (section 6).

## 2. Detect

`bash <this skill's dir>/detect.sh` prints the facts (`key: value`; see its header). Then read what it points to: `CLAUDE.md` / `AGENTS.md` (facts already there are referenced from the profile, never copied), product and design-system docs, `.claude/rules/`, the CI workflows (which job is the gate), `package.json` scripts or the `Makefile`. Find the risk areas: paths where a change is expensive or fragile (persistence, auth, payments, migrations, shared hooks, generated code), from the code, `CLAUDE.md` and recent `git log` churn.

## 3. Draft

Fill both templates in the session scratchpad, not in the repo yet:

- Every detected fact goes in; a guess is marked `(guess)`.
- Sections that do not apply are left out, not left empty: with `ui: no`, every section tagged `<!-- ui -->`; for a UI project every non-optional one is written (`settings.sh profile` reports a UI profile that lacks one), Canvas only when a canvas tool is named. "Sprint" only when step 4 asks for it. A missing section means "does not apply" to every skill.
- Config: `WF_PHASE_LABELS=off` only when `issue_statuses: yes` (GitHub's issue status then carries the phase; the cut-over steps are in docs/phase-label-cutover.md); `no` or `unknown`: leave it unset, the labels stay the only phase signal. `WF_PORTS` from the dev script (with or without Orca: the subagent coordinator uses it too), `WF_RISK_GLOBS` from the risk areas, `WF_IGNORE_GLOBS` from the lockfile, `WF_REQUIRED_CHECKS` from `required_check` (else the check names the gate job reports), joined with commas (a name may contain spaces: `CI / quality,build`; `merge-pr.sh prep` refuses a space-separated list), `wf_verify` from the gate script, `wf_install` from the package manager, `wf_setup` when a fresh worktree needs more than that install (an interpreter or venv, per-worktree links), `WF_REGEN_GLOBS` and `wf_regen` from the visual baselines and their update command when the project has them (a baseline-only merge conflict then needs no fix worker). `WF_PROTO_CMD` (how a design prototype preview starts; default `npm run dev`, so the first preview would find out that it does not fit) from `dev_script` and the repo's scripts: leave it unset only when the dev script is one server that reads the `PORT` environment variable (the default command only exports it, it adds no flag; some servers read `PORT`, others take only a flag, so check the server's docs, and when unsure draft it); otherwise draft it, marked `(guess)`, with `{port}` where the port goes (`proto-serve.sh` replaces it and exports `PORT`): a server that takes its port as a flag (pass `--port {port}` through the dev script), a dev script that starts several servers (an API next to a UI), hard-codes its port, lives in a sub-folder or workspace, needs an env var for demo data (name it, the way the repo's docs or `.env` examples do), or is missing. Ask for the command only when the repo shows no way to start it. Model tiers and `WF_MAX_WORKERS` stay global unless the user asks.

## 4. Ask only the gaps

At most two `AskUserQuestion` calls of up to four questions each, the recommended option first with the reason. Ask only what detection left open, typically:

- UI project? (only when `ui: unsure`)
- Gate command (only when several candidates exist or none does)
- Risk areas: the proposed globs to confirm or edit
- Release: `detect.sh` says `changelog: keep-a-changelog` and the user wants releases cut: draft the "Orchestration" `release:` line (template wording; the repo's release rules if it has any). Never offer it otherwise.
- One-way decisions: the default list (`~/.claude/agent-workflow/reference/decisions.md`) plus any the user adds
- Max workers (only if the user wants a repo value; the subagent coordinator reads it too)
- Sprint mode (`~/.claude/agent-workflow/reference/sprint.md`): off (default) / on (`WF_SPRINT=on` in the config) / per run only. On and per run: draft the profile's "Sprint" section (integration branch, light checks, deferred, test build, hardening checklist) from what step 2 found and ask for what it could not. Say in one line that a single run can still sprint ("als Sprint") while the setting is off, as long as the profile has that section.

Then show a short summary of the draft: filled, guessed, left out and why. The user accepts or edits.

## 5. Write, check, commit

1. Write `.claude/issue-workflow.md` and `.claude/issue-workflow.sh`; `bash -n .claude/issue-workflow.sh`; `bash ~/.claude/agent-workflow/bin/settings.sh show` from the repo (the repo values show as `(repo)`).
2. Offer one run of the gate (`wf_verify`); it can take minutes, so ask first. A failure is reported, not fixed here.
3. `bash <this skill's dir>/labels.sh` (creates or updates the lane, phase, marker, inbox and hold labels).
4. Commit only these two files: on a clean or dirty tree, `git switch -c chore/issue-workflow-setup`, `git commit -- .claude/issue-workflow.md .claude/issue-workflow.sh`, push, `gh pr create` (summary: what was detected, asked, left out). The user may instead pick the current branch or no commit. Never merge.

## 6. Update mode

Compare the existing files with the templates and the fresh `detect.sh` output; propose each change, one line why:

- sections that now apply but are missing (e.g. a UI was added), and sections that no longer apply
- commands, scripts or check names that no longer exist
- config variables the template has gained; a config without `WF_PROTO_CMD` whose dev script no longer fits the default (step 3): propose the line, never replace one it has
- a `changelog: keep-a-changelog` fact without a `release:` line in "Orchestration"
- the template version: run `bash ~/.claude/agent-workflow/bin/settings.sh profile`; an older `profile-template` line means the diff above is due, and the update ends by setting the line to the template's number
- size: the same command warns above 15 KB with the section sizes. Offer to split each section over about 3 KB (over 20 KB: propose it first): write `.claude/issue-workflow/<slug>.md` with the full text and leave the heading plus one line `Full text: .claude/issue-workflow/<slug>.md (read when: <stage/step>)` (`reference/stage-sections.md` says which stage reads it). Every heading stays; show the diff first

Never rewrite the user's prose unseen: show the diff and apply only what the user accepts, then section 5 (labels again, commit as `chore: update issue-workflow profile`).

## 7. Report

Detected, asked, left out (and how to add it later: rerun `/aw-setup update`), the PR link, and the next commands: `/aw-specify <n>` or `/aw-build <n>` for one issue, `/aw-ui-design <n>` when the UX is open, `/aw-coordinate <issues>` for several issues at once (Orca workers, or subagents without Orca).
