# Shared helpers for the agent-workflow scripts in bin/ and the skills (sourced, bash 3.2 compatible).
# Settings: built-in defaults, then the global file (wf_global_settings; template reference/global-settings.sh), then
# <repo>/.claude/issue-workflow.sh (template: reference/project-config.sh). settings.sh shows the result.

wf_root() { ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || ROOT=$PWD; }

# Every setting settings.sh reports, in its order. Any of them may go in the global file or the repo config.
WF_SETTINGS="WF_MODEL_DEFAULT WF_MODEL_STRONG WF_MODEL_FAST WF_MODEL_HEAVY WF_MAX_WORKERS WF_MACHINE_MAX_WORKERS WF_LOAD_MAX WF_DIGEST_CAP WF_COMMENT_CAP WF_ISSUE_LOG_DIR WF_NO_WAIT_CI WF_PREP_SKIP_DISJOINT WF_PORTS WF_PROTO_PORTS WF_PROTO_CMD WF_RISK_GLOBS WF_IGNORE_GLOBS WF_DIRTY_OK_GLOBS WF_REGEN_GLOBS WF_REVIEW_LINES WF_DEVICE_GLOBS WF_DEVICE_SKILL WF_DEVICE_LOCK_TTL WF_HOLD_LABELS WF_PHASE_LABELS WF_PR_ATTRIBUTION WF_SPRINT WF_REQUIRED_CHECKS WF_CHECKS_TSV WF_INSTALL_GLOBAL_RULES WF_INSTALL_DEV WF_INSTALLED_REV"
WF_ENV_SETTINGS="WF_COMMENT_CAP WF_ISSUE_LOG_DIR WF_PORTS WF_PROTO_PORTS WF_PROTO_CMD" # an exported value wins over both files (WF_REPO is read where used)

# The hold label that stops everything: no stage starts (decide.sh resume prints `held`) and no merge (merge-pr.sh prep).
# The other WF_HOLD_LABELS hold a merge only. A fixed name, not a setting: board clients write it (docs/contract.md).
WF_STOP_LABEL=on-hold

wf_global_settings() { # the global settings file (template: reference/global-settings.sh)
  echo "${WF_GLOBAL_SETTINGS:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/agent-workflow-settings.sh}"
}

wf_defaults() {
  WF_MODEL_DEFAULT=sonnet
  WF_MODEL_STRONG=opus
  WF_MODEL_FAST=haiku
  WF_MODEL_HEAVY=opus
  WF_MAX_WORKERS=3
  WF_MACHINE_MAX_WORKERS=6 # dispatched top-level workers of every Run on this machine; next.sh holds starts at the cap (0 = off)
  WF_LOAD_MAX=auto # 5-minute load average above which next.sh holds starts; auto = 1.5 x CPUs, 0 = off
  WF_DIGEST_CAP=2h
  WF_COMMENT_CAP=1500
  WF_ISSUE_LOG_DIR="$HOME/.claude/issue-logs"
  WF_NO_WAIT_CI=0
  WF_PREP_SKIP_DISJOINT=1
  WF_PORTS=3101-3105
  WF_PROTO_PORTS=3111-3119
  WF_PROTO_CMD="npm run dev" # how a prototype preview starts (proto-serve.sh); {port} is replaced by the preview port
  WF_RISK_GLOBS=()
  WF_IGNORE_GLOBS=(package-lock.json)
  WF_DIRTY_OK_GLOBS=(package-lock.json)
  WF_REGEN_GLOBS=()
  WF_REVIEW_LINES=400
  WF_DEVICE_GLOBS=() # changed files that call for the device-check helper (bin/device-check.sh due); empty = no device check
  WF_DEVICE_SKILL="" # the project skill the device-check helper runs
  WF_DEVICE_LOCK_TTL=2h # a device lock older than this is stale and taken over
  WF_HOLD_LABELS="on-hold on-hold-after-spec do-not-merge"
  WF_PHASE_LABELS=on
  WF_PR_ATTRIBUTION=on
  WF_SPRINT=off # on = /aw-coordinate sprints by default (reference/sprint.md); a run's "als Sprint" / "ohne Sprint" overrides it
  WF_REQUIRED_CHECKS=""
  WF_CHECKS_TSV=""
  WF_INSTALL_GLOBAL_RULES=off
  WF_INSTALL_DEV=0
  WF_INSTALLED_REV=""
}

