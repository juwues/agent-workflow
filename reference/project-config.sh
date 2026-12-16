# shellcheck shell=bash
# issue-workflow config: <project>/.claude/issue-workflow.sh, sourced by the agent-workflow scripts
# (spec.sh, merge-pr.sh, guard.sh). Executable project facts only; prose facts stay in .claude/issue-workflow.md.
# Every variable has a default (lib.sh); a function left undefined means that step does not apply. Load order: defaults,
# then ~/.claude/agent-workflow-settings.sh (models, max workers, digest cap for every repo; template
# reference/global-settings.sh), then this file, which wins. /aw-setup writes it; check the result with
# bash ~/.claude/agent-workflow/bin/settings.sh show
# Functions run with the cwd noted; keep them quiet on success and print one line on failure.

WF_PORTS=3101-3105                    # dev-server/E2E ports, one per concurrent worker (spec.sh)
WF_PROTO_PORTS=3111-3119              # prototype previews that stay up until the issue leaves Design (proto-serve.sh); outside WF_PORTS
# WF_PROTO_CMD="npm run dev"           # how a preview starts, run in the worktree (sh -c): {port} is replaced by the preview port, PORT is exported too. For a dev server that ignores PORT or lives in a subfolder: "npm --prefix ui run dev -- --port {port} --strictPort"
# WF_MAX_WORKERS=3                    # concurrent workers in the Run; usually set globally, here only to differ
# WF_MACHINE_MAX_WORKERS=6            # workers of all Runs on this machine (next.sh holds starts at the cap, 0 = off) and WF_LOAD_MAX=auto (hold while the 5-minute load is above it, auto = 1.5 x CPUs, 0 = off): machine-wide, so set them globally
# wf_heavy_jobs() { pgrep -x mybuild >/dev/null && echo "mybuild"; return 0; }   # heavy non-worker jobs running now (a native build,
#   a booted simulator, a build daemon), one line each: next.sh counts each as one slot of WF_MACHINE_MAX_WORKERS. End with
#   `return 0` (a failing or >10 s hook counts nothing); check it with `next.sh budget`. Machine-wide: the global settings file
#   serves every repo; a repo's definition replaces it.
# WF_MODEL_HEAVY=opus                 # any WF_MODEL_* tier (install.sh sets them globally), here only to differ
WF_RISK_GLOBS=()                      # quoted globs, e.g. ('store/**' 'server/**'): PRs touching them get a separate reviewer; ** = any depth
WF_IGNORE_GLOBS=(package-lock.json)   # not counted for the diff-size route
WF_REGEN_GLOBS=()                     # generated files, e.g. ('tests/e2e/**/*.png'): a prep merge conflict limited to them takes the base's version and runs wf_regen (below); empty = abort as for any conflict. A verify that rewrites them with the same bytes still counts as a recorded verify
WF_DIRTY_OK_GLOBS=(package-lock.json) # uncommitted files merge-pr.sh prep allows in the PR worktree (setup-made, e.g. a lockfile `npm install` rewrote); any other change or untracked, not-ignored file is NOT READY
WF_REVIEW_LINES=400                   # changed lines above which the route is reviewer
# WF_DEVICE_GLOBS=('native/**')       # changed files that call for the device-check helper (device-check.sh due, the lead's route step); empty = none
# WF_DEVICE_SKILL=device-verify       # the project skill that helper runs (its matrix and limits: the profile's "Devices")
# WF_DEVICE_LOCK_TTL=2h               # a machine device lock older than this is stale and taken over
WF_HOLD_LABELS="on-hold on-hold-after-spec do-not-merge"   # PR or issue labels that hold a merge (on-hold always counts, and also stops every stage start)
# WF_PHASE_LABELS=on                               # off = no phase:design / phase:build writes; GitHub's issue status carries the phase alone
# WF_PR_ATTRIBUTION=on                             # off = guard.sh no longer requires the "Generated with [Claude Code]" line in a PR body; usually set globally
# WF_SPRINT=off                                    # on = /aw-coordinate sprints by default (reference/sprint.md, the profile's "Sprint"); a run's "als Sprint" / "ohne Sprint" overrides it
WF_REQUIRED_CHECKS=""                 # GitHub checks prep waits for, comma-separated names as GitHub shows them (e.g. "CI / quality, build"); empty = every reported check must not fail and every workflow run of the head must be completed
WF_NO_WAIT_CI=0                      # 1 = prep does not WAIT for pending checks (a failed check still blocks)
WF_PREP_SKIP_DISJOINT=1              # 1 = prep skips the CI round when the base change touched none of the PR's files (merged tree verified locally, nothing pushed, the pushed head's CI decides); 0 for a repo whose branch protection requires an up-to-date branch
WF_CHECKS_TSV=""                      # gate log with the PR head SHA per row, printed by merge-pr.sh after

