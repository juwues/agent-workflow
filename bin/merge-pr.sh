#!/usr/bin/env bash
# Merge-queue steps for the aw-coordinate coordinator (and the lead's review routing).
# `gh pr merge` is NOT in here: it stays the coordinator's own call between prep and after, so the project's
# pre-merge gate hook (PreToolUse on that command) still fires: in a session started inside the PR's repo only, since
# Claude Code loads project hooks from the session's project dir. A session outside it runs `gate` first (#233).
#
#   merge-pr.sh route <pr> | --files <file> [--lines <n>]
#        "lead: <reason>" or "reviewer: <reason>". reviewer when a changed file matches WF_RISK_GLOBS or the
#        changed lines (WF_IGNORE_GLOBS not counted; they never mask a risk file) exceed WF_REVIEW_LINES.
#   merge-pr.sh review-check <body file> [--route lead|reviewer]
#        exit 0 when the PR body's `## Review` is complete: reviewed (`by:`), no finding `-> open`, and not
#        `route: lead` where the route says reviewer. Else exit 1 with the reasons. A finding line `-> deferred` passes
#        only as `merge-pr.sh defer` writes it (`-> deferred #<n> (user, #<m> D<k>)`); any other spelling fails.
#   merge-pr.sh defer <pr> <n> <m> D<k> [<text>]
#        after the user's answer to decision D<k> on issue #<m> (merge with the finding deferred to the filed issue #<n>):
#        rewrite the one `- [medium|high|critical] … -> open` line of the PR body's `## Review` (the one containing
#        <text>, a fixed string, when several are open) to `-> deferred #<n> (user, #<m> D<k>)`; nothing else in the body
#        changes. Refuses (exit 1, nothing written) when the PR is not open or has no `## Review`, #<n> is not open or is
#        an issue the PR closes, #<m> has no `decision-resolved D<k>` marker, no or several lines match, or the body
#        changed since it was read; reads the body back after the write. A rerun on a line already deferred so: exit 0 (refused while another matching line is still open).
#   merge-pr.sh section <pr> <heading> <file>
#        write one `## <heading>` section of the PR body (<file>: the whole section, its first line `## <heading>`) without
#        touching the rest: replaces the block from that line-leading heading (outside code fences) to the next `## ` heading or the
#        trailing `🤖 Generated with` line; none yet: inserted before `## Review` (for any other heading), else before the
#        attribution line, else appended. Reads the body fresh, refuses (nothing written, exit 1) when it changed before the
#        write, and reads it back; a section helper never rewrites a body from an earlier read (two helpers once raced).
#        Two line-leading `## <heading>` lines: refused, nothing written (review-check fails on two `## Review` too).
#   merge-pr.sh prep <pr>
#        refuse on a hold label, an open needs-decision, a sprint member (label `sprint`, a row of an open tracker's table that is not `dropped`) whose tracker the PR does not close (`PR closes sprint member #n but not its tracker #t`; a failed lookup refuses),
#        no `Closes #<n>` (opt-out: `No-issue: <reason>` or `Part of #<n>`; the rule is lib.sh wf_pr_links_issue, guard.sh uses it too), a
#        failing review-check or a fix round without its delta-review (rounds.sh; subagent mode only: no round markers,
#        no refusal; an unreadable round state refuses), or a PR worktree with uncommitted changes or untracked, not-ignored
#        files (WF_DIRTY_OK_GLOBS and unchanged output of an earlier prep verify allowed; not checked on a rerun for the head it
#        verified) or a wf_install (or setup) that changed a tracked file, or (after the base merge) a CHANGELOG.md line the PR adds
#        under a released `## ` heading (only an addition alone: a replaced line or the preamble passes; a deliberate one
#        passes with the line-leading PR-body line `Changelog: released-edit`); then, in the PR's worktree (the one-time setup
#        first: wf_setup, else wf_install, once per worktree (lib.sh wf_setup_worktree, #132; failed = exit 64, nothing merged);
#        a WF_DIRTY_OK_GLOBS local change the base also changes is restored before the merge, which git would refuse;
#        wf_install again after the merge when the base brought a package.json change),
#        fast-forward to a remote head that moved ahead (gh pr update-branch; diverged = exit 64, nothing pushed),
#        merge the base branch in when behind (fetched from the remote that names the PR's repo, on a fork checkout upstream, not the fork's origin, #109; no rebase, no force-push; a conflict only in WF_REGEN_GLOBS: regen_conflict), wf_verify (+ wf_build when
#        wf_build_needed) on every head prep has not verified itself (also an up-to-date pushed one; a rerun on the same
#        SHA and the same tracked changes skips it; a verify that changed a tracked file = NOT READY, naming wf_regen when only
#        WF_REGEN_GLOBS files changed; a verify that only touched a file, same bytes, is recorded unless the file lies outside
#        WF_REGEN_GLOBS, #133), push when it merged or the head was unpushed,
#        except for the CI skip (#94, WF_PREP_SKIP_DISJOINT=1 by default): behind, nothing unpushed, a clean merge, the base
#        change (merge base..base, --no-renames, a `merge=union` path too: GitHub merges without the driver, #157) disjoint from the PR's files and none under
#        .github/, verify (+ build, wf_prep_check) passed on the merged tree: reset to the pushed head, push nothing
#        ("skip CI round: ..."; else "no CI skip: <reason>"), and that head's CI decides below; wait until GitHub reports the commit as the PR head
#        and, for 10 min after prep first saw that head, every check of other apps than Actions the old head had (by name),
#        a run of every workflow file that ran on the old head and still exists (GitHub's workflow runs, no YAML read) and
#        at least one check when a workflow runs on pull_request (HEAD's) or pull_request_target (the base's) (else exit 2
#        WAIT); then reads the checks of the head it leaves (WF_REQUIRED_CHECKS): failed or cancelled = NOT READY (exit 1; a
#        failed check of a head prep replaced is not read; a runner-less cancel, all failing checks Actions jobs GitHub
#        dropped from the queue without a runner (lib.sh WF_RUNNERLESS_JQ, their run concluded failure, #207), is rerun once while its run is on
#        attempt 1 (`gh run rerun <run> --failed`) and waited for; on attempt 2+, a refused rerun or WF_NO_WAIT_CI=1 it is
#        NOT READY naming that command), pending or a required check not reported yet, or (without
#        WF_REQUIRED_CHECKS) a workflow run of the head not completed = "WAIT #<pr>: CI pending: <names>" (exit 2, rerun
#        prep later); a required name no check reports whose space-separated parts are all reported checks (a space-separated list:
#        the names are comma-separated) = NOT READY (exit 1), naming the comma form. Prints "ready: gh pr merge <pr> --merge";
#        from a session outside the PR's repo (CLAUDE_PROJECT_DIR names another checkout or none; lib.sh
#        wf_session_in_repo, the test guard.sh applies) "ready: merge-pr.sh gate <pr> -R <owner/repo> -C <checkout> (…),
#        then merge with the exact line it prints" instead (#236).
#        These CI checks are one gate that prep polls (#199): every MERGE_PR_CI_POLL_SECS (30) for up to MERGE_PR_CI_WAIT
#        seconds (1200; 0 = the first WAIT exits at once; WF_NO_WAIT_CI=1: no wait) it runs whole again on the same head,
#        until it passes (ready), a check fails (NOT READY) or the budget ends (the last WAIT, plus the time waited); a line
#        when the wait starts and when its reason changes. A PR head other than the one prep saw as the head is a WAIT at
#        once ("moved"), and the head is read again after its checks: ready only when it is still the same. Prep can thus
#        outlive a 10 min foreground call: run it as an awaited background command.
#        Warns when the cwd is inside the PR's worktree (cleanup after the merge removes it).
#   merge-pr.sh gate <pr>
#        the merge gate of a session outside the PR's repo (#233; guard.sh refuses its `gh pr merge` without it): runs the
#        PreToolUse hooks for Bash of the repo's main checkout (.claude/settings.json, then settings.local.json; matcher
#        absent, empty, `*` or an anchored regex matching Bash; `type: command` only; never a PR worktree's copy) one by one,
#        as Claude Code would in a session there: `bash -c <command>` in the main checkout, CLAUDE_PROJECT_DIR set to it,
#        stdin a PreToolUse input for `gh pr merge <pr> --merge`. The first hook that exits non-zero (2 or any other), runs
#        past its `timeout` (600 s when absent; killed with its process group), or prints JSON with decision block,
#        continue false or permissionDecision deny/ask = "gate BLOCKED #<pr>: <hook>: <reason>" (exit 1, nothing recorded);
#        an unreadable settings file blocks too. All pass (or none matches): the head is read again (moved = exit 1, run gate
#        again), its SHA written to the record (lib.sh wf_gate_record: $WF_GATE_DIR, default ~/.claude/merge-gate,
#        /<owner>/<repo>/<pr>), and it prints "merge: gh pr merge <pr> --merge --match-head-commit <sha> -R <owner/repo>",
#        the merge call to make. Not open = exit 64. Run it as an awaited background command (a gate hook may run an E2E tier).
#        The gate stopped by TERM, INT or HUP ends its running hook's process group first ("gate CANCELLED #<pr>", exit
#        128 + signal, nothing recorded); a gate killed outright (SIGKILL) leaves no hook either: a supervisor around each
#        hook ends its group once the gate is gone (#236).
#   merge-pr.sh after <pr> "<summary>"
#        PR must be merged: print its gate row (WF_CHECKS_TSV), wf_after_merge (none defined: fast-forward the main
#        checkout to the PR's base itself, "main checkout: updated to <sha> | up to date | not updated: <reason>" (exit 1),
#        #134), wf_deploy_check, and post the
#        summary on the closed issue via decide.sh note, then delete its coordination log and its gate record, then sweep.sh --pr <pr>:
#        remove the PR's worktree and branches (and every other finished one). A failing sweep never fails `after`.
#        The hooks run with WF_KEEP_CWD = the caller's directory; WARN when it is gone afterwards.
#   merge-pr.sh sweep [--dry-run]
#        remove the worktrees and branches of finished work (sweep.sh has the rules): a <type>/<n>-* (or Orca's
#        <gitUsername>/<type>-<n>-*) branch whose PR is merged or closed, or that never was a PR head while its issue
#        is closed and it has no commit off the default branch, a
#        proto/<n>-* branch whose issue is closed (after: also the merged PR's own branch, whatever its name); it also
#        runs `proto-serve.sh prune` (prototype servers of issues that are closed or have left Design). Keeps, with
#        the reason printed, the main checkout, the current directory, uncommitted (other than WF_DIRTY_OK_GLOBS,
#        discarded on removal) or unpushed work and worktrees an Orca worker still uses.
#   -R <owner/repo> | --repo <owner/repo>, -C <dir> (anywhere on the line, as with gh)
#        run as if started in a checkout of another repo (a cross-repo PR): its config, worktrees, main
#        checkout, coordination logs and GitHub repo. -C names any checkout or worktree of it; -R alone finds one
#        itself (the current checkout when it is one of that repo, else the checkout merge-pr.sh lives in). Every gh
#        call is pinned to that checkout's repo (GH_REPO, WF_REPO; one the caller exported is replaced): the remote
#        `gh repo set-default` chose, else `upstream` (a fork checkout reads the PR's repo, not the fork), else origin;
#        https, ssh:// or scp URLs, an SSH host alias counts when `ssh -G` resolves it to github.com; no GitHub remote:
#        `gh repo view` there. -R and -C together must name the same repo. File arguments stay relative to the caller's directory.
# Project facts: <repo>/.claude/issue-workflow.sh (template: agent-workflow reference/project-config.sh).
set -uo pipefail
DIR=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib.sh
. "$DIR/lib.sh"
die() { echo "merge-pr.sh: $*" >&2; exit 64; }

