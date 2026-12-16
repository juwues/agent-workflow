# shellcheck shell=bash
# agent-workflow global settings: ~/.claude/agent-workflow-settings.sh (install.sh creates it from this template).
# Sourced by the agent-workflow scripts after the built-in defaults and before the repo's
# .claude/issue-workflow.sh, so a repo overrides anything here. Any WF_* from reference/project-config.sh may also go
# here (e.g. WF_MAX_WORKERS for every repo). Check the result with:
#   bash ~/.claude/agent-workflow/bin/settings.sh show
# Uncomment a line to change it; the value shown is the default.

# --- Models: a Claude Code alias (sonnet, opus, haiku, ...). default, strong and fast are also passed to the Agent
# tool's `model:` for subagents, which takes an alias only; heavy is used for workers alone and may be a full model ID. ---
# WF_MODEL_DEFAULT=sonnet     # normal lead, design and fix workers; Design's tech check; the session retro
# WF_MODEL_STRONG=opus        # coordinators, reviewer and delta-review workers, the one root-cause subagent of a stuck lead, the deep retro
# WF_MODEL_FAST=haiku         # mechanical subagents: rg audits, copy sweeps, PR-body checks
# WF_MODEL_HEAVY=opus         # lead and design workers for a new feature, a bigger UI change or complex technical work

# --- Orchestration ---
# WF_MAX_WORKERS=3            # concurrent workers in a Run
# WF_MACHINE_MAX_WORKERS=6    # dispatched workers of ALL Runs on this machine; next.sh holds starts at the cap (0 = off)
# WF_LOAD_MAX=auto            # next.sh holds starts while the 5-minute load average is above this (auto = 1.5 x CPUs, 0 = off)
# wf_heavy_jobs() { ...; return 0; }   # heavy non-worker jobs of the machine, one line each, one slot each (reference/project-config.sh)
# WF_DIGEST_CAP=2h            # the oldest unannounced decision request waits at most this long for the digest
# WF_NO_WAIT_CI=0             # 1 = merge prep does not wait for pending checks (a failed check still blocks)
# WF_PHASE_LABELS=on          # off = the skills stop writing phase:design / phase:build; GitHub's issue status carries the phase alone
# WF_PR_ATTRIBUTION=on        # off = guard.sh no longer requires the "Generated with [Claude Code]" line in a PR body (gh pr create / gh pr edit)
# WF_SPRINT=off               # on = /aw-coordinate runs user-testable issues as a sprint by default (reference/sprint.md); needs the profile's "Sprint"

# --- Comments and logs ---
# WF_COMMENT_CAP=1500         # visible characters per agent issue comment (decide.sh check, guard.sh)
# WF_ISSUE_LOG_DIR="$HOME/.claude/issue-logs"   # per-issue coordination logs, outside every work tree

# --- Recorded by install.sh: rerun install.sh to change them ---
# WF_INSTALLED_REV=           # the checkout commit of the last install or `install.sh --update` (what --update reports from)