wf_source() { # wf_source <file>: source a settings file with globbing off; a missing file is fine, a broken one warns once
  [ -f "$1" ] || return 0
  # bash 3.2's -n reports some parse errors (an unclosed `(`) and still exits 0: any output counts as a syntax error.
  if ! bash -n "$1" >/dev/null 2>&1 || [ -n "$(bash -n "$1" 2>&1)" ]; then
    echo "agent-workflow: $1: syntax error, not loaded (using the other settings)" >&2
    return 0
  fi
  # Globbing off while sourcing: an unquoted `store/**` must stay a pattern, not expand to files.
  # `|| :` also keeps a failing command in the file (a false last line, a parse error bash -n missed) from ending a
  # caller that runs with set -e (decide.sh, guard.sh through it).
  set -f
  # shellcheck disable=SC1090
  . "$1" || :
  set +f
  return 0
}

wf_load() { # defaults, then the global settings file, then the project's config; exported caps win
  local v saved=""
  wf_root
  for v in $WF_ENV_SETTINGS; do
    [ -n "${!v+x}" ] && saved="$saved $v=$(printf %q "${!v}")"
  done
  wf_defaults
  wf_source "$(wf_global_settings)"
  wf_source "$ROOT/.claude/issue-workflow.sh"
  [ -z "$saved" ] || eval "$saved"
  # on-hold is a contract label (docs/contract.md): a board client sets it, so a config with its own list cannot drop it
  case " $WF_HOLD_LABELS " in *" $WF_STOP_LABEL "*) ;; *) WF_HOLD_LABELS="$WF_STOP_LABEL${WF_HOLD_LABELS:+ $WF_HOLD_LABELS}" ;; esac
  return 0
}

