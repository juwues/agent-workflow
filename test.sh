#!/usr/bin/env bash
# Run every test suite of this repo: bin/test-*.sh, skills/*/test-*.sh and .claude/test-*.sh. The one list of suites: CI
# (.github/workflows/test.yml) and the merge gate (wf_verify in .claude/issue-workflow.sh) both call this.
#
#   bash test.sh               run all suites, then one summary naming the failed ones
#   bash test.sh --fail-fast   stop once a suite fails: the running ones are stopped, the rest never start
#
# Each suite runs with the `bash` on PATH from the repo root; a failed suite shows the last 20 lines of its output
# (TEST_TAIL=<n> for more: CI sets it). Each line carries the suite's seconds, in suite order. The suites run in
# parallel, each in its own temp dir: TEST_JOBS=<n> at once, default half the CPUs, at most 6 (CI sets 3); TEST_JOBS=1
# runs them one after another (#225: 15 min serial, under 4 min with 6).
# Exit: 0 all passed, 1 a suite failed (or none found), 64 usage.
set -u
fail_fast=0
for a in "$@"; do
  case "$a" in
    --fail-fast) fail_fast=1 ;;
    -h | --help) sed -n "2,12p" "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "test.sh: unknown argument: $a" >&2; exit 64 ;;
  esac
done
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

# Internal: one suite, its output and seconds in $OUT/<n>.out and .rc / .sec.
if [ "${TEST_ONE:-}" ]; then
  s=$SECONDS; one=$TEST_ONE; out=$TEST_OUT
  unset TEST_ONE TEST_OUT TEST_JOBS  # a suite that runs test.sh itself (a fixture) must not inherit the worker mode
  bash "$one" >"$out.out" 2>&1; echo $? >"$out.rc"
  echo $((SECONDS - s)) >"$out.sec.tmp"; mv "$out.sec.tmp" "$out.sec"
  exit 0
fi

R=$(mktemp -d) || exit 1; trap 'rm -rf "$R"' EXIT
# No suite touches the real prototype-server registry (~/.claude/proto-serve), whichever one forgets its own isolation:
# every suite inherits a temp WF_PROTO_DIR (a suite's own export still wins) and WF_TEST_RUN, which makes proto-serve.sh
# refuse the real registry when a suite unsets WF_PROTO_DIR (#184).
export WF_PROTO_DIR="$R/proto-serve" WF_TEST_RUN=1
# merge-pr.sh prep exports the PR repo (WF_REPO, GH_REPO) into this run: no suite may read it, so none has to unset it.
# No suite reads or writes the real merge-gate records, nor sees a session's project dir (guard.sh's gate check, #233).
unset WF_REPO GH_REPO CLAUDE_PROJECT_DIR
export WF_GATE_DIR="$R/merge-gate"
suites=""
for f in bin/test-*.sh skills/*/test-*.sh .claude/test-*.sh; do
  [ -f "$f" ] && suites="$suites $f"
done
cpus=$(getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null)
case "$cpus" in '' | *[!0-9]*) cpus=2 ;; esac
jobs=$((cpus / 2)); [ "$jobs" -le 6 ] || jobs=6
jobs=${TEST_JOBS:-$jobs}
case "$jobs" in '' | *[!0-9]* | 0) jobs=1 ;; esac

n=0; failed=""; xpid=""; stopped=""
if [ "$jobs" -gt 1 ]; then  # workers in the background; the loop below prints each suite as soon as it and its predecessors are done
  i=0
  for f in $suites; do i=$((i + 1)); printf '%s %s\n' "$i" "$f"; done >"$R/list"
  TEST_REPO=$PWD xargs -P "$jobs" -L 1 sh -c 'TEST_OUT="$0/$1" TEST_ONE="$2" exec bash "$TEST_REPO/test.sh"' "$R" <"$R/list" >/dev/null &
  xpid=$!
  # background jobs of a non-interactive shell ignore SIGINT: stop xargs and every suite below it by hand
  tree() { echo "$1"; for c in $(pgrep -P "$1" 2>/dev/null); do tree "$c"; done; }
  trap 'kill $(tree "$xpid") 2>/dev/null; rm -rf "$R"; exit 130' INT TERM
fi
# --fail-fast with workers: a later suite that already failed while the loop waits on an earlier one stops the run
failed_later() {
  local sec k
  for sec in "$R"/*.sec; do
    [ -f "$sec" ] || continue
    k=${sec##*/}; k=${k%.sec}
    [ "$k" -gt "$n" ] && [ "$(cat "$R/$k.rc")" != 0 ] && return 0
  done
  return 1
}
for f in $suites; do
  n=$((n + 1))
  if [ "$jobs" -gt 1 ]; then
    # a hung suite names itself: one line per 2 minutes while the loop waits on it (a cancelled CI runner leaves no other log)
    w=0
    while [ ! -f "$R/$n.sec" ] && kill -0 "$xpid" 2>/dev/null; do
      if [ "$fail_fast" = 1 ] && failed_later; then stopped=$n; break; fi
      sleep 1; w=$((w + 1)); [ $((w % 120)) -ne 0 ] || echo "wait  $f (${w}s)"
    done
    [ -z "$stopped" ] || break
    if [ -f "$R/$n.sec" ]; then
      out=$(cat "$R/$n.out"); rc=$(cat "$R/$n.rc"); sec=$(cat "$R/$n.sec")
    else out="test.sh: the worker for this suite did not run (TEST_JOBS=$jobs)"; rc=1; sec=0; fi
  else
    s=$SECONDS; out=$(bash "$f" 2>&1); rc=$?; sec=$((SECONDS - s))
  fi
  if [ "$rc" = 0 ]; then
    echo "ok    $f (${sec}s)"
  else
    echo "FAIL  $f (${sec}s)"; printf '%s\n' "$out" | tail -n "${TEST_TAIL:-20}" | sed 's/^/      /'
    failed="$failed $f"
    [ "$fail_fast" = 0 ] || { stopped=$((n + 1)); break; }
  fi
done
if [ -n "$stopped" ] && [ -n "$xpid" ]; then
  # --fail-fast: stop the suites still running, then show every later suite that finished and failed (in suite order)
  done_before=" $(cd "$R" && ls -- *.sec 2>/dev/null | sed 's/\.sec$//' | tr '\n' ' ')"  # a suite the kill ends is no failure
  kill $(tree "$xpid") 2>/dev/null; wait "$xpid" 2>/dev/null
  while read -r k f; do
    [ "$k" -ge "$stopped" ] && case "$done_before" in *" $k "*) true ;; *) false ;; esac && [ "$(cat "$R/$k.rc")" != 0 ] || continue
    echo "FAIL  $f ($(cat "$R/$k.sec")s)"; tail -n "${TEST_TAIL:-20}" "$R/$k.out" | sed 's/^/      /'
    failed="$failed $f"; n=$k
  done <"$R/list"
fi

[ "$n" -gt 0 ] || { echo "test.sh: no suites found"; exit 1; }
if [ -z "$failed" ]; then echo "test.sh: $n/$n suites passed"; exit 0; fi
set -- $failed
echo "test.sh: $# of $n suites failed:$failed"
exit 1