# cwd: the PR's worktree, after the base branch was merged in.
# wf_verify() { npm run verify; }
# wf_build_needed() { git diff --name-only "$1"...HEAD | grep -Eq '^(package\.json|build\.config)'; }   # $1 = origin/<base>
# wf_build() { npm run build; }
# wf_install() { npm ci; }   # prep runs it in the PR worktree when merging the base brought a package.json change, and as the
#   one-time setup of a worktree when wf_setup is not defined
# wf_setup() { npm ci && python3 -m venv .venv && .venv/bin/pip install -q -r requirements.txt; }   # one-time setup of a fresh
#   worktree (dependencies, interpreter or venv, per-worktree links): prep runs it once per worktree before the merge and
#   verify, wt.sh init (subagent mode) right after the branch switch. Marker: wf-setup in the worktree's git dir (delete it
#   to run the setup again; a changed definition runs it again by itself). What it creates must be gitignored or in WF_DIRTY_OK_GLOBS.
# wf_regen() { npx playwright test --update-snapshots; }   # $@ = the conflicted WF_REGEN_GLOBS files, holding the base's version; prep
#   commits what it changes inside the globs, verifies and pushes. A change outside them or a failure undoes the merge.
#   The regenerated baselines show the merged state nobody looked at: prep names them in its output.

# cwd: the main checkout, after the merge.
# wf_after_merge() { [ "$(git branch --show-current)" = main ] && git fetch -q origin main && git merge -q --ff-only origin/main; }
#   Optional: without it, merge-pr.sh after fast-forwards the main checkout to the PR's base itself (never resets or stashes);
#   define it only for more (e.g. a reinstall after the update), and then it does the update too.
# wf_deploy_check() { echo "deploy: <state>"; }

# release.sh (cwd: the checkout it releases from; $1 = the new version): print the reason and return 1 to refuse the release.
# wf_release_check() { [ -f docs/upgrade-notes.md ] || { echo "missing docs/upgrade-notes.md"; return 1; }; }

# WF_KEEP_CWD (exported by merge-pr.sh after): the coordinator's working directory. A cleanup in wf_after_merge must not remove it
# (a removed cwd refuses every later shell call of the session): [ "$PWD" = "$WF_KEEP_CWD" ] or skip that worktree.

# Hosted previews of design prototypes (proto-serve.sh hosted / unhost; cwd: the project root). $1 = the pushed proto branch.
# wf_proto_preview_url() { echo "https://${1//\//-}.preview.example"; }   # print the URL once built; return 1 = none (local link instead)
# wf_proto_preview_delete() { :; }      # remove it; sweep.sh runs it when it removes the proto branch of a closed issue

# $1 = the PR body file; print the reason and return 1 to block gh pr create and gh pr edit (guard.sh). Runs for PRs of
# this repo only: a PR opened for another repo (-R, --repo, GH_REPO=) skips it.
# wf_pr_body_check() { grep -q '^Test plan:' "$1" || { echo "missing 'Test plan:' line"; return 1; }; }