wf_seconds() { # wf_seconds <2h | 90m | 300s | 300>: seconds; fails (quietly) on anything else, 1h30m included
  local n=${1%[hms]}
  case "$n" in "" | *[!0-9]*) return 1 ;; esac
  case "$1" in
    *h) echo $((10#$n * 3600)) ;;
    *m) echo $((10#$n * 60)) ;;
    *) echo $((10#$n)) ;;
  esac
}

# Supported tool versions, the one place they are written down (docs/releasing.md says when they change).
# ORCA_MIN: below it install.sh --check and the /aw-coordinate preflight warn (they never block).
# ORCA_TESTED: the Orca version the workflow was last reviewed against, read from the snapshot /aw-orca-review
# commits (empty when the file cannot be reached).
# GH_MIN: below it install.sh --check, the /aw-coordinate preflight and `settings.sh profile` (UI profiles) warn (wf_gh_note); the gh release that added `--attach` to `gh issue comment` (screenshots in Design rounds and Look comments).
ORCA_MIN=1.4.309
GH_MIN=2.99.0
ORCA_TESTED=""
case "${BASH_SOURCE[0]}" in */*) _wf_dir=${BASH_SOURCE[0]%/*} ;; *) _wf_dir=. ;; esac
{ read -r ORCA_TESTED <"$_wf_dir/../skills/aw-orca-review/snapshot/version"; } 2>/dev/null || :
unset _wf_dir

wf_version_lt() { # wf_version_lt <a> <b>: 0 when the dotted numeric version a is lower than b (a missing part counts as 0)
  local IFS=. i x y
  local -a a b
  # shellcheck disable=SC2206
  a=($1) b=($2)
  for i in 0 1 2 3; do
    x=${a[$i]:-0} y=${b[$i]:-0}
    if [ "$((10#$x))" -lt "$((10#$y))" ]; then return 0; fi
    if [ "$((10#$x))" -gt "$((10#$y))" ]; then return 1; fi
  done
  return 1
}

wf_tool_version() { # wf_tool_version <tool>: the first x.y[.z] of `<tool> --version`; nothing when the tool is missing or prints none
  local out re='[0-9]+(\.[0-9]+)+'
  command -v "$1" >/dev/null 2>&1 || return 0
  out=$("$1" --version 2>/dev/null) || :
  if [[ $out =~ $re ]]; then echo "${BASH_REMATCH[0]}"; fi
  return 0
}

wf_orca_note() { # one line when the installed Orca is older than ORCA_MIN; nothing otherwise (no orca, no readable version)
  local v
  v=$(wf_tool_version orca)
  [ -n "$v" ] || return 0
  wf_version_lt "$v" "$ORCA_MIN" || return 0
  echo "Orca $v is older than the supported minimum $ORCA_MIN (tested with ${ORCA_TESTED:-a newer version}): update Orca, /aw-coordinate relies on commands and messages of $ORCA_MIN."
}

wf_gh_note() { # one line when the installed gh is older than GH_MIN; nothing otherwise (no gh, no readable version)
  local v
  v=$(wf_tool_version gh)
  [ -n "$v" ] || return 0
  wf_version_lt "$v" "$GH_MIN" || return 0
  echo "gh $v is older than $GH_MIN: \`gh issue comment --attach\` (screenshots in design rounds and Look comments) needs $GH_MIN; update gh. Until then post without --attach: a design round commits and pushes its PNGs to the proto branch (never merged) and embeds them as ![alt](https://github.com/<owner>/<repo>/blob/<proto branch>/<path>?raw=true) (unverified in a private repo: say so in the comment when they do not render); a Look comment lets its Preview and Path lines carry the view."
}

wf_main_root() { # the main checkout (first worktree), wherever the script runs from
  git worktree list --porcelain 2>/dev/null | awk '/^worktree /{print substr($0, 10); exit}'
}

wf_url_slug() { # wf_url_slug <url>: owner/repo of a GitHub remote URL, as it spells it: https, ssh:// or scp-style
  # (`git@host:owner/repo`), where an SSH host alias counts when `ssh -G <alias>` (no connection) resolves it to github.com
  # or ssh.github.com (an ssh:// port is dropped); fails for any other URL
  local u=${1%/} rest host path
  u=${u%.git}
  case "$u" in ssh://*) ;; *github.com[:/]*/*) printf '%s\n' "${u#*github.com[:/]}"; return 0 ;; esac
  case "$u" in
    ssh://*) rest=${u#ssh://}; rest=${rest#*@}; host=${rest%%/*}; host=${host%%:*}; path=${rest#*/} ;;
    *://* | /* | ./* | ../*) return 1 ;;
    *:*) rest=${u#*@}; host=${rest%%:*}; path=${rest#*:} ;;
    *) return 1 ;;
  esac
  case "$path" in */*/* | /* | */ | *[!A-Za-z0-9_./-]*) return 1 ;; ?*/?*) ;; *) return 1 ;; esac
  [ -n "$host" ] || return 1
  case "$(ssh -G "$host" 2>/dev/null | awk '$1 == "hostname" { print tolower($2); exit }')" in github.com | ssh.github.com) ;; *) return 1 ;; esac
  printf '%s\n' "$path"
}

wf_gh_base_remotes() { # the remotes `gh repo set-default` marked in checkout <dir> (remote.<r>.gh-resolved=base)
  git -C "$1" config --get-regexp '^remote\..*\.gh-resolved$' 2>/dev/null |
    awk '$2 == "base" { sub(/^remote\./, "", $1); sub(/\.gh-resolved$/, "", $1); print $1 }'
}

wf_pr_remotes() { # wf_pr_remotes <dir>: a checkout's remote names in the order gh picks its base repo (#100, #113): the
  # remote `gh repo set-default` marked (remote.<r>.gh-resolved=base), then `upstream` (a fork's origin is the fork),
  # then origin, then the rest; each once, only existing ones
  local all r seen=" "
  all=$(git -C "$1" remote 2>/dev/null) || return 0
  for r in $(wf_gh_base_remotes "$1") upstream origin $all; do
    case "$seen" in *" $r "*) continue ;; esac
    grep -qxF -- "$r" <<<"$all" || continue
    seen="$seen$r "; printf '%s\n' "$r"
  done
}

wf_checkout_slug() { # wf_checkout_slug <dir>: owner/repo a checkout's PRs live on, read from its remotes the way gh
  # picks its base repo (gh-resolved=base, upstream, origin; wf_url_slug), not the rest; fails when none is on GitHub
  local r u
  for r in $(wf_gh_base_remotes "$1") upstream origin; do
    u=$(git -C "$1" remote get-url "$r" 2>/dev/null) || continue
    wf_url_slug "$u" && return 0
  done
  return 1
}