route_files() { # route_files <file list> <changed lines or empty>
  local list=$1 lines=${2:-0} f risk=""
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if [ ${#WF_RISK_GLOBS[@]} -gt 0 ] && wf_match "$f" "${WF_RISK_GLOBS[@]}"; then risk="$risk $f"; fi
  done <"$list"
  if [ -n "$risk" ]; then echo "reviewer: risk area:$(echo "$risk" | tr ' ' '\n' | head -3 | tr '\n' ' ')"
  elif [ "$lines" -gt "$WF_REVIEW_LINES" ]; then echo "reviewer: $lines changed lines > $WF_REVIEW_LINES"
  else echo "lead: no risk area, $lines changed lines"; fi
}

route_pr() { # route_pr <pr>: file list and line count (without ignored files) from GitHub
  local pr=$1 tmp lines=0 path add del
  tmp=$(mktemp)
  gh pr view "$pr" --json files -q '.files[] | "\(.path)\t\(.additions)\t\(.deletions)"' >"$tmp.tsv" || die "gh pr view $pr failed"
  cut -f1 "$tmp.tsv" >"$tmp"
  while IFS=$'\t' read -r path add del; do
    wf_match "$path" "${WF_IGNORE_GLOBS[@]+"${WF_IGNORE_GLOBS[@]}"}" || lines=$((lines + add + del))
  done <"$tmp.tsv"
  route_files "$tmp" "$lines"; rm -f "$tmp" "$tmp.tsv"
}

DEFER_RE='-> deferred #[0-9]+ \(user, #[0-9]+ D[0-9]+\)[[:space:]]*$'

defer_line() { # defer_line <pr> <n> <m> D<k> [<text>]: the user deferred a review finding (#103)
  local pr=${1:-} n=${2:-} m=${3:-} d=${4:-} text=${5:-} info st b1 b2 want got mark out status
  refuse() { echo "merge-pr.sh defer: $*" >&2; exit 1; }
  case "$pr$n$m" in '' | *[!0-9]*) die "defer <pr> <filed issue> <decision issue> D<k> [<text>]: numbers without '#'" ;; esac
  [ -n "$pr" ] && [ -n "$n" ] && [ -n "$m" ] || die "defer <pr> <filed issue> <decision issue> D<k> [<text>]"
  case "$d" in D[0-9]*) case "${d#D}" in *[!0-9]*) die "defer: decision id '$d' is not D<k>" ;; esac ;;
    *) die "defer: decision id '$d' is not D<k>" ;; esac
  mark="-> deferred #$n (user, #$m $d)"
  b1=$(mktemp); out=$(mktemp); status=$(mktemp)
  # shellcheck disable=SC2064
  trap "rm -f '$b1' '$b1.2' '$b1.3' '$out' '$status'" EXIT
  info=$(gh pr view "$pr" --json state,body) || refuse "cannot read PR #$pr (nothing written)"
  st=$(jq -r .state <<<"$info") || refuse "PR #$pr: unreadable answer from gh"
  [ "$st" = OPEN ] || refuse "PR #$pr is not open ($st)"
  jq -j .body <<<"$info" >"$b1" # raw, as GitHub stores it: no newline added
  grep -q '^## Review[[:space:]]*$' "$b1" || refuse "PR #$pr has no '## Review' section"
  for c in $(issues_of "$b1" || true); do
    [ "$c" = "$n" ] && refuse "PR #$pr closes #$n: defer to the issue filed for the finding, not one the merge closes"
  done
  st=$(gh issue view "$n" --json state | jq -r .state) || refuse "cannot read issue #$n (nothing written)"
  [ "$st" = OPEN ] || refuse "#$n is not an open issue ($st): file the finding's issue first"
  got=$(gh issue view "$m" --json comments | jq --arg k "<!-- decision-resolved $d -->" '[.comments[].body | select(contains($k))] | length') ||
    refuse "cannot read the comments of #$m (nothing written)"
  [ "$got" -gt 0 ] 2>/dev/null || refuse "$d on #$m is not answered (no resolved marker): ask the user (decide.sh request), resolve, then defer"
  # one pass over the body: only `- [medium|high|critical]` lines inside ## Review whose text contains <text> (a fixed
  # string) are candidates; a CR (web-UI edit) stays at the line end; the body's last line keeps its missing newline
  DEFER_TEXT=$text awk -v mark="$mark" -v status="$status" '
    BEGIN { text = ENVIRON["DEFER_TEXT"] } # not -v: awk would read backslash escapes in it
    function emit(s) { if (have) printf "%s\n", prev; prev = s; have = 1 }
    {
      line = $0; cr = ""; if (sub(/\r$/, "", line)) cr = "\r"
      if (line ~ /^## Review[[:space:]]*$/) on = 1; else if (on && line ~ /^## /) on = 0
      if (on && line ~ /^- \[(medium|high|critical)\]/ && (text == "" || index(line, text))) {
        tail = mark; sub(/[[:space:]]+$/, "", line)
        if (substr(line, length(line) - length(tail) + 1) == tail) { done++; dl = line }
        else if (line ~ /-> *open$/) { open++; ol[open] = NR; lines[open] = line }
        else if (line ~ /-> *deferred/) { other++; xl = line }
      }
      raw[NR] = $0; crs[NR] = cr
    }
    END {
      # already deferred so: a no-op only when no other matching line is still open (a rerun must not hide one)
      if (done && !open) { print "already " dl > status; exit }
      if (open != 1 || done) {
        s = (done ? "mixed " dl : (open ? "many" : (other ? "other " xl : "none")))
        print s > status; for (i = 1; i <= open; i++) print "  " lines[i] > status; exit
      }
      for (i = 1; i <= NR; i++) {
        s = raw[i]
        if (i == ol[1]) { s = lines[1]; sub(/-> *open$/, mark, s); s = s crs[i]; picked = lines[1] }
        emit(s)
      }
      if (have) printf "%s%s", prev, (endnl ? "\n" : "")
      print "ok " picked > status
    }' endnl="$([ -n "$(tail -c 1 "$b1")" ] && echo 0 || echo 1)" "$b1" >"$out"
  case "$(head -1 "$status")" in
    already*) echo "already deferred: $(sed '1s/^already //;q' "$status")"; exit 0 ;;
    ok*) ;;
    other*) refuse "the matching line is deferred to another issue or decision, not '$mark': $(sed '1s/^other //;q' "$status")" ;;
    mixed*) refuse "$(sed '1s/^mixed //;q' "$status") is already deferred so, and a matching line is still -> open: pass a <text> that only the open one contains:
$(tail -n +2 "$status")" ;;
    many) refuse "$(($(wc -l <"$status") - 1)) -> open lines in ## Review match: pass a <text> that only one contains:
$(tail -n +2 "$status")" ;;
    *) refuse "no -> open finding line in ## Review${text:+ contains '$text'}$(awk '/^## Review[[:space:]]*$/{on=1;next} on&&/^## /{exit} on&&/-> *open[[:space:]]*$/{printf "\n  %s", $0}' "$b1")" ;;
  esac
  # a concurrent edit (a reviewer helper writing ## Review) since the first read is never overwritten
  gh pr view "$pr" --json state,body | jq -j .body >"$b1.2" || refuse "cannot re-read PR #$pr (nothing written)"
  cmp -s "$b1" "$b1.2" || refuse "the body of PR #$pr changed while defer ran: nothing written, run it again"
  gh pr edit "$pr" --body-file "$out" >/dev/null || refuse "gh pr edit $pr failed"
  gh pr view "$pr" --json state,body | jq -j .body >"$b1.3" || refuse "cannot read back PR #$pr after the edit: check its body"
  cmp -s "$out" "$b1.3" || refuse "the body read back from PR #$pr differs from the one written: check its ## Review (edit history on GitHub)"
  echo "deferred on PR #$pr: $(sed '1s/^ok //;q' "$status") -> $mark"
}

review_check() { # review_check <body file> [route]
  local body=$1 want=${2:-} sec problems=""
  sec=$(awk '/^## Review[[:space:]]*$/{on=1; next} on && /^## /{exit} on' "$body")
  if ! grep -q '^## Review[[:space:]]*$' "$body"; then
    echo "review: '## Review' section missing in the PR body"; return 1
  fi
  [ "$(awk '/^(```|~~~)/ { f = !f } !f && /^## Review[[:space:]]*$/ { n++ } END { print n + 0 }' "$body")" -le 1 ] || problems="$problems\nreview: more than one '## Review' heading: only the first is read; delete the stale one (gh pr edit), keep the reviewed one"
  grep -Eq '^route: .*by: ' <<<"$sec" || problems="$problems\nreview: not reviewed yet (no 'by:' on the route line)"
  local open; open=$(printf '%s\n' "$sec" | grep -E '^- \[(medium|high|critical)\].*-> *open[[:space:]]*$' || true)
  [ -z "$open" ] || problems="$problems\nreview: open finding(s):\n$open"
  # a deferral the user decided (merge-pr.sh defer, #103) passes in exactly its own spelling; any other is no answer
  local bad; bad=$(printf '%s\n' "$sec" | grep -E '^- \[(medium|high|critical)\].*-> *deferred' |
    grep -Ev -e "$DEFER_RE" || true)
  [ -z "$bad" ] || problems="$problems\nreview: malformed deferral (want '-> deferred #<n> (user, #<m> D<k>)', written by merge-pr.sh defer):\n$bad"
  # the last route line counts: a late reviewer's line wins over the lead's
  if [ "$want" = reviewer ] && [ "$(printf '%s\n' "$sec" | grep -E '^route:' | tail -1 | grep -Ec '^route: *lead')" = 1 ]; then
    problems="$problems\nreview: route says reviewer but the lead reviewed: start a reviewer worker (spec.sh review)"
  fi
  [ -z "$problems" ] && return 0
  printf '%b\n' "${problems#\\n}"; return 1
}

issues_of() { wf_pr_closes "$1"; } # every issue of the PR's repo (WF_REPO after -R/-C) a line-leading Closes/Fixes/Resolves closes (lib.sh)

space_list_of_reported() { # space_list_of_reported <name> <rows>: success when <name> splits on whitespace into 2 or more
  # parts that are all names of a reported check (rows: "<name>\t<bucket>")
  local part k=0 IFS=$' \t\n'
  set -f
  for part in $1; do # no globbing: the parts stay literal
    k=$((k + 1))
    printf '%s\n' "$2" | CK=$part awk -F'\t' '$1==ENVIRON["CK"]{f=1} END{exit !f}' || { set +f; return 1; }
  done
  set +f
  [ "$k" -ge 2 ]
}

ci_state() { # ci_state <pr>: "pass" | "fail: <names>" | "pending: <names>" | "invalid: <WF_REQUIRED_CHECKS name>" (a required
  # name no check reports whose space-separated parts all are reported names: the list is comma-separated); fails closed (returns 1) on unreadable output
  local pr=$1 out err rows failed pending invalid reported n name
  err=$(mktemp)
  out=$(gh pr checks "$pr" --json name,bucket 2>"$err")
  if ! printf '%s' "$out" | jq -e 'type == "array"' >/dev/null 2>&1; then
    if grep -qi 'no checks reported' "$err"; then out='[]'
    else echo "gh pr checks $pr unreadable: $(head -c 200 "$err")" >&2; rm -f "$err"; return 1; fi
  fi
  rm -f "$err"
  rows=$(jq -r '.[] | "\(.name)\t\(.bucket)"' <<<"$out")
  failed=""; pending=""; invalid=""
  if [ -n "${WF_REQUIRED_CHECKS:-}" ]; then
    local IFS=,
    set -f # comma-separated names; no globbing: "build [linux]" stays literal
    for n in $WF_REQUIRED_CHECKS; do
      n=$(printf '%s' "$n" | sed 's/^ *//; s/ *$//'); [ -n "$n" ] || continue
      name=$(printf '%s\n' "$rows" | CK=$n awk -F'\t' '$1==ENVIRON["CK"]{print $2}' | sort -u | tr '\n' ' ')
      case " $name" in
        *" fail "*|*" cancel "*) failed="$failed $n" ;;
        *" pending "*) pending="$pending $n" ;;
        " ") pending="$pending $n(not reported)"
             if [ -z "$invalid" ] && space_list_of_reported "$n" "$rows"; then invalid=$n; fi ;;
      esac
    done
    set +f
  else
    failed=$(printf '%s\n' "$rows" | awk -F'\t' '$2=="fail"||$2=="cancel"{printf " %s", $1}')
    pending=$(printf '%s\n' "$rows" | awk -F'\t' '$2=="pending"{printf " %s", $1}')
  fi
  if [ -n "$invalid" ]; then echo "invalid: $invalid"; elif [ -n "$failed" ]; then echo "fail:$failed"; elif [ -n "$pending" ]; then echo "pending:$pending"; else echo pass; fi
}

check_rows() { # check_rows <pr>: "<workflow>\t<name>" per check GitHub reports on the PR head (workflow empty for checks of
  # other apps than Actions; none: no line); exit 1 when the list cannot be read (gh may exit non-zero on pending/failed
  # checks with valid JSON)
  local out err
  err=$(mktemp)
  out=$(gh pr checks "$1" --json name,workflow 2>"$err")
  if printf '%s' "$out" | jq -e 'type == "array"' >/dev/null 2>&1; then rm -f "$err"; jq -r '.[] | "\(.workflow // "")\t\(.name)"' <<<"$out" | sort -u; return 0; fi
  if grep -qi 'no checks reported' "$err"; then rm -f "$err"; return 0; fi
  echo "note: gh pr checks $1 unreadable: $(head -c 200 "$err" | tr -d '\n')" >&2; rm -f "$err"; return 1
}
other_names() { awk -F'\t' '$1 == "" { print $2 }' | sort -u; } # the names of check_rows lines of other apps than Actions

