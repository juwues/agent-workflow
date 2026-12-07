#!/usr/bin/env bash
# Preflight of /aw-coordinate (SKILL.md section 0, step 1): which runner drives the stages. With the `orca` CLI it is
# Orca; without it (or when asked) the skill runs in subagent mode (subagent-mode.md).
# Run: preflight.sh [--subagents] [--repo <owner/name>]
# --repo: the repo the input names (an issue URL or owner/repo#n). A subagent's worktree is a worktree of the repo the
# session was started in (Claude Code docs, "Worktrees"), so a session in another repo must not go on: exit 70.
# Exit: 0 Orca mode (prints nothing, or one warning line each when Orca is older than ORCA_MIN or gh older than GH_MIN
# of bin/lib.sh: the run goes on), 69 subagent mode: no `orca` on PATH, the session is not an Orca terminal (neither
# ORCA_TERMINAL_HANDLE nor ORCA_CLI_COMMAND set: run-create would fail no_active_sender_terminal), or --subagents. The
# first line on stdout says which and is passed on to the user; with a session repo that can be read, a second line
# names it (and a third that the repo has no profile yet). 70 the session's repo is not the one --repo names (one line
# naming both). 64 usage.
set -u
MODE='subagent mode: the stages run as Claude Code subagents, each in a git worktree of its own. Go on with subagent-mode.md in this skill'"'"'s directory.'
SUB=0 WANT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --subagents) SUB=1 ;;
    --repo) [ -n "${2:-}" ] || { echo "preflight.sh: --repo needs owner/name" >&2; exit 64; }; WANT=$2; shift ;;
    *) echo "preflight.sh: unknown argument: $1 (usage: preflight.sh [--subagents] [--repo <owner/name>])" >&2; exit 64 ;;
  esac
  shift
done
SRC=${BASH_SOURCE[0]}; case $SRC in */*) SRC=${SRC%/*} ;; *) SRC=. ;; esac # no dirname: the PATH may be bare
LIB="$SRC/../../bin/lib.sh"
SESSION=""
if [ -f "$LIB" ]; then
  # shellcheck source=../../bin/lib.sh
  . "$LIB"
  SESSION=$(WF_REPO="" wf_repo_slug 2>/dev/null) || SESSION=""
fi
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
if [ -n "$WANT" ] && [ -n "$SESSION" ] && [ "$(lower "$WANT")" != "$(lower "$SESSION")" ]; then
  echo "This session is in $SESSION but the input names $WANT: stages run in worktrees of the session's repo. Start Claude Code in a checkout of $WANT (or, for an issue of another repo on purpose, run without --repo)."
  exit 70
fi
repo_lines() { # the session repo, for subagent mode
  [ -n "$SESSION" ] || return 0
  echo "Session repo: $SESSION (the subagents' worktrees, issues and PRs are this repo's; to work on another repo, start Claude Code in its checkout)."
  local root; root=$(git rev-parse --show-toplevel 2>/dev/null) || return 0
  [ -f "$root/.claude/issue-workflow.md" ] || echo "No .claude/issue-workflow.md in $SESSION: /aw-setup creates the profile."
}
if [ "$SUB" = 1 ]; then echo "Asked for $MODE"; repo_lines; exit 69; fi
if command -v orca >/dev/null 2>&1 && [ -z "${ORCA_TERMINAL_HANDLE:-}${ORCA_CLI_COMMAND:-}" ]; then
  echo "\`orca\` is on PATH but this session is not an Orca terminal (no ORCA_TERMINAL_HANDLE; run-create would fail): $MODE"
  repo_lines
  exit 69
fi
if command -v orca >/dev/null 2>&1; then
  if [ -f "$LIB" ]; then
    note=$(wf_orca_note) || note=""
    [ -z "$note" ] || echo "Warning: $note"
    note=$(wf_gh_note) || note=""
    [ -z "$note" ] || echo "Warning: $note"
  fi
  exit 0
fi
echo "No \`orca\` on PATH (https://github.com/stablyai/orca is optional): $MODE"
if [ -f "$LIB" ]; then
  note=$(wf_gh_note) || note=""
  [ -z "$note" ] || echo "Warning: $note"
fi
repo_lines
exit 69