wf_remote_for_slug() { # wf_remote_for_slug <dir> <owner/repo>: the first remote (wf_pr_remotes order) whose URL names
  # that repo, compared case-insensitively; fails when none does
  local r u s want
  want=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')
  for r in $(wf_pr_remotes "$1"); do
    u=$(git -C "$1" remote get-url "$r" 2>/dev/null) || continue
    s=$(wf_url_slug "$u") || continue
    [ "$(printf '%s' "$s" | tr '[:upper:]' '[:lower:]')" = "$want" ] && { printf '%s\n' "$r"; return 0; }
  done
  return 1
}

wf_repo_slug() { # owner/repo: $WF_REPO, else the checkout's remotes as gh reads them (wf_checkout_slug: a fork checkout
  # names the upstream repo, #113), else gh; prints nothing and fails when none
  if [ -n "${WF_REPO:-}" ]; then echo "$WF_REPO"; return 0; fi
  wf_checkout_slug . 2>/dev/null && return 0
  gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null
}

wf_session_in_repo() { # wf_session_in_repo <owner/repo>: 0 when a `gh pr merge` of that repo from this session gets the
  # repo's own project hooks (#233, #236): no session (CLAUDE_PROJECT_DIR unset: nothing to compare with), or the session's
  # checkout names that repo (case-insensitive). guard.sh's merge gate and prep's ready line ask this one question
  local s
  [ -n "${CLAUDE_PROJECT_DIR:-}" ] || return 0
  s=$(wf_checkout_slug "$CLAUDE_PROJECT_DIR" 2>/dev/null) || return 1
  [ "$(printf '%s' "$s" | tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" ]
}

wf_gate_record() { # wf_gate_record <owner/repo> <pr>: the merge-gate record of a PR (#233): `merge-pr.sh gate` writes the
  # head SHA it gated there, guard.sh reads it for a `gh pr merge` from a session outside that repo, `after` removes it.
  # Keyed by the lower-case slug (guard.sh knows only the slug, not a checkout); $WF_GATE_DIR, default ~/.claude/merge-gate
  printf '%s/%s/%s\n' "${WF_GATE_DIR:-$HOME/.claude/merge-gate}" "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" "$2"
}

wf_has() { declare -F "$1" >/dev/null; }

# The PR-body link to an issue: one rule for guard.sh (gh pr create / edit), merge-pr.sh prep and plan.sh, so the checks
# cannot drift apart. Every form is line-leading (a bullet marker and indent allowed for Closes), `[owner/repo]` optional.
wf_pr_close_refs() { # wf_pr_close_refs <body file>: every line-leading Closes/Fixes/Resolves reference, as written
  # (`#<n>` or `owner/repo#<n>`), of any repo
  grep -Eio '^[[:space:]-]*(closes|fixes|resolves) +([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)?#[0-9]+' "$1" | grep -Eo '[^[:space:]]+$'
}
wf_pr_closes() { # wf_pr_closes <body file> [owner/repo]: the number of every issue of the PR's own repo a reference closes:
  # `#<n>`, or `owner/repo#<n>` when owner/repo is that repo (case-insensitive; #145: `Fixes other/lib#12` is not local
  # #12). The repo: the argument, else wf_repo_slug; none: qualified references count for no repo, `#<n>` still does
  # (fails when it closes none, as before)
  local repo ref out=""
  repo=${2-$(wf_repo_slug 2>/dev/null)}
  repo=$(printf '%s' "$repo" | tr '[:upper:]' '[:lower:]')
  for ref in $(wf_pr_close_refs "$1" | tr '[:upper:]' '[:lower:]'); do
    case "$ref" in
      \#*) out="$out${ref#\#}
" ;;
      *) [ -n "$repo" ] && [ "${ref%#*}" = "$repo" ] && out="$out${ref##*#}
" ;;
    esac
  done
  [ -n "$out" ] && printf '%s' "$out"
}
wf_pr_links_issue() { # wf_pr_links_issue <body file>: 0 when the body ties the PR to an issue: Closes #<n> (of any repo:
  # a PR closing another repo's issue is linked too, #145 D2), `No-issue: <reason>` (an ad-hoc PR) or `Part of #<n>` (a
  # partial PR: it closes nothing)
  [ -n "$(wf_pr_close_refs "$1")" ] || grep -Eq '^(No-issue: [^[:space:]]|Part of +([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)?#[0-9]+)' "$1"
}