RUNNERLESS_RERUN="" # runs prep reran in this process (#207): " <owner/repo>#<run>" each
runnerless_gate() { # runnerless_gate <pr> <failed names>: called for ci_state's "fail:"; reads the failing checks (the
  # WF_REQUIRED_CHECKS ones when set) again with their links (#207). Any check that is not a proven runner-less cancel
  # (lib.sh WF_RUNNERLESS_JQ: Actions job link, jobs API readable, the proof complete): NOT READY as before, nothing rerun.
  # All runner-less: a run whose newer attempt exists or is not completed (the check list lags a rerun) waits; WF_NO_WAIT_CI=1,
  # a run on attempt 2+ or a refused rerun: NOT READY naming the rerun command; else `gh run rerun <run> --failed` once
  # (attempt 1 only, so GitHub's run_attempt bounds it across calls) and WAIT for it. Exits 1 itself; returns 2 with gate_msg.
  local pr=$1 out rows name bucket link slug run job jj rj jatt att st concl n=0 ok=0 runs="" key
  local re='^https://github\.com/([^/]+/[^/]+)/actions/runs/([0-9]+)/job/([0-9]+)$' notready="" pending="" rerun="" err nl=$'\n' tab=$'\t'
  out=$(gh pr checks "$pr" --json name,bucket,link 2>/dev/null)
  rows=$(jq -r --arg req "${WF_REQUIRED_CHECKS:-}" '
      ($req | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != ""))) as $r
      | .[] | select(.bucket == "fail" or .bucket == "cancel") | .name as $n
      | select(($r | length) == 0 or any($r[]; . == $n)) | [.name, .bucket, (.link // "")] | @tsv' <<<"$out" 2>/dev/null) || rows=""
  while IFS=$'\t' read -r name bucket link; do
    [ -n "$name" ] || continue
    n=$((n + 1))
    [ "$bucket" = cancel ] && [[ $link =~ $re ]] || break
    slug=${BASH_REMATCH[1]} run=${BASH_REMATCH[2]} job=${BASH_REMATCH[3]}
    jj=$(gh api "repos/$slug/actions/jobs/$job" 2>/dev/null) || break
    jq -e "$WF_RUNNERLESS_JQ runnerless" <<<"$jj" >/dev/null 2>&1 || break
    rj=$(gh api "repos/$slug/actions/runs/$run" 2>/dev/null) || break
    jatt=$(jq -r '.run_attempt // ""' <<<"$jj" 2>/dev/null) att=$(jq -r '.run_attempt // ""' <<<"$rj" 2>/dev/null)
    st=$(jq -r '.status // ""' <<<"$rj" 2>/dev/null) concl=$(jq -r '.conclusion // ""' <<<"$rj" 2>/dev/null)
    case "$jatt:$att" in *[!0-9:]* | :* | *:) break ;; esac
    # GitHub's drop leaves the run `failure`; a run cancelled by a newer push (concurrency group) or by hand is `cancelled`
    # and is never rerun (that rerun would cancel the newer push's CI). A newer attempt's conclusion is not this job's.
    [ "$st" != completed ] || [ "$att" != "$jatt" ] || [ "$concl" = failure ] || break
    ok=$((ok + 1)); key="$slug#$run"
    if [ "$st" != completed ] || [ "$att" -gt "$jatt" ]; then pending="$pending, $name (run $run)"
    elif [ "${WF_NO_WAIT_CI:-0}" = 1 ] || [ "$att" -ge 2 ]; then
      notready="${notready}CI: $name cancelled without a runner (runner-less cancel, not a test failure; run $run, attempt $att): gh run rerun $run --failed -R $slug, then prep again$nl"
    else
      case " $RUNNERLESS_RERUN $runs " in
        *" $key "*) pending="$pending, $name (run $run)" ;;
        *) runs="$runs $key"; rerun="$rerun$name$tab$slug$tab$run$nl" ;;
      esac
    fi
  done <<<"$rows"
  if [ "$n" = 0 ] || [ "$ok" != "$n" ]; then printf 'NOT READY #%s:\nCI: failed check(s):%s\n' "$pr" "$2"; exit 1; fi
  if [ "${WF_NO_WAIT_CI:-0}" = 1 ] && [ -n "$pending" ]; then # pending passes under WF_NO_WAIT_CI=1: a cancel never does
    notready="${notready}CI: ${pending#, } cancelled without a runner, its rerun not done (runner-less cancel; WF_NO_WAIT_CI=1 waits for no rerun): rerun prep when it is done$nl"
  fi
  [ -z "$notready" ] || { printf 'NOT READY #%s:\n%s' "$pr" "$notready"; exit 1; }
  while IFS=$'\t' read -r name slug run; do
    [ -n "$name" ] || continue
    if err=$(gh run rerun "$run" --failed -R "$slug" 2>&1); then
      echo "$name got no runner (runner-less cancel, run $run): rerun started"
      RUNNERLESS_RERUN="$RUNNERLESS_RERUN $slug#$run"; pending="$pending, $name (run $run)"
    else
      notready="${notready}CI: $name cancelled without a runner (runner-less cancel, not a test failure; run $run): its rerun was refused ($(printf '%s' "$err" | head -c 200 | tr '\n' ' ')): gh run rerun $run --failed -R $slug, then prep again$nl"
    fi
  done <<<"$rerun"
  [ -z "$notready" ] || { printf 'NOT READY #%s:\n%s' "$pr" "$notready"; exit 1; }
  gate_msg=$(printf 'WAIT #%s: CI pending: rerun of %s after a runner-less cancel (rerun prep when it is done)' "$pr" "${pending#, }")
  return 2
}

runs_of() { # runs_of <sha>: "<workflow path>\t<status>\t<name>" per workflow run GitHub created for the commit (any event;
  # the path without an `@<ref>` suffix); exit 1 when the runs cannot be read. A fact GitHub states, no YAML is read (#89).
  local out
  out=$(gh api "repos/{owner}/{repo}/actions/runs?head_sha=$1&per_page=100" --paginate 2>/dev/null) || return 1
  # --paginate: one JSON object per page; each must hold the list
  jq -se 'length > 0 and all(.[]; .workflow_runs | type == "array")' >/dev/null 2>&1 <<<"$out" || return 1
  jq -r '.workflow_runs[] | "\((.path // "") | sub("@.*$"; ""))\t\(.status // "")\t\(.name // "")"' <<<"$out"
}

