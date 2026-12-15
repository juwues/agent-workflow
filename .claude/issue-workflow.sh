# shellcheck shell=bash
# issue-workflow config for agent-workflow (sourced by the bin/ scripts; template: reference/project-config.sh).
# Shell scripts only: no dev server (default WF_PORTS stay unused), no build, no deploy, no PR-body check.

# GitHub's issue status carries the phase alone (cut-over, docs/phase-label-cutover.md): no phase:design / phase:build labels.
WF_PHASE_LABELS=off

# Hooks and always-loaded files every session runs: a bug there breaks all sessions, so these PRs get a separate reviewer.
WF_RISK_GLOBS=(
  'bin/guard.sh'
  'bin/merge-pr.sh'
  'bin/worker-done-stop.sh'
  'global/CLAUDE.md'
  'install.sh'
)

# cwd: the PR's worktree. The suites and their order live in test.sh (CI runs the same file); quiet on a pass,
# runs them in parallel and stops once one fails, showing it (#225).
wf_verify() {
  local out
  out=$(bash test.sh --fail-fast 2>&1) && return 0
  echo "verify failed:"; printf '%s\n' "$out" | grep -v '^ok    '
  return 1
}

# Reruns install.sh (relinks ~/.claude/skills and the global CLAUDE.md). Tests override it.
wf_install_skills() { bash "$PWD/install.sh"; }

# cwd: the main checkout, which ~/.claude/skills/* point into: bring it to origin/main so merged skills go live.
wf_after_merge() {
  local old new
  [ "$(git branch --show-current)" = main ] || { echo "after-merge: main checkout is not on main, not updated"; return 1; }
  git fetch -q origin main || { echo "after-merge: fetch failed"; return 1; }
  old=$(git rev-parse HEAD)
  git merge -q --ff-only origin/main || { echo "after-merge: cannot fast-forward main (local changes or commits?)"; return 1; }
  new=$(git rev-parse HEAD)
  [ "$old" != "$new" ] || return 0
  # install.sh links one directory per skill: a changed skills/ listing (added, removed, renamed) or install.sh itself needs a rerun
  if [ "$(git ls-tree --name-only "$old" skills/)" != "$(git ls-tree --name-only "$new" skills/)" ] ||
     ! git diff --quiet "$old" "$new" -- install.sh; then
    wf_install_skills >/dev/null || { echo "after-merge: install.sh failed"; return 1; }
    echo "after-merge: reran install.sh"
  fi
}

# release.sh runs it before a release ($1 = the version; docs/releasing.md): the Orca in use must be the reviewed one.
wf_release_check() {
  local v; v=$(wf_tool_version orca)
  [ -n "$ORCA_TESTED" ] || { echo "ORCA_TESTED unknown (skills/aw-orca-review/snapshot/version unreadable)"; return 1; }
  [ -z "$v" ] || ! wf_version_lt "$ORCA_TESTED" "$v" || { echo "Orca $v is newer than ORCA_TESTED $ORCA_TESTED: run /aw-orca-review first"; return 1; }
}