wf_run() { # wf_run <fn> [args]: run a project step, or say it does not apply
  local fn=$1; shift
  if wf_has "$fn"; then "$fn" "$@"; else echo "skip: $fn not defined"; fi
}

wf_setup_hook() { # the project's one-time worktree setup: wf_setup, else wf_install; nothing when it defines neither
  if wf_has wf_setup; then echo wf_setup; elif wf_has wf_install; then echo wf_install; fi
}

wf_setup_worktree() { # wf_setup_worktree <dir>: run the setup hook once per worktree, cwd <dir> (#132: a fresh worktree has
  # no dependencies, interpreter or links, and its first verify fails as if the code were wrong). Marker: `wf-setup` in
  # <dir>'s own git dir, "<hook> <hash of its definition>": a changed hook runs again, a missing or other marker too;
  # written only after a pass. 0 = it ran and passed, 1 = it failed (no marker), 2 = nothing to do (no hook, or done).
  local hook gd want
  hook=$(wf_setup_hook); [ -n "$hook" ] || return 2
  gd=$(cd "$1" 2>/dev/null && git rev-parse --absolute-git-dir 2>/dev/null) && [ -n "$gd" ] || return 1
  want="$hook $(declare -f "$hook" | git hash-object --stdin)"
  [ "$(cat "$gd/wf-setup" 2>/dev/null)" != "$want" ] || return 2
  (cd "$1" && "$hook") || return 1
  printf '%s\n' "$want" >"$gd/wf-setup"
}

wf_match() { # wf_match <path> <glob>...: 0 if any glob matches (** = *, so a/** matches a/b/c)
  local path=$1 g; shift
  for g in "$@"; do
    g=${g//\*\*/*}
    # shellcheck disable=SC2053
    [[ $path == $g ]] && return 0
  done
  return 1
}

wf_sprint_rows() { # wf_sprint_rows < tracker body: one `<n><TAB><state>` line per member row `| #<n> <title> | <state> | <PRs> |`
  # (reference/sprint.md); the state is the cell before the last, trimmed, backticks stripped, "" when the row has fewer than
  # three cells; the state may hold spaces, so split on the tab. Used by sprint-close.sh and merge-pr.sh prep.
  tr -d '\r' | awk '
    /^[[:space:]]*\|[[:space:]]*#[0-9]+([^0-9]|$)/ {
      line = $0; sub(/[[:space:]]+$/, "", line); if (substr(line, length(line)) != "|") line = line "|"
      k = split(line, c, "|")          # c[1] empty, c[2] the issue cell, c[k] empty after the last |
      cell = c[2]; sub(/^[[:space:]]*#/, "", cell); sub(/[^0-9].*$/, "", cell)
      st = (k >= 5) ? c[k - 2] : ""; gsub(/`/, "", st); gsub(/^[[:space:]]+|[[:space:]]+$/, "", st)
      print cell "\t" st
    }'
}

# A jq definition `runnerless` for one job of GitHub's Actions jobs API (#207): GitHub dropped it from the queue without
# ever giving it a runner. Positive proof only: conclusion cancelled, the runner_name field present and empty (or null),
# steps an empty array, and completed 10+ min after it was created (GitHub's drop took 900 s; a job cancelled while
# queued by a concurrency group or by hand has no runner and no steps either). A missing field or a date jq cannot read
# is no proof. The callers also require the job's run to conclude `failure` (GitHub's drop does; a run cancelled by a
# newer push's concurrency group or by hand concludes `cancelled`, and its jobs can pass this proof: run 48356432952).
# Used by merge-pr.sh prep and release.sh: a runner-less cancel is rerun once in their CI waits, never passed.
WF_RUNNERLESS_JQ='def runnerless: type == "object" and .conclusion == "cancelled" and has("runner_name")
  and ((.runner_name // "") == "") and (.steps | type == "array" and length == 0)
  and ((try ((.completed_at | fromdateiso8601) - (.created_at | fromdateiso8601)) catch -1) >= 600);'