wf_events() { # wf_events: the trigger events of the workflow file on stdin, one per line: the top-level `on:` key only
  # (also "on"/'on'), as a scalar, a flow list or map on its line, or the block below it (its first-indent keys and list
  # items, also a list at column 0), a flow collection also over several lines. Comments, `run:` steps, `if:` expressions and
  # keys outside `on:` do not count.
  awk -v q="'" '
    function unq(s) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); if (s ~ ("^[\"" q "].*[\"" q "]$")) s = substr(s, 2, length(s) - 2); return s }
    function key(s,   i) { i = index(s, ":"); if (i) s = substr(s, 1, i - 1); return unq(s) }
    function flow(s,   i, c, d, item) { # top-level items of a [..] or {..}: list values or map keys
      d = 0; item = ""
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c == "[" || c == "{") { if (d == 0) { d = 1; continue } d++; continue }
        if (c == "]" || c == "}") { d--; if (d == 0) { if (key(item) != "") print key(item); return } continue }
        if (d == 1 && c == ",") { if (key(item) != "") print key(item); item = ""; continue }
        if (d == 1) item = item c
      }
    }
    function open_(s,   t) { t = s; return gsub(/[[{]/, "", t) - gsub(/[]}]/, "", s) }
    { sub(/^#.*/, ""); sub(/[[:space:]]#.*/, "") }
    fl != "" { fl = fl " " $0; if (open_(fl) <= 0) { flow(fl); fl = "" } next } # a flow collection spread over lines
    on && ind <= 0 && /^-([[:space:]]|$)/ { ind = 0; line = $0; sub(/^-[[:space:]]*/, "", line); print unq(line); next } # a list at column 0
    /^[^[:space:]]/ {
      on = 0
      if ($0 ~ ("^([\"" q "]?)on[\"" q "]?[[:space:]]*:")) {
        rest = $0; sub(/^[^:]*:/, "", rest); rest = unq(rest)
        if (rest == "") { on = 1; ind = -1 }
        else if (rest ~ /^[[{]/) { if (open_(rest) <= 0) flow(rest); else fl = rest }
        else print rest
      }
      next
    }
    on && /[^[:space:]]/ {
      match($0, /^[[:space:]]*/); if (ind < 0) ind = RLENGTH
      if (RLENGTH != ind) next
      line = substr($0, ind + 1)
      if (line ~ /^-[[:space:]]/) { sub(/^-[[:space:]]*/, "", line); print unq(line) } else print key(line)
    }'
}

pr_trigger() { # pr_trigger <dir> <base ref>: print the first PR event a committed workflow runs on and exit 0, else exit 1:
  # pull_request from the workflows of HEAD there, pull_request_target from the base branch's copy (GitHub runs that one)
  local ev ref f evs
  for ev in pull_request pull_request_target; do
    ref=HEAD; [ "$ev" = pull_request ] || ref=$2
    while IFS= read -r f; do
      # captured first: `grep -q` on a pipe can SIGPIPE the writer under pipefail and read as no match (#93)
      case "$f" in *.yml | *.yaml) evs=$(git -C "$1" show "$ref:$f" 2>/dev/null | wf_events); grep -qxF "$ev" <<<"$evs" && { echo "$ev"; return 0; } ;; esac
    done < <(git -C "$1" ls-tree --name-only "$ref" .github/workflows/ 2>/dev/null)
  done
  return 1
}

regen_conflict() { # regen_conflict <wt> <base> <premerge> <tracked changes before the merge>, inside a failed merge of
  # origin/<base>: when every conflicted file matches WF_REGEN_GLOBS (generated files, e.g. visual baselines) and the
  # project has wf_regen, take the base's version, commit the merge, run `wf_regen <files>` and commit what it changed
  # inside the globs (#15). 1 = not this case (the caller aborts the merge as before). A failure after the merge commit
  # resets to <premerge> and dies; a clean tree before the merge is required, so that reset never drops local work.
  # Paths are read NUL-separated (-z): a quoted non-ASCII name would match no glob.
  local wt=$1 base=$2 pre=$3 f out merged before
  local -a files=() add=()
  [ ${#WF_REGEN_GLOBS[@]} -gt 0 ] && wf_has wf_regen || return 1
  git -C "$wt" rev-parse -q --verify MERGE_HEAD >/dev/null || return 1
  while IFS= read -r -d '' f; do files+=("$f"); done < <(git -C "$wt" diff -z --name-only --diff-filter=U)
  [ ${#files[@]} -gt 0 ] || return 1
  for f in "${files[@]}"; do
    wf_match "$f" "${WF_REGEN_GLOBS[@]}" || return 1
    # both sides must have the file (a modify/delete has no version to regenerate from)
    [ "$(git -C "$wt" ls-files -u -- "$f" | awk '$3==2||$3==3{print $3}' | sort -u | tr -d '\n')" = 23 ] || return 1
  done
  [ -z "$4" ] || { echo "regen skipped: tracked local changes in $wt"; return 1; }
  # untracked files inside the globs from before prep (a local snapshot run) are no one's to delete or commit
  out=$(git -C "$wt" ls-files -z --others --exclude-standard | while IFS= read -r -d '' f; do
    ! wf_match "$f" "${WF_REGEN_GLOBS[@]}" || printf '%s ' "$f"; done)
  [ -z "$out" ] || { echo "regen skipped: untracked files inside WF_REGEN_GLOBS: ${out% }"; return 1; }
  git -C "$wt" checkout -q --theirs -- "${files[@]}" && git -C "$wt" add -- "${files[@]}" && git -C "$wt" commit -q --no-edit || return 1
  undo() { # the files wf_regen created inside the globs go too, so the next merge is not refused over them; an install
    # for the merged tree is redone for the reset one, so the fix worker finds matching dependencies
    git -C "$wt" ls-files -z --others --exclude-standard | while IFS= read -r -d '' f; do
      ! wf_match "$f" "${WF_REGEN_GLOBS[@]}" || rm -f "$wt/$f"; done
    git -C "$wt" reset -q --hard "$pre"
    # the reinstall may rewrite a tracked lockfile: reset again, so the tree is exactly <pre> and a rerun can regen (#89)
    if [ -n "${regen_installed:-}" ]; then
      (cd "$wt" && wf_run wf_install) || echo "WARN: reinstall after the reset failed in $wt"
      git -C "$wt" reset -q --hard "$pre"
    fi
    die "$1 in $wt: merge undone, nothing pushed; route to a fix worker (merge $bref, resolve, verify, push)"
  }
  merged=$(git -C "$wt" rev-parse HEAD)
  # the renderer must be the merged one: install first when the base brought a dependency change (prep's own install
  # after the merge then skips: regen_installed). Captured first: `grep -q` on a pipe can SIGPIPE git under pipefail.
  out=$(git -C "$wt" diff --name-only "$pre" HEAD)
  if wf_has wf_install && grep -qxE 'package(-lock)?\.json' <<<"$out"; then
    regen_installed=1; (cd "$wt" && wf_run wf_install) || undo "dependency install before wf_regen failed"
  fi
  # what the install changed (a rewritten lockfile) is not wf_regen's change and is not committed, as after prep's own install;
  # wf_regen must leave every tracked file outside the globs as it found it: compared by content, not by name (#89)
  before=$(outside_snap "$wt")
  echo "conflict limited to WF_REGEN_GLOBS (${files[*]}): base version taken, running wf_regen"
  (cd "$wt" && wf_regen "${files[@]}") || undo "wf_regen failed"
  [ "$(git -C "$wt" rev-parse HEAD)" = "$merged" ] || undo "wf_regen moved HEAD (it must leave committing to prep)"
  out=$(LC_ALL=C comm -3 <(printf '%s\n' "$before") <(outside_snap "$wt") | sed 's/^[[:space:]]*//; s/^[^ ]* //' | { grep . || :; } | LC_ALL=C sort -u | tr '\n' ' ')
  [ -z "$out" ] || undo "wf_regen changed files outside WF_REGEN_GLOBS: ${out% }"
  while IFS= read -r -d '' f; do ! wf_match "$f" "${WF_REGEN_GLOBS[@]}" || add+=("$f"); done < <(git -C "$wt" diff -z --name-only HEAD)
  while IFS= read -r -d '' f; do ! wf_match "$f" "${WF_REGEN_GLOBS[@]}" || add+=("$f"); done < <(git -C "$wt" ls-files -z --others --exclude-standard)
  if [ ${#add[@]} -gt 0 ]; then
    { git -C "$wt" add -- "${add[@]}" && git -C "$wt" commit -q -m "chore: regenerate ${files[*]} after merging $bref (merge-pr.sh prep)"; } ||
      undo "commit of the regenerated files failed"
  fi
  echo "regenerated after a conflict limited to WF_REGEN_GLOBS: ${files[*]}"
}

outside_snap() { # outside_snap <wt>: "<blob hash|deleted> <path>" per tracked file changed against HEAD outside WF_REGEN_GLOBS
  local f h
  git -C "$1" diff -z --name-only --no-renames HEAD | while IFS= read -r -d '' f; do
    wf_match "$f" "${WF_REGEN_GLOBS[@]}" && continue
    h=$(git -C "$1" hash-object -- "$f" 2>/dev/null) && [ -n "$h" ] || h=deleted
    printf '%s %s\n' "$h" "$f"
  done | LC_ALL=C sort
}

skip_ci_check() { # skip_ci_check <wt> <pre-merge head> <base ref>: whether the base change touched none of the PR's files (#94).
  # Both sides from their merge base, `--no-renames` (a rename is its old and its new path, a delete its path). A path
  # git merges with `merge=union` (e.g. CHANGELOG.md) is an overlap too (#157): GitHub merges without the driver, so two
  # added lines at one spot conflict there although the local merge is clean; the push carries the union-merged file.
  # Exit 0 printing "<k> base file(s)"; exit 1 printing why not (an overlap, a base change under .github/: the old
  # head's CI ran other workflows).
  local wt=$1 pre=$2 ref=$3 mb bf pf both f union="" hard=""
  mb=$(git -C "$wt" merge-base "$pre" "$ref") || { echo "no merge base of the head and $ref"; return 1; }
  bf=$(git -C "$wt" diff --name-only --no-renames -z "$mb" "$ref" | tr '\0' '\n' | LC_ALL=C sort -u | { grep . || :; })
  pf=$(git -C "$wt" diff --name-only --no-renames -z "$mb" "$pre" | tr '\0' '\n' | LC_ALL=C sort -u | { grep . || :; })
  f=$(grep '^\.github/' <<<"$bf" | head -1)
  [ -z "$f" ] || { echo "the base changes $f under .github/"; return 1; }
  both=$(LC_ALL=C comm -12 <(printf '%s\n' "$bf") <(printf '%s\n' "$pf") | { grep . || :; })
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if [ "$(git -C "$wt" check-attr merge -- "$f" | sed 's/.*: merge: //')" = union ]; then union="$union$f"$'\n'; else hard="$hard$f"$'\n'; fi
  done <<<"$both"
  [ -z "$hard$union" ] || {
    echo "base and PR both touch $({ printf '%s' "$hard"; printf '%s' "$union" | sed 's/$/ (merge=union: GitHub merges without it)/'; } | short_list)"
    return 1
  }
  printf '%s base file(s)\n' "$(grep -c . <<<"$bf")"
}

changelog_misplaced() { # changelog_misplaced <wt> <base ref>: "<heading> | <line>" per non-blank line the PR adds to
  # CHANGELOG.md (its net diff against the base it contains) that sits under another `## ` heading than `## [Unreleased]`
  # in HEAD's file (#92). Only pure additions count (#100): a hunk that also removes lines is a correction of an entry
  # (a moved [Unreleased] line arrives as an addition alone), and the preamble above the first `## ` heading is never a
  # release. Nothing when HEAD has no CHANGELOG.md or no `## [Unreleased]`, or when the PR adds or removes a `## `
  # heading itself (a release edit, which moves lines on purpose).
  local wt=$1 ref=$2 cl d nums
  cl=$(git -C "$wt" show HEAD:CHANGELOG.md 2>/dev/null) || return 0
  grep -q '^## \[Unreleased\]' <<<"$cl" || return 0
  d=$(git -C "$wt" diff -U0 --no-color --no-ext-diff "$ref" HEAD -- CHANGELOG.md 2>/dev/null) || return 0
  [ -n "$d" ] || return 0
  ! grep -Eq '^[-+]## ' <<<"$d" || return 0
  # new-side numbers of the added lines of hunks that remove nothing (-U0: no context lines; the old side's count is 0)
  nums=$(awk '/^@@ /{ h = 1; split($2, o, ","); pure = (o[2] != "" && o[2] + 0 == 0); split($3, a, ","); n = substr(a[1], 2) + 0; next }
    !h { next } /^\+/ { if (pure && $0 !~ /^\+[[:space:]]*$/) print n; n++ }' <<<"$d")
  [ -n "$nums" ] || return 0
  NUMS=$nums awk 'BEGIN { k = split(ENVIRON["NUMS"], a, "\n"); for (i = 1; i <= k; i++) want[a[i]] = 1 }
    /^## / { head = $0 }
    (NR in want) && head != "" && head !~ /^## \[Unreleased\]/ { print head " | " $0 }' <<<"$cl"
}

dirty_paths() { # dirty_paths <dir> [--tracked]: tracked files changed against HEAD (staged or not, deleted included) and,
  # without --tracked, untracked files that are not ignored and not output an earlier prep verify left (own_output);
  # minus WF_DIRTY_OK_GLOBS (setup-made, e.g. a rewritten lockfile)
  local p rec
  rec="$(cd "$1" && git rev-parse --absolute-git-dir)/prep-output"
  git -C "$1" diff --name-only --no-renames -z HEAD | while IFS= read -r -d '' p; do
    wf_match "$p" "${WF_DIRTY_OK_GLOBS[@]+"${WF_DIRTY_OK_GLOBS[@]}"}" || printf '%s\n' "$p"
  done
  [ "${2:-}" = --tracked ] && return 0
  git -C "$1" ls-files --others --exclude-standard -z | while IFS= read -r -d '' p; do
    wf_match "$p" "${WF_DIRTY_OK_GLOBS[@]+"${WF_DIRTY_OK_GLOBS[@]}"}" && continue
    own_output "$1" "$rec" "$p" && continue
    printf '%s\n' "$p"
  done
}

# prep's own verify output (#89): `prep-output` in the worktree's git dir holds "<blob hash> <path>" per untracked file an
# earlier prep verify created. A file is exempt from the dirty-tree refusal only while it is still untracked and still
# those bytes: a user's edit, a tracked path or a path-only line from before matches nothing (fail closed).
own_output() { # own_output <dir> <record> <path>: exit 0 when <path> is a recorded output of prep's verify, unchanged
  local h
  [ -f "$2" ] || return 1
  case "$3" in *$'\n'*) return 1 ;; esac
  h=$(git -C "$1" hash-object -- "$3" 2>/dev/null) && [ -n "$h" ] || return 1
  grep -qxF -- "$h $3" "$2"
}
own_output_write() { # own_output_write <dir> <record> <paths file>: rewrite the record with the current hash of every
  # listed path that is still untracked (the caller lists the files the verify created and those that were prep's own
  # before it: a verify may rewrite its report with other bytes). Pruned: a removed or now tracked file drops out.
  local p h
  untracked "$1" | while IFS= read -r p; do
    grep -qxF -- "$p" "$3" || continue
    h=$(git -C "$1" hash-object -- "$p" 2>/dev/null) && [ -n "$h" ] && printf '%s %s\n' "$h" "$p"
  done >"$2.t"
  mv "$2.t" "$2"
}

untracked() { # untracked <dir>: untracked, not-ignored files, raw names read NUL-separated (a name with a newline is left out)
  git -C "$1" ls-files -z --others --exclude-standard | while IFS= read -r -d '' p; do
    case "$p" in *$'\n'*) ;; *) printf '%s\n' "$p" ;; esac
  done | LC_ALL=C sort
}

short_list() { # short_list: the lines on stdin as "a, b, c" (at most 5, then "and <k> more")
  awk 'NR <= 5 {s = s (NR > 1 ? ", " : "") $0} END {if (NR > 5) s = s " and " NR - 5 " more"; print s}'
}

worktree_of() { # worktree path that has <branch> checked out
  git worktree list --porcelain | awk -v b="refs/heads/$1" '/^worktree /{p=substr($0,10)} $0=="branch " b {print p; exit}'
}

repo_slug() { # repo_slug <dir>: owner/repo a checkout's PRs live on (#100): wf_checkout_slug (lib.sh: gh-resolved=base,
  # upstream, origin); none on GitHub: `gh repo view` in that checkout (a caller's GH_REPO ignored); fails when that finds none either
  local u
  wf_checkout_slug "$1" && return 0
  u=$(cd "$1" && env -u GH_REPO gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null) && [ -n "$u" ] || return 1
  printf '%s\n' "$u"
}
lc() { printf '%s\n' "$1" | tr '[:upper:]' '[:lower:]'; }

main_ff() { # main_ff <base>: the main checkout (cwd) to <remote>/<base>, fast-forward only, when the project has no
  # wf_after_merge (#134). The remote names the PR's repo as prep's base does (a fork checkout: upstream). One line either
  # way; 1 = not updated (another branch, a failed fetch, local commits or changes in the way): nothing reset or stashed.
  local base=$1 remote=origin slug err
  [ -n "$base" ] || { echo "main checkout: not updated: the PR's base branch is unknown"; return 1; }
  if slug=${GH_REPO:-$(wf_checkout_slug . || :)} && [ -n "$slug" ]; then remote=$(wf_remote_for_slug . "$slug") || remote=origin; fi
  [ "$(git branch --show-current)" = "$base" ] || { echo "main checkout: not updated: on $(git branch --show-current | grep . || echo 'a detached HEAD'), not $base"; return 1; }
  git fetch -q "$remote" "$base" 2>/dev/null || { echo "main checkout: not updated: git fetch $remote $base failed"; return 1; }
  if git merge-base --is-ancestor "$remote/$base" HEAD; then echo "main checkout: up to date"; return 0; fi
  err=$(git merge -q --ff-only "$remote/$base" 2>&1) || { echo "main checkout: not updated: $(printf '%s\n' "$err" | grep . | head -1)"; return 1; }
  echo "main checkout: updated to $(git rev-parse --short HEAD)"
}

# The project's PreToolUse hooks for Bash in a checkout's settings (settings.json, then settings.local.json), one JSON line
# {command, timeout} each, matched as Claude Code matches a tool name: matcher absent, empty or `*` = every tool, else an
# anchored regex (`Bash|Monitor`, `Bash`). Only `type: command` hooks run; Claude Code's default timeout is 600 s.
GATE_HOOKS_JQ='(.hooks.PreToolUse // [])[]
  | select((.matcher // "") as $m | $m == "" or $m == "*" or ("Bash" | test("^(?:" + $m + ")$")))
  | (.hooks // [])[] | select(.type == "command") | {command, timeout: (.timeout // 600)}'

# The hook's supervisor (#236): it leads a process group of its own (so a kill reaches what the hook started, an E2E
# runner), runs the hook as its child and passes on its exit (128 + signal when one ended it); once its parent, the gate,
# is gone (a SIGKILL no trap sees, or a trap that could not run), it ends the whole group itself
GATE_SUPERVISOR='use POSIX ":sys_wait_h"; my $gate = getppid(); setpgrp(0, 0);
  my $pid = fork; defined $pid or exit 127;
  if (!$pid) { exec @ARGV or exit 127 }
  while (1) {
    if (waitpid($pid, WNOHANG) == $pid) { exit($? & 127 ? 128 + ($? & 127) : $? >> 8) }
    if (getppid() != $gate) { $SIG{TERM} = "IGNORE"; kill "TERM", -$$; sleep 2; kill "KILL", -$$; exit 137 }
    select(undef, undef, undef, 0.2);
  }'
GATE_HOOK_PID="" GATE_RC=""
gate_hook() { # gate_hook <command> <timeout s> <input file> <dir> <out> <err>: run one hook in <dir> as Claude Code does,
  # killed with its children (own process group) after <timeout>; sets GATE_RC to `timeout` or the exit code. Called
  # in the gate's own shell, not in $(…): a command substitution defers the gate's TERM trap until the hook ends (#236)
  local cmd=$1 to=$2 in=$3 dir=$4 out=$5 err=$6 pid waited=0 tmo=0 rc
  (cd "$dir" && CLAUDE_PROJECT_DIR=$dir exec perl -e "$GATE_SUPERVISOR" bash -c "$cmd") <"$in" >"$out" 2>"$err" &
  GATE_HOOK_PID=$!; pid=$GATE_HOOK_PID # the global first, for gate_cancel (a signal before it: the supervisor ends the hook)
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge "$to" ]; then
      tmo=1; kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null
      sleep 2; kill -KILL -- "-$pid" 2>/dev/null; break
    fi
    sleep 1; waited=$((waited + 1))
  done
  wait "$pid" 2>/dev/null; rc=$?
  GATE_HOOK_PID=""
  if [ "$tmo" = 1 ]; then GATE_RC=timeout; else GATE_RC=$rc; fi
}

gate_cancel() { # gate_cancel <pr> <exit code>: the gate itself was signalled (TERM, INT, HUP) while a hook may run: end the
  # hook's process group first, so no E2E tier outlives the gate, then exit without a record
  trap '' TERM INT HUP
  if [ -n "$GATE_HOOK_PID" ]; then
    kill -TERM -- "-$GATE_HOOK_PID" 2>/dev/null; sleep 1; kill -KILL -- "-$GATE_HOOK_PID" 2>/dev/null
  fi
  echo "gate CANCELLED #$1: the gate was stopped; its running hook was ended, nothing recorded: run gate again"
  exit "$2"
}

gate_run() { # gate_run <pr>: the merge gate of a session outside the PR's repo (#233); see `gate` in the header
  local pr=${1:-} info sha now slug main hooks f p k=0 line cmd to in out err rc why tmp rec
  case "$pr" in '' | *[!0-9]*) die "gate <pr>: a PR number" ;; esac
  info=$(gh pr view "$pr" --json state,headRefOid) || die "gh pr view $pr failed"
  [ "$(jq -r .state <<<"$info")" = OPEN ] || die "PR #$pr is not open ($(jq -r .state <<<"$info"))"
  sha=$(jq -r .headRefOid <<<"$info")
  main=$(wf_main_root); [ -n "$main" ] || die "gate: not in a git checkout: run it with -R <owner/repo> -C <checkout>"
  slug=${GH_REPO:-}; [ -n "$slug" ] || slug=$(repo_slug "$main") || die "gate: cannot tell the GitHub repo of $main"
  # the main checkout's hooks, as a session in it loads them: never a PR worktree's copy, which the PR itself can change
  tmp=$(mktemp -d); hooks="$tmp/hooks"; : >"$hooks"
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT
  trap "gate_cancel '$pr' 143" TERM; trap "gate_cancel '$pr' 130" INT; trap "gate_cancel '$pr' 129" HUP
  for f in settings.json settings.local.json; do
    p="$main/.claude/$f"; [ -f "$p" ] || continue
    jq -c "$GATE_HOOKS_JQ" "$p" >>"$hooks" 2>"$tmp/jqerr" || {
      echo "gate BLOCKED #$pr: cannot read the PreToolUse hooks of $p ($(head -1 "$tmp/jqerr")): fix the file, then run gate again"; exit 1; }
  done
  in="$tmp/input.json"
  jq -nc --arg c "gh pr merge $pr --merge" --arg d "$main" --arg p "$pr" \
    '{session_id: "merge-pr-gate", transcript_path: "", cwd: $d, permission_mode: "default", hook_event_name: "PreToolUse",
      tool_name: "Bash", tool_input: {command: $c, description: ("Merge PR #" + $p)}}' >"$in"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    cmd=$(jq -r .command <<<"$line"); to=$(jq -r '.timeout | floor' <<<"$line" 2>/dev/null) || to=600
    case "$to" in '' | *[!0-9]* | 0) to=600 ;; esac
    k=$((k + 1)); out="$tmp/out.$k"; err="$tmp/err.$k"
    echo "gate: hook $k: $cmd"
    gate_hook "$cmd" "$to" "$in" "$main" "$out" "$err" </dev/null; rc=$GATE_RC
    cat "$err" >&2; why=""
    # stdout: JSON (it starts with `{`) is the hook's decision, any other text is shown
    if [ "$(tr -d ' \t\r\n' <"$out" | head -c 1)" = "{" ]; then
      if ! why=$(jq -sr '[.[] | select(.decision == "block" or .continue == false or
            ((.hookSpecificOutput.permissionDecision // "") | . == "deny" or . == "ask"))
          | (.reason // .hookSpecificOutput.permissionDecisionReason // .stopReason // "blocked")] | first // empty' "$out" 2>/dev/null); then
        why="unreadable JSON on stdout: $(head -c 200 "$out" | tr '\n' ' ')"
      fi
    else
      cat "$out"
    fi
    case "$rc" in
      timeout) why="timed out after ${to}s" ;;
      0) ;;
      2) why="$(tail -3 "$err" | tr '\n' ' ' | sed 's/ $//')"; why=${why:-exit 2} ;;
      *) why="exited $rc${why:+; $why}: $(tail -3 "$err" | tr '\n' ' ' | sed 's/ $//')" ;;
    esac
    [ -z "$why" ] || { echo "gate BLOCKED #$pr: $cmd: $why"; exit 1; }
  done <"$hooks"
  [ "$k" -gt 0 ] || echo "gate: no project PreToolUse hook for Bash in $main: nothing to run"
  # the head must still be the one gated: a push while the hooks ran would merge an ungated head
  now=$(gh pr view "$pr" --json headRefOid -q .headRefOid) || die "gh pr view $pr failed" # no pipe: no pipefail to rely on
  [ "$now" = "$sha" ] || { echo "gate: head of #$pr moved during the gate ($sha -> $now): run gate again"; exit 1; }
  rec=$(wf_gate_record "$slug" "$pr")
  mkdir -p "$(dirname "$rec")" && printf '%s\n' "$sha" >"$rec.tmp" && mv "$rec.tmp" "$rec" || die "gate: cannot write $rec"
  echo "gate passed #$pr at $sha ($k hooks)"
  echo "merge: gh pr merge $pr --merge --match-head-commit $sha -R $slug"
}

# -R/--repo and -C, anywhere on the line (cross-repo PRs); every other word stays in order
repo_opt=""; dir_opt=""; args=()
while [ $# -gt 0 ]; do
  case "$1" in
    -R | --repo) [ $# -ge 2 ] && [ -n "$2" ] || die "$1 <owner/repo>"; repo_opt=$2; shift 2 ;;
    --repo=*) repo_opt=${1#--repo=}; [ -n "$repo_opt" ] || die "--repo <owner/repo>"; shift ;;
    -C) [ $# -ge 2 ] && [ -n "$2" ] || die "-C <dir>"; dir_opt=$2; shift 2 ;;
    *) args+=("$1"); shift ;;
  esac
done
set -- "${args[@]+"${args[@]}"}"
CALLER_PWD=$PWD # the caller's directory: kept by after's cleanup, compared by prep's worktree warning
if [ -n "$repo_opt" ] || [ -n "$dir_opt" ]; then
  want=""
  if [ -n "$repo_opt" ]; then
    case "$repo_opt" in */*/* | /* | */ | *[!A-Za-z0-9_./-]*) die "-R $repo_opt: not owner/repo" ;; */*) ;; *) die "-R $repo_opt: not owner/repo" ;; esac
    want=$(lc "$repo_opt")
  fi
  if [ -n "$dir_opt" ]; then
    target=$(git -C "$dir_opt" rev-parse --show-toplevel 2>/dev/null) || die "-C $dir_opt: not a git checkout"
    if [ -n "$want" ]; then
      got=$(repo_slug "$target") || got=""
      [ "$(lc "$got")" = "$want" ] || die "-C $dir_opt is a checkout of ${got:-no GitHub repo}, not $repo_opt"
    fi
  else
    target=""
    for c in "$PWD" "$DIR/.."; do
      t=$(git -C "$c" rev-parse --show-toplevel 2>/dev/null) || continue
      [ "$(lc "$(repo_slug "$t" || :)")" = "$want" ] && { target=$t; break; }
    done
    [ -n "$target" ] || die "no local checkout of $repo_opt found (neither the current one nor merge-pr.sh's own): pass -C <checkout of $repo_opt>"
  fi
  cd "$target" || die "cd $target failed"
  # gh, rounds.sh, decide.sh and sweep.sh read the target's repo, spelled as its remote spells it (the coordination-log
  # dir is case-sensitive), never a GH_REPO/WF_REPO the caller exported for its own repo; -C on a checkout gh cannot
  # name a repo for either: unset, gh resolves it there
  if slug=$(repo_slug "$target"); then export GH_REPO=$slug WF_REPO=$slug; else unset GH_REPO WF_REPO; fi
fi
section_write() { # section_write <pr> <heading> <file>: replace or insert one `## <heading>` block of the PR body
  local pr=${1:-} head=${2:-} f=${3:-} st b1 out info
  refuse() { echo "merge-pr.sh section: $*" >&2; exit 1; }
  case "$pr" in '' | *[!0-9]*) die "section <pr> <heading> <file>: the PR number, no '#'" ;; esac
  [ -n "$head" ] && [ -f "$f" ] || die "section <pr> <heading> <file>"
  [ "$(head -1 "$f" | tr -d '\r')" = "## $head" ] || die "section: the first line of $f must be '## $head'"
  b1=$(mktemp); out=$(mktemp)
  # shellcheck disable=SC2064
  trap "rm -f '$b1' '$b1.2' '$b1.3' '$out'" EXIT
  info=$(gh pr view "$pr" --json state,body) || refuse "cannot read PR #$pr (nothing written)"
  st=$(jq -r .state <<<"$info") || refuse "PR #$pr: unreadable answer from gh"
  [ "$st" = OPEN ] || refuse "PR #$pr is not open ($st)"
  jq -j .body <<<"$info" >"$b1"
  [ -s "$b1" ] || refuse "PR #$pr has an empty body: write the whole body first (nothing written)"
  awk -v head="## $head" -v secfile="$f" '
    function trim(x) { sub(/\r$/, "", x); sub(/[[:space:]]+$/, "", x); return x }
    BEGIN { while ((getline l < secfile) > 0) sec[++ns] = l; while (ns > 0 && trim(sec[ns]) == "") ns-- }
    { raw[NR] = $0; t = trim($0)
      if ($0 ~ /^(```|~~~)/) fence = !fence
      if (!fence) {
        if (t == head) { if (!s) s = NR; else dup = 1 }
        else if (s && !e && ($0 ~ /^## / || index($0, "🤖 Generated with") == 1)) e = NR
        if (t == "## Review" && !rv) rv = NR
        if (index($0, "🤖 Generated with") == 1) att = NR
      } }
    END {
      if (dup) { print "dup" > "/dev/stderr"; exit 3 }
      if (s && !e) e = NR + 1
      if (s) { at = s; resume = e } else { at = (rv ? rv : (att ? att : NR + 1)); resume = at }
      for (i = 1; i < at; i++) out(raw[i])
      if (!s && at > 1 && trim(raw[at - 1]) != "") out("")
      for (i = 1; i <= ns; i++) out(sec[i])
      if (resume <= NR) out("")
      for (i = resume; i <= NR; i++) out(raw[i])
    }
    function out(l) { print l }' "$b1" >"$out" 2>/dev/null; st=$?
  [ "$st" != 3 ] || refuse "PR #$pr has more than one '## $head' heading: delete the stale one with gh pr edit, then run section again (nothing written)"
  [ "$st" = 0 ] || refuse "could not build the new body (nothing written)"
  # GitHub stores the body raw: a body without a trailing newline stays without one
  if [ -z "$(tail -c 1 "$b1")" ]; then :; else printf '%s' "$(cat "$out")" >"$out.t" && mv "$out.t" "$out"; fi
  for k in 'Closes #' 'No-issue:' 'Part of #' '🤖 Generated with'; do
    [ "$(grep -c "^$k" "$b1")" = "$(grep -c "^$k" "$out")" ] || refuse "the new body would change the '$k' line count: nothing written"
  done
  gh pr view "$pr" --json state,body | jq -j .body >"$b1.2" || refuse "cannot re-read PR #$pr (nothing written)"
  cmp -s "$b1" "$b1.2" || refuse "the body of PR #$pr changed while section ran: nothing written, run it again"
  gh pr edit "$pr" --body-file "$out" >/dev/null || refuse "gh pr edit $pr failed"
  gh pr view "$pr" --json state,body | jq -j .body >"$b1.3" || refuse "cannot read back PR #$pr after the edit: check its body"
  cmp -s "$out" "$b1.3" || refuse "the body read back from PR #$pr differs from the one written: check '## $head' (edit history on GitHub)"
  echo "section '## $head' written on PR #$pr"
}

inarg() { case "$1" in /*) printf '%s\n' "$1" ;; *) printf '%s\n' "$CALLER_PWD/$1" ;; esac; } # a file argument: the caller's

cmd=${1:-}; shift || true
wf_load
case "$cmd" in
  route)
    if [ "${1:-}" = --files ]; then
      f=$(inarg "${2:-}"); [ -n "${2:-}" ] && [ -f "$f" ] || die "route --files <file>"
      lines=0; [ "${3:-}" = --lines ] && lines=${4:?}
      route_files "$f" "$lines"
    else
      [ -n "${1:-}" ] || die "route <pr>"
      route_pr "$1"
    fi ;;
  issues-of)
    f=$(inarg "${1:-}"); [ -n "${1:-}" ] && [ -f "$f" ] || die "issues-of <body file>"
    issues_of "$f" ;;
  review-check)
    f=$(inarg "${1:-}"); [ -n "${1:-}" ] && [ -f "$f" ] || die "review-check <body file> [--route lead|reviewer]"
    want=""; [ "${2:-}" = --route ] && want=${3:-}
    review_check "$f" "$want" ;;
  defer) defer_line "$@" ;;
  section) section_write "${1:-}" "${2:-}" "$(inarg "${3:-}")" ;;
  gate) gate_run "$@" ;;
  prep)
    pr=${1:?usage: prep <pr>}
    info=$(gh pr view "$pr" --json state,headRefName,baseRefName,labels,body) || die "gh pr view $pr failed"
    [ "$(jq -r .state <<<"$info")" = OPEN ] || die "PR #$pr is not open"
    head=$(jq -r .headRefName <<<"$info"); base=$(jq -r .baseRefName <<<"$info")
    # the base comes from the remote that names the PR's repo as gh reads it (GH_REPO, else the checkout's resolver), so
    # a fork checkout merges the upstream base, not the fork's lagging copy (#109); the head stays on origin (pushed there)
    bremote=origin
    if prslug=${GH_REPO:-$(wf_checkout_slug . || :)} && [ -n "$prslug" ]; then
      bremote=$(wf_remote_for_slug . "$prslug") || { bremote=origin; echo "note: no remote names $prslug: base from origin/$base"; }
    fi
    bref=$bremote/$base
    stop=""
    for l in $(jq -r '.labels[].name' <<<"$info"); do
      for h in $WF_HOLD_LABELS; do [ "$l" = "$h" ] && stop="$stop\nhold: PR label $l"; done
    done
    bodyf=$(mktemp); jq -r .body <<<"$info" >"$bodyf"
    issues=$(issues_of "$bodyf" || true)
    # a deliberate addition to a released CHANGELOG version (#100): a line-leading `Changelog: released-edit` above `## Review`
    cl_released_ok=0
    # (one awk reads the whole body: a grep -q after a pipe would SIGPIPE the writer, and pipefail fails the test)
    awk '/^## Review[[:space:]]*$/ { exit } /^Changelog: released-edit[[:space:]]*$/ { f = 1 } END { exit !f }' "$bodyf" && cl_released_ok=1
    # A PR without an issue (e.g. the user's own PR added to a run) opts out with a line-leading `No-issue: <reason>`; a partial PR
    # says `Part of #<n>` (the one rule, with guard.sh: wf_pr_links_issue in lib.sh)
    wf_pr_links_issue "$bodyf" ||
      stop="$stop\nPR body has no line-leading 'Closes #<n>' (or 'No-issue: <reason>' or 'Part of #<n>')"
    for n in $issues; do # every closed issue (a batch PR closes several); a failed lookup holds (fail closed)
      ilabels=$(gh issue view "$n" --json labels -q '.labels[].name') || die "gh issue view $n failed: cannot check holds"
      for l in $ilabels; do
        [ "$l" = needs-decision ] && stop="$stop\nhold: issue #$n has an open needs-decision"
        for h in $WF_HOLD_LABELS; do [ "$l" = "$h" ] && stop="$stop\nhold: issue #$n label $l"; done
      done
      # a sprint member whose tracker the PR does not close leaves the tracker open after the sprint (and its decision
      # request unresolved): only a `sprint` issue costs the extra lookup; a failed lookup holds (fail closed)
      case " $(echo $ilabels) " in *" sprint "*)
        tl=$(gh issue list --label sprint --state open --json number,body --limit 100) || die "gh issue list --label sprint failed: cannot check the sprint tracker of #$n"
        for t in $(jq -r '.[] | select((.body // "") | test("^\\s*<!-- sprint-tracker -->")) | .number' <<<"$tl"); do
          mst=$(jq -r --argjson t "$t" '.[] | select(.number == $t) | .body' <<<"$tl" | wf_sprint_rows | awk -F'\t' -v n="$n" '$1 == n { print "row " $2; exit }')
          # no row for #n here: not this tracker; a row that says `dropped` is a member the PR does not close
          [ -n "$mst" ] && [ "$mst" != "row dropped" ] || continue
          printf '%s\n' "$issues" | grep -qx "$t" || stop="$stop\nPR closes sprint member #$n but not its tracker #$t: add 'Closes #$t'"
        done ;;
      esac
    done
    # Only a fail-closed read here: a failed check of a head prep is about to replace (base merged in, commits pushed)
    # is no refusal; the checks of the head prep leaves behind decide (below).
    ci_state "$pr" >/dev/null || die "cannot read CI checks of PR #$pr (nothing merged or pushed)"
    r=$(route_pr "$pr") && [ -n "$r" ] || die "route for PR #$pr failed"
    echo "route $r"
    msg=$(review_check "$bodyf" "${r%%:*}") || stop="$stop\n$msg"
    # a fix round the subagent coordinator started and no delta-review covers (rounds.sh; the Orca mode writes no markers).
    # A round state that cannot be read holds (fail closed), like a failed label lookup above.
    if [ -n "$issues" ]; then
      # shellcheck disable=SC2086
      if rs=$("$DIR/rounds.sh" state "$pr" $issues 2>"$bodyf.err") && read -r _ rk rphase <<<"$rs" && [ -n "${rphase:-}" ] &&
        case "$rk" in *[!0-9]*) false ;; esac; then
        if [ "$rk" != 0 ]; then
          if [ "$rphase" = started ]; then stop="$stop\nreview: fix round $rk of #$(echo $issues | sed 's/ / #/g') is still in flight (no FIXED recorded): run plan.sh for the next step: the fix worker while a finding is -> open, else its delta-review"
          else stop="$stop\nreview: fix round $rk ($rphase) of #$(echo $issues | sed 's/ / #/g') has no delta-review yet: run it, then rounds.sh delta"; fi
        fi
      else
        stop="$stop\nreview: cannot read the fix rounds of PR #$pr: $(head -c 300 "$bodyf.err" | grep . || echo 'rounds.sh printed no reason')"
      fi
      rm -f "$bodyf.err"
    fi
    # Orca's setup `npm install` rewrites package-lock.json; committed without a package.json change it breaks `npm ci` in CI
    files=$(gh pr diff "$pr" --name-only 2>/dev/null || true)
    if grep -qx package-lock.json <<<"$files" && ! grep -qx package.json <<<"$files"; then
      stop="$stop\npackage-lock.json is in the diff without package.json: restore it (git checkout $bref -- package-lock.json), commit, push"
    fi
    rm -f "$bodyf"
    if [ -n "$stop" ]; then printf 'NOT READY #%s:%b\n' "$pr" "$stop"; exit 1; fi
    wt=$(worktree_of "$head")
    [ -n "$wt" ] || die "no local worktree has $head checked out; check it out (git worktree add) and rerun"
    if [ "$bremote" = origin ]; then git -C "$wt" fetch -q origin "$base" "$head" || die "fetch failed in $wt"
    else { git -C "$wt" fetch -q origin "$head" && git -C "$wt" fetch -q "$bremote" "$base"; } || die "fetch failed in $wt"; fi
    case "$(cd "$CALLER_PWD" 2>/dev/null && pwd -P)/" in "$wt"/*) echo "WARN: cwd is the PR's worktree: cd to the main checkout before gh pr merge and after (cleanup removes the worktree)" ;; esac
    # remote head ahead of the local one (someone ran `gh pr update-branch`): fast-forward below, never push over it
    ffwd=0
    if ! git -C "$wt" merge-base --is-ancestor "origin/$head" HEAD && git -C "$wt" merge-base --is-ancestor HEAD "origin/$head"; then ffwd=1; fi
    git -C "$wt" merge-base --is-ancestor HEAD "origin/$head" || git -C "$wt" merge-base --is-ancestor "origin/$head" HEAD ||
      die "$wt and origin/$head have diverged (local $(git -C "$wt" rev-parse --short HEAD), remote $(git -C "$wt" rev-parse --short "origin/$head")): nothing pushed; route to a fix worker (merge origin/$head, resolve, push)"
    gitdir=$(cd "$wt" && git rev-parse --absolute-git-dir)
    tree_fp() { { git -C "$wt" diff HEAD; git -C "$wt" status --porcelain --untracked-files=no; } | git hash-object --stdin; }
    # a rerun after a WAIT on the head prep verified, with the same tracked changes, verifies nothing: the worktree cannot
    # make it pass, and output its own verify left behind is no dirt (prep-verified: "<sha> <fingerprint of the tracked
    # changes>" of the last head that passed)
    skip=0
    if [ $ffwd = 0 ] && git -C "$wt" merge-base --is-ancestor "$bref" HEAD &&
      [ "$(cat "$gitdir/prep-verified" 2>/dev/null)" = "$(git -C "$wt" rev-parse HEAD) $(tree_fp)" ]; then skip=1; fi
    # verify runs on the worktree as it is: an uncommitted fix or a file never added would pass verify while the pushed
    # commit fails. Gitignored files (dependencies, env, caches) are the environment, not dirt: a verify that passes only
    # because of one is not caught here (accepted, #81).
    if [ $skip = 0 ]; then
      dirt=$(dirty_paths "$wt")
      if [ -n "$dirt" ]; then
        printf 'NOT READY #%s:\nworktree %s has uncommitted changes: %s: commit or discard them (or name a setup-made path in WF_DIRTY_OK_GLOBS), then rerun prep (nothing merged or pushed)\n' "$pr" "$wt" "$(short_list <<<"$dirt")"
        exit 1
      fi
    fi
    if [ $ffwd = 1 ]; then git -C "$wt" merge -q --ff-only "origin/$head" || die "cannot fast-forward $wt to origin/$head (local changes?)"; fi
    # a worktree nobody set up (a harness or hand-made one) has no dependencies, interpreter or links: its verify would fail
    # as if the code were wrong (#132). Once per worktree (lib.sh marker), before the merge, so wf_regen has them too.
    wf_setup_worktree "$wt"; src=$?
    if [ $src = 1 ]; then die "worktree setup ($(wf_setup_hook)) failed in $wt (nothing merged or pushed)"
    elif [ $src = 0 ]; then
      echo "setup: $(wf_setup_hook) in $wt"
      inst=$(dirty_paths "$wt" --tracked)
      if [ -n "$inst" ]; then
        printf 'NOT READY #%s:\n%s changed tracked files in %s: %s: commit them, or name a setup-made path in WF_DIRTY_OK_GLOBS, then rerun prep (nothing merged or pushed)\n' "$pr" "$(wf_setup_hook)" "$wt" "$(short_list <<<"$inst")"
        exit 1
      fi
    fi
    # an allowed local change (WF_DIRTY_OK_GLOBS: a lockfile this or an earlier setup rewrote) that the base also changes would
    # make git refuse the merge: back to HEAD's version; the install after the merge (a package.json change) follows the merged one
    if [ ${#WF_DIRTY_OK_GLOBS[@]} -gt 0 ] && ! git -C "$wt" merge-base --is-ancestor "$bref" HEAD; then
      mb=$(git -C "$wt" merge-base HEAD "$bref")
      both=$(git -C "$wt" diff --name-only --no-renames "$mb" "$bref" | LC_ALL=C sort |
        LC_ALL=C comm -12 <(git -C "$wt" diff --name-only --no-renames HEAD | LC_ALL=C sort) - |
        while IFS= read -r p; do ! wf_match "$p" "${WF_DIRTY_OK_GLOBS[@]}" || printf '%s\n' "$p"; done)
      if [ -n "$both" ]; then
        while IFS= read -r p; do git -C "$wt" checkout -q HEAD -- "$p"; done <<<"$both"
        echo "restored $(short_list <<<"$both") before the merge (allowed local change; the base changes it)"
      fi
    fi
    behind=0; git -C "$wt" merge-base --is-ancestor "$bref" HEAD || behind=1
    unpushed=0; [ "$(git -C "$wt" rev-parse HEAD)" = "$(git -C "$wt" rev-parse "origin/$head")" ] || unpushed=1
    if [ $behind = 1 ]; then
      echo "behind $bref: merging it in ($wt)"
      # tracked changes here can only be WF_DIRTY_OK_GLOBS files (the dirty-worktree refusal above): regen_conflict then
      # stays out, its reset on a failure would drop them
      premerge=$(git -C "$wt" rev-parse HEAD); dirty=$(git -C "$wt" status --porcelain --untracked-files=no); merged_clean=1
      if ! git -C "$wt" merge -q --no-edit "$bref" 2>"$gitdir/prep-merge.err"; then
        merged_clean=0; cat "$gitdir/prep-merge.err" >&2
        if git -C "$wt" rev-parse -q --verify MERGE_HEAD >/dev/null; then
          if ! regen_conflict "$wt" "$base" "$premerge" "$dirty"; then
            git -C "$wt" merge --abort
            die "merge conflict with $bref in $wt (merge aborted): route to a fix worker (spec.sh fix --extra: merge $bref, resolve, verify, push)"
          fi
        else
          # no merge started: git refused (mostly a local change the merge would overwrite, an allowed WF_DIRTY_OK_GLOBS file)
          why=$(grep -v '^[[:space:]]' "$gitdir/prep-merge.err" | head -1 | sed 's/:$//'); named=$(grep '^[[:space:]]' "$gitdir/prep-merge.err" | sed 's/^[[:space:]]*//' | short_list)
          rm -f "$gitdir/prep-merge.err"
          die "cannot merge $bref in $wt: git refused to start: $why${named:+: $named}: restore or remove the files it names (git -C $wt checkout HEAD -- <path>), then rerun prep (nothing merged or pushed)"
        fi
      fi
    fi
    rm -f "$gitdir/prep-merge.err"
    # #94: a base change that touched none of the PR's files skips the CI round: the merged tree is verified here as on
    # the push path, then the worktree goes back to the pushed head, nothing is pushed, and that head's CI decides
    # (GitHub merges it with the same base). Any condition missing: the push path, with the reason printed.
    skipci=""
    if [ $behind = 1 ]; then
      if [ "${WF_PREP_SKIP_DISJOINT:-1}" = 0 ]; then noskip="WF_PREP_SKIP_DISJOINT=0"
      elif [ $unpushed = 1 ]; then noskip="unpushed commits on the head"
      elif [ "$merged_clean" != 1 ]; then noskip="the merge needed a regen"
      elif skipci=$(skip_ci_check "$wt" "$premerge" "$bref"); then noskip=""
      else noskip=$skipci; skipci=""; fi
      [ -z "$noskip" ] || echo "no CI skip: $noskip"
    fi
    skip_reset() { git -C "$wt" reset -q --keep "$premerge" 2>/dev/null; } # back to the pushed head, allowed local changes kept
    # a skip candidate's stop (NOT READY, die) leaves the worktree on the pushed head, so the rerun can still skip
    skip_undo() { [ -z "$skipci" ] || skip_reset || echo "note: $wt could not go back to $(git -C "$wt" rev-parse --short "$premerge") (local changes in files the base changed): the local merge stays, the next prep pushes it"; }
    # a worktree with its own node_modules misses dependencies the merge brought in (verify: command not found)
    # (regen_conflict installed already: not again, but its install's tracked changes are checked the same way)
    # captured first: `git diff | grep -q` under pipefail reads as no match once grep exits before git is done (a diff
    # longer than the pipe buffer: SIGPIPE, 141), and the install was skipped (#93)
    merged_files=""; [ $behind = 0 ] || merged_files=$(git -C "$wt" diff --name-only "$premerge" HEAD)
    if [ $behind = 1 ] && wf_has wf_install && grep -qxE 'package(-lock)?\.json' <<<"$merged_files"; then
      [ -n "${regen_installed:-}" ] || (cd "$wt" && wf_run wf_install) || { skip_undo; die "dependency install failed in $wt (nothing pushed)"; }
      # an install that rewrites a committed file (a lockfile out of sync with package.json): verify would run on a tree
      # the push does not carry. A setup-made path the project allows (WF_DIRTY_OK_GLOBS) stays allowed.
      inst=$(dirty_paths "$wt" --tracked)
      if [ -n "$inst" ]; then
        skip_undo
        printf 'NOT READY #%s:\nwf_install changed tracked files in %s: %s: commit them, or name a setup-made path in WF_DIRTY_OK_GLOBS, then rerun prep (base merged locally, nothing pushed)\n' "$pr" "$wt" "$(short_list <<<"$inst")"
        exit 1
      fi
    fi
    # a CHANGELOG line the PR added under [Unreleased] that a base merge moved under a released version (#92)
    misplaced=$(changelog_misplaced "$wt" "$bref")
    if [ -n "$misplaced" ] && [ "$cl_released_ok" = 1 ]; then
      printf 'note: CHANGELOG.md: line(s) this PR adds to a released version (PR body: Changelog: released-edit):\n%s\n' "$misplaced"
    elif [ -n "$misplaced" ]; then
      printf 'NOT READY #%s:\nCHANGELOG.md: line(s) this PR adds sit under a released version, not under ## [Unreleased]:\n%s\nmove them under ## [Unreleased] in %s, commit, then rerun prep (nothing pushed); an addition to a released version on purpose: add the line-leading PR-body line `Changelog: released-edit`\n' "$pr" "$misplaced" "$wt"
      exit 1
    fi
    # the head GitHub merges must be the verified one: a lead's or fixer's own run may have been partial, so every head
    # prep has not verified itself is verified here (a rerun after a WAIT on the same SHA and the same tracked changes skips)
    now_sha=$(git -C "$wt" rev-parse HEAD)
    fp_before=$(tree_fp)
    # stat-changed tracked files, read from a copy of the index refreshed just now (tree_fp's status): a git command of the
    # verify itself refreshes the real index and would hide a file it rewrote and restored
    # (no copy: unknown, the verify is then not recorded)
    idxcopy=$(mktemp); idx_ok=1; { cp "$gitdir/index" "$idxcopy" 2>/dev/null && [ -s "$idxcopy" ]; } || idx_ok=0
    # WF_REGEN_GLOBS files are left out (#133): a gate that rebuilds committed output rewrites them with the same bytes on
    # every run; their content is still checked (dirty_paths after verify), and a rewrite-and-restore is what such a gate does
    touched() {
      [ $idx_ok = 1 ] || return 0
      GIT_INDEX_FILE=$idxcopy git -C "$wt" diff-files --name-only -z | while IFS= read -r -d '' p; do
        [ ${#WF_REGEN_GLOBS[@]} -gt 0 ] && wf_match "$p" "${WF_REGEN_GLOBS[@]}" && continue
        printf '%s\n' "$p"
      done | LC_ALL=C sort
    }
    touched_before=$(touched)
    # a rerun of a skip (same pushed head, same base, same merged tree and tracked changes) verified this tree before
    # (prep-skip: "<head> <base> <merged tree> <fingerprint>"; anything else, also no or a broken record: verify)
    if [ -n "$skipci" ]; then
      skiprec="$premerge $(git -C "$wt" rev-parse "$bref") $(git -C "$wt" rev-parse 'HEAD^{tree}') $fp_before"
      [ "$(cat "$gitdir/prep-skip" 2>/dev/null)" != "$skiprec" ] || skip=1
    fi
    if [ $skip = 1 ]; then
      echo "verified before by prep: $(git -C "$wt" rev-parse --short HEAD)"
    else
      # recorded only when verify and build left the tracked files as they found them, not even touched (a file rewritten
      # and restored was another tree while they ran; a WF_DIRTY_OK_GLOBS file the setup rewrote may stay dirty: the same
      # tree is then not verified again). A tracked file they changed is NOT READY: the pushed commit is not the tree that
      # passed. Untracked files they create (verify output, reports) are no dirt, now or on a later prep (prep-output).
      ut_pre=$(untracked "$wt")
      # prep's own output before this verify stays its own after it, whatever bytes the verify writes into it now
      own_pre=$(printf '%s\n' "$ut_pre" | while IFS= read -r p; do [ -z "$p" ] || ! own_output "$wt" "$gitdir/prep-output" "$p" || printf '%s\n' "$p"; done)
      # also after a failed verify or build: the reports it wrote are its own on the rerun
      record_own() {
        { untracked "$wt" | LC_ALL=C comm -13 <(printf '%s\n' "$ut_pre") -; [ -z "$own_pre" ] || printf '%s\n' "$own_pre"; } >"$gitdir/prep-output.new"
        own_output_write "$wt" "$gitdir/prep-output" "$gitdir/prep-output.new"; rm -f "$gitdir/prep-output.new"
      }
      (cd "$wt" && wf_run wf_verify) || { rm -f "$idxcopy"; record_own; skip_undo; die "verify failed on the head in $wt (nothing pushed)"; }
      if wf_has wf_build_needed && (cd "$wt" && wf_build_needed "$bref"); then
        (cd "$wt" && wf_run wf_build) || { rm -f "$idxcopy"; record_own; skip_undo; die "build failed on the head in $wt (nothing pushed)"; }
      fi
      touched_after=$(touched); rm -f "$idxcopy"
      record_own
      dirt=$(dirty_paths "$wt" --tracked)
      if [ -n "$dirt" ]; then
        skip_undo
        # only generated files (WF_REGEN_GLOBS) changed: the committed output is stale; the project's wf_regen remakes it (#133)
        stale=0
        if [ ${#WF_REGEN_GLOBS[@]} -gt 0 ] && wf_has wf_regen; then
          stale=1; while IFS= read -r p; do wf_match "$p" "${WF_REGEN_GLOBS[@]}" || stale=0; done <<<"$dirt"
        fi
        if [ $stale = 1 ]; then
          printf 'NOT READY #%s:\nverify or build changed generated files (WF_REGEN_GLOBS) in %s: %s: the committed output is stale; run wf_regen there, commit and push, then rerun prep (nothing pushed)\n' "$pr" "$wt" "$(short_list <<<"$dirt")"
        else
          printf 'NOT READY #%s:\nverify or build changed tracked files in %s: %s: the head is not the tree that passed; commit or discard them, then rerun prep (nothing pushed)\n' "$pr" "$wt" "$(short_list <<<"$dirt")"
        fi
        exit 1
      fi
      if [ $idx_ok = 1 ] && [ "$(tree_fp)" = "$fp_before" ] && [ "$touched_after" = "$touched_before" ]; then
        # a skip's merged head is reset away: its record is prep-skip, the pushed head's prep-verified stays
        if [ -n "$skipci" ]; then echo "$skiprec" >"$gitdir/prep-skip"; else echo "$now_sha $fp_before" >"$gitdir/prep-verified"; fi
      elif [ $idx_ok = 0 ]; then echo "note: the index of $wt could not be copied: this verify is not recorded, the next prep verifies again"
      else echo "note: verify or build touched tracked files in $wt: this verify is not recorded, the next prep verifies again"; fi
    fi
    rm -f "$idxcopy"
    # optional profile check on every prep, also when nothing is pushed (a lead's or fixer's own run can be scoped, e.g.
    # vitest --changed); on the merged tree, before the push or the skip's reset
    if wf_has wf_prep_check; then (cd "$wt" && wf_run wf_prep_check "$bref") || { skip_undo; die "wf_prep_check failed in $wt (nothing merged): route to a fix worker"; }; fi
    if [ -n "$skipci" ]; then
      if skip_reset; then
        echo "skip CI round: $bref touched none of the PR's files ($skipci): merged tree verified locally, not pushed; GitHub merges head $(git -C "$wt" rev-parse --short=7 HEAD), whose CI decides"
      else
        echo "no CI skip: reset to $(git -C "$wt" rev-parse --short "$premerge") failed (a local change in a file the base changed): pushing the verified merged head"; skipci=""
      fi
    fi
    if [ -n "$skipci" ]; then :
    elif [ $behind = 1 ] || [ $unpushed = 1 ]; then
      # what the pushed head's CI must show (#89: facts from GitHub, no workflow YAML is read): the checks of other apps
      # than Actions by name (prep-expect), and every workflow file that ran on the old head and still exists in HEAD or
      # the base by its run (prep-expect-wf). A run covers its jobs, also renamed ones and matrix legs.
      if rows=$(check_rows "$pr"); then pre_state=known; pre=$(other_names <<<"$rows"); else pre_state=unknown; pre=""; fi
      old_sha=$(git -C "$wt" rev-parse "origin/$head")
      if old_runs=$(runs_of "$old_sha"); then
        pre_wf=$(cut -f1 <<<"$old_runs" | while IFS= read -r f; do
          [ -n "$f" ] || continue
          { git -C "$wt" cat-file -e "HEAD:$f" || git -C "$wt" cat-file -e "$bref:$f"; } 2>/dev/null && printf '%s\n' "$f"
        done | sort -u)
      else
        pre_wf=""; echo "note: the workflow runs of the old head $(git -C "$wt" rev-parse --short "$old_sha") could not be read: no workflow is expected by name"
      fi
      git -C "$wt" push -q origin "HEAD:$head" || die "push failed in $wt"
      # remembered for a rerun after a WAIT: "<sha> <epoch> <known|unknown>", then the old head's check names of other
      # apps, one per line; prep-expect-wf: "<sha>", then the workflow paths
      { printf '%s %s %s\n' "$now_sha" "$(date +%s)" "$pre_state"; [ -z "$pre" ] || printf '%s\n' "$pre"; } >"$gitdir/prep-expect"
      { printf '%s\n' "$now_sha"; [ -z "$pre_wf" ] || printf '%s\n' "$pre_wf"; } >"$gitdir/prep-expect-wf"
    else
      echo "up to date with $bref, nothing to push"
    fi
    # CI gate of the head prep leaves (#199): ci_gate decides once; prep polls it for up to MERGE_PR_CI_WAIT seconds
    # (default 1200; 0 = the first WAIT reason exits at once) every MERGE_PR_CI_POLL_SECS (default 30), so one prep call
    # per PR ends ready, NOT READY or, when the budget is spent, WAIT. Each poll runs the whole gate again on the same head.
    mine=$(git -C "$wt" rev-parse HEAD); head_seen=0
    # ci_gate: 0 = pass; NOT READY exits 1 itself; 2 = wait, gate_msg holds the WAIT line, gate_final=1 ends the wait at
    # once, gate_die=1 ends it as die (an unreadable check list stays a hard stop, as before the wait)
    ci_gate() {
      gate_msg=""; gate_final=0; gate_die=0
      local h i=0 rows cur missing runs open_runs ci ss since es exp_state ev
      # gh pr checks reads the PR's head: until GitHub reports this commit as the head it shows the old head's checks
      # (also on a rerun after a WAIT, hence not only after a push). Once it was the head, another head is a push by
      # someone else: its checks are never read as this head's
      until h=$(gh pr view "$pr" --json headRefOid -q .headRefOid 2>/dev/null) && [ "$h" = "$mine" ]; do
        if [ $head_seen = 1 ] && [ -n "$h" ]; then
          gate_msg=$(printf 'WAIT #%s: the PR head moved to %s during the wait (rerun prep)' "$pr" "$(printf '%s' "$h" | cut -c1-7)"); gate_final=1; return 2
        fi
        i=$((i + 1))
        if [ $i -ge "${MERGE_PR_HEAD_POLLS:-15}" ]; then
          gate_msg=$(printf 'WAIT #%s: GitHub has not reported the pushed head yet (rerun prep)' "$pr"); return 2
        fi
        sleep "${MERGE_PR_POLL_SECS:-2}"
      done
      head_seen=1
      # a fresh head whose CI has not registered yet shows no or only some checks, which reads as a pass. For 10 minutes
      # after prep first saw this commit as the PR head (prep-seen; after prep's own push that is the push) it is a WAIT
      # (a rerun included) while a check of another app the old head had is missing (by name) or a workflow that ran on the
      # old head has no run yet (both known only after prep's own push), or while no check is reported although a workflow
      # runs on this PR (pr_trigger). A time that is no epoch (missing, not digits,
      # 13+ digits, in the future) restarts the window. After the window a
      # deliberately removed check passes; not with WF_NO_WAIT_CI=1, which waits for no CI.
      if ! { read -r ss since <"$gitdir/prep-seen" && [ "$ss" = "$mine" ] && case "${since:-}" in '' | *[!0-9]* | ?????????????*) false ;; esac; } 2>/dev/null; then
        since=$(date +%s); echo "$mine $since" >"$gitdir/prep-seen"
      elif [ "$since" -gt "$(date +%s)" ]; then # a time in the future (clock skew, a hand edit) would never end the window
        since=$(date +%s); echo "$mine $since" >"$gitdir/prep-seen"
      fi
      if [ "${WF_NO_WAIT_CI:-0}" != 1 ]; then
        exp_state=""
        { read -r es _ exp_state <"$gitdir/prep-expect"; } 2>/dev/null && [ "$es" = "$mine" ] || exp_state=""
        if [ $(($(date +%s) - since)) -lt 600 ]; then
          rows=$(check_rows "$pr") || { gate_msg=$(printf 'WAIT #%s: cannot read the checks of the head yet (rerun prep)' "$pr"); return 2; }
          cur=$(cut -f2- <<<"$rows" | { grep . || :; })
          if [ "$exp_state" = known ]; then
            missing=$(tail -n +2 "$gitdir/prep-expect" | grep -vxF -f <(other_names <<<"$rows"; echo) | tr '\n' ',' | sed 's/,$//; s/,/, /g')
            [ -z "$missing" ] || { gate_msg=$(printf 'WAIT #%s: CI has not registered %s on the pushed head yet (rerun prep)' "$pr" "$missing"); return 2; }
          fi
          if [ "$(head -1 "$gitdir/prep-expect-wf" 2>/dev/null)" = "$mine" ] && [ -n "$(tail -n +2 "$gitdir/prep-expect-wf")" ]; then
            runs=$(runs_of "$mine") || { gate_msg=$(printf 'WAIT #%s: cannot read the workflow runs of the head yet (rerun prep)' "$pr"); return 2; }
            missing=$(tail -n +2 "$gitdir/prep-expect-wf" | grep -vxF -f <(cut -f1 <<<"$runs"; echo) | tr '\n' ',' | sed 's/,$//; s/,/, /g')
            [ -z "$missing" ] || { gate_msg=$(printf 'WAIT #%s: CI has not started %s on the pushed head yet (rerun prep)' "$pr" "$missing"); return 2; }
          fi
          if [ -z "$cur" ] && ev=$(pr_trigger "$wt" "$bref"); then
            gate_msg=$(printf 'WAIT #%s: no check registered on head %s yet although a workflow runs on %s (rerun prep)' "$pr" "$(git -C "$wt" rev-parse --short HEAD)" "$ev"); return 2
          fi
        fi
      fi
      ci=$(ci_state "$pr") || { gate_msg="cannot read CI checks of PR #$pr after the push"; gate_die=1; return 2; }
      case "$ci" in
        invalid:*) printf 'NOT READY #%s:\nWF_REQUIRED_CHECKS names `%s`, which no check of this PR reports, but its parts are reported checks: the names are comma-separated (e.g. `%s`); fix .claude/issue-workflow.sh\n' "$pr" "${ci#invalid: }" "$(printf '%s' "${ci#invalid: }" | sed 's/  */,/g')"; exit 1 ;;
        fail:*) runnerless_gate "$pr" "${ci#fail:}"; return 2 ;; # NOT READY exits itself; a runner-less cancel waits (#207)
        pending:*) if [ "${WF_NO_WAIT_CI:-0}" = 1 ]; then printf 'note: CI pending:%s, not waited for (WF_NO_WAIT_CI=1)\n' "${ci#pending:}"
                   else gate_msg=$(printf 'WAIT #%s: CI pending:%s (rerun prep when it is done)' "$pr" "${ci#pending:}"); return 2; fi ;;
      esac
      # a run that is not completed has jobs still to come (a `needs` job, matrix legs not registered yet): its checks so far
      # pass, the run does not (#89). WF_REQUIRED_CHECKS names the checks that decide instead.
      if [ "${WF_NO_WAIT_CI:-0}" != 1 ] && [ -z "${WF_REQUIRED_CHECKS:-}" ]; then
        runs=$(runs_of "$mine") || { gate_msg=$(printf 'WAIT #%s: cannot read the workflow runs of the head (rerun prep)' "$pr"); return 2; }
        open_runs=$(awk -F'\t' '$2 != "completed" && ($1 != "" || $3 != "") { print ($3 == "" ? $1 : $3) " (" ($2 == "" ? "unknown" : $2) ")" }' <<<"$runs" | sort -u | short_list)
        [ -z "$open_runs" ] || { gate_msg=$(printf 'WAIT #%s: CI pending: workflow %s (rerun prep when it is done)' "$pr" "$open_runs"); return 2; }
      fi
      # the checks read above were the PR head's: still this head after the read, or they may be another's (#199)
      h=$(gh pr view "$pr" --json headRefOid -q .headRefOid 2>/dev/null) || h=""
      if [ "$h" != "$mine" ]; then
        if [ -n "$h" ]; then gate_msg=$(printf 'WAIT #%s: the PR head moved to %s during the wait (rerun prep)' "$pr" "$(printf '%s' "$h" | cut -c1-7)"); gate_final=1
        else gate_msg=$(printf 'WAIT #%s: cannot read the PR head after its checks (rerun prep)' "$pr"); fi
        return 2
      fi
      return 0
    }
    budget=${MERGE_PR_CI_WAIT:-1200}; poll=${MERGE_PR_CI_POLL_SECS:-30}
    case "$budget" in '' | *[!0-9]* | ??????*) echo "note: MERGE_PR_CI_WAIT='$budget' is no number of seconds: 1200"; budget=1200 ;; esac
    case "$poll" in '' | *[!0-9]* | ?????*) echo "note: MERGE_PR_CI_POLL_SECS='$poll' is no number of seconds: 30"; poll=30 ;; esac
    [ "${WF_NO_WAIT_CI:-0}" != 1 ] || budget=0 # waits for no CI, also not here
    wstart=$(date +%s); last=""
    while :; do
      grc=0; ci_gate || grc=$?
      [ $grc = 0 ] && break
      waited=$(($(date +%s) - wstart))
      if [ $gate_final = 1 ] || [ $waited -ge "$budget" ]; then
        [ $gate_die = 0 ] || die "$gate_msg"
        if [ "$budget" -gt 0 ]; then printf '%s (prep waited %s min %s s)\n' "$gate_msg" $((waited / 60)) $((waited % 60))
        else printf '%s\n' "$gate_msg"; fi
        exit 2
      fi
      reason=${gate_msg#WAIT #"$pr": }
      if [ "$reason" != "$last" ]; then
        printf 'waiting up to %s min for CI on %s: %s\n' $(((budget + 59) / 60)) "$(git -C "$wt" rev-parse --short HEAD)" "$reason"; last=$reason
      fi
      nap=$((budget - waited)); [ "$nap" -le "$poll" ] || nap=$poll
      sleep "$nap"
    done
    # the merge guard.sh accepts from this session (#236): outside the PR's repo its pre-merge hook does not fire, so the
    # gate step first; a repo prep cannot name (no GitHub remote) is one guard.sh lets through as well
    if [ -z "$prslug" ] || wf_session_in_repo "$prslug"; then echo "ready: gh pr merge $pr --merge"
    else echo "ready: merge-pr.sh gate $pr -R $prslug -C $(wf_main_root) (this session is outside $prslug, so its pre-merge hook does not fire on the merge: run the gate as an awaited background command), then merge with the exact line it prints"; fi ;;
  after)
    pr=${1:?usage: after <pr> "<summary>"}; summary=${2:?usage: after <pr> "<summary>"}
    info=$(gh pr view "$pr" --json state,headRefOid,baseRefName) || die "gh pr view $pr failed"
    [ "$(jq -r .state <<<"$info")" = MERGED ] || die "PR #$pr is not merged"
    sha=$(jq -r .headRefOid <<<"$info"); base=$(jq -r '.baseRefName // empty' <<<"$info")
    # the merge-gate record (#233) ends with the merge; a missing one is fine
    if gslug=${GH_REPO:-$(repo_slug . 2>/dev/null)} && [ -n "$gslug" ]; then rm -f "$(wf_gate_record "$gslug" "$pr")"; fi
    if [ -n "$WF_CHECKS_TSV" ] && [ -f "$WF_CHECKS_TSV" ]; then
      row=$(grep -F "$sha" "$WF_CHECKS_TSV" | tail -1)
      echo "gate: ${row:-no row for $sha (a stamped pass writes none)}"
    fi
    main=$(wf_main_root); [ -n "$main" ] || die "cannot find the main checkout"
    origcwd=$CALLER_PWD
    cd "$main" || die "cd $main failed"
    wf_load # the main checkout's config, not a worktree's copy
    rc=0
    # the coordinator's own directory: a project cleanup hook must keep it (config template: WF_KEEP_CWD)
    WF_KEEP_CWD=$(cd "$origcwd" 2>/dev/null && pwd -P) || WF_KEEP_CWD=$origcwd; export WF_KEEP_CWD
    # the project's hook owns the main checkout's update; without one, after fast-forwards it itself (#134)
    if wf_has wf_after_merge; then wf_run wf_after_merge || { rc=1; echo "WARN: wf_after_merge failed in $main"; }
    else main_ff "$base" || rc=1; fi
    wf_run wf_deploy_check || rc=1
    bodyf=$(mktemp); gh pr view "$pr" --json body -q .body >"$bodyf" || die "gh pr view $pr failed"
    for n in $(issues_of "$bodyf" || true); do
      "$DIR/decide.sh" note "$n" "$summary" && echo "summary posted on #$n"
      # GitHub sometimes leaves a `Closes` issue open after the merge
      if [ "$(gh issue view "$n" --json state -q .state 2>/dev/null)" = OPEN ]; then
        gh issue close "$n" --reason completed >/dev/null 2>&1 && echo "closed #$n (GitHub left it open after merging #$pr)" \
          || { rc=1; echo "WARN: #$n is still open after merging #$pr"; }
      fi
      "$DIR/decide.sh" log --rm "$n" # the coordination log ends with the issue
    done
    rm -f "$bodyf"
    "$DIR/sweep.sh" --pr "$pr" --cwd "$origcwd" || echo "WARN: sweep did not finish cleanly (see above); after is not affected"
    [ -d "$origcwd" ] || { echo "WARN: your working directory $origcwd was removed during after: cd $main before the next command"; }
    exit $rc ;;
  sweep)
    for a in "$@"; do [ "$a" = --dry-run ] || die "sweep [--dry-run]"; done
    exec "$DIR/sweep.sh" "$@" ;;
  *) sed -n '2,/^# Project facts/p' "$0" | sed 's/^# \{0,1\}//'; [ -z "$cmd" ] || exit 64 ;;
esac
