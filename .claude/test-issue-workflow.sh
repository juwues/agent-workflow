#!/usr/bin/env bash
# Tests for .claude/issue-workflow.sh (wf_verify, wf_after_merge, WF_RISK_GLOBS) in throwaway repos; install.sh is stubbed.
# Run: bash .claude/test-issue-workflow.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
LIB="$DIR/../bin/lib.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export WF_GLOBAL_SETTINGS="$T/no-global-settings.sh" # never the real ~/.claude settings
fail=0; n=0
eq() { n=$((n + 1)); [ "$2" = "$3" ] || { fail=$((fail + 1)); echo "FAIL [$1] want '$3' got '$2'"; }; }
q() { git -c user.email=t@t -c user.name=t -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }

# Load the config the way the scripts do (globbing off, defaults first), from a repo that carries a copy of it.
load() { # load <repo>
  mkdir -p "$1/.claude"; cp "$DIR/issue-workflow.sh" "$1/.claude/issue-workflow.sh"
  # shellcheck disable=SC1090
  (cd "$1" && . "$LIB" && wf_load && declare -p WF_RISK_GLOBS >/dev/null)
}

# Risk globs route the live hooks to a reviewer and a plain skill doc to the lead.
R="$T/risk"; mkdir -p "$R"; git -C "$R" init -q; load "$R" || exit 1
for f in bin/guard.sh bin/worker-done-stop.sh global/CLAUDE.md install.sh; do
  printf '%s\n' "$f" >"$T/files"
  eq "risk $f" "$(cd "$R" && bash "$DIR/../bin/merge-pr.sh" route --files "$T/files" | awk '{print $1}')" "reviewer:"
done
printf 'skills/aw-build/SKILL.md\nREADME.md\n' >"$T/files"
eq "no risk" "$(cd "$R" && bash "$DIR/../bin/merge-pr.sh" route --files "$T/files" | awk '{print $1}')" "lead:"

# wf_verify: passes when all suites pass, names the failing one and stops there.
# wf_verify calls the repo's test.sh (the one list of suites), so the throwaway repo carries a copy of it too.
V="$T/verify"; mkdir -p "$V/skills/a" "$V/skills/b" "$V/skills/c"; git -C "$V" init -q; load "$V"
cp "$DIR/../test.sh" "$V/test.sh"
printf 'echo ok-a\n' >"$V/skills/a/test-a.sh"
# test-c finishes late: under the default parallel run, a --fail-fast stop must end it before it writes
printf 'sleep 2; echo ran-c >>"$0.ran"\n' >"$V/skills/c/test-c.sh"
run_verify() { (cd "$V" && . .claude/issue-workflow.sh && wf_verify 2>&1); }
out=$(run_verify); eq "verify passes quietly" "$?:$out" "0:"
rm -f "$V/skills/c/test-c.sh.ran"
printf 'echo boom; exit 3\n' >"$V/skills/b/test-b.sh"
out=$(run_verify); rc=$?
eq "verify fails" "$rc" 1
eq "verify names the suite" "$(printf '%s' "$out" | sed -n '1,2p' | sed 's/ ([0-9]*s)$//' | tr '\n' '|')" "verify failed:|FAIL  skills/b/test-b.sh|"
eq "verify hides the passed suites" "$(printf '%s' "$out" | grep -c 'test-a.sh')" 0
eq "verify shows its output" "$(printf '%s' "$out" | grep -c boom)" 1
eq "verify stops at the first failure" "$([ -f "$V/skills/c/test-c.sh.ran" ] && echo ran || echo not-run)" "not-run"

# test.sh: runs every suite (skills/*/ and .claude/), one summary with the failed names, exit 1; --fail-fast stops early.
printf 'echo boom2; exit 1\n' >"$V/.claude/test-d.sh"
out=$(cd "$T" && bash "$V/test.sh" 2>&1); rc=$?
eq "test.sh: exit 1 on a failure" "$rc" 1
eq "test.sh: runs past a failure" "$([ -f "$V/skills/c/test-c.sh.ran" ] && echo ran || echo not-run)" "ran"
eq "test.sh: one line per suite" "$(printf '%s\n' "$out" | grep -E '^(ok   |FAIL ) ' | sed 's/ ([0-9]*s)$//' | tr -s ' ' | tr '\n' '|')" "ok skills/a/test-a.sh|FAIL skills/b/test-b.sh|ok skills/c/test-c.sh|FAIL .claude/test-d.sh|"
eq "test.sh: summary names the failed suites" "$(printf '%s\n' "$out" | tail -1)" "test.sh: 2 of 4 suites failed: skills/b/test-b.sh .claude/test-d.sh"
# TEST_JOBS: the same lines in the same order, the same summary, also when a suite fails
out=$(cd "$T" && TEST_JOBS=3 bash "$V/test.sh" 2>&1); rc=$?
eq "test.sh TEST_JOBS: lines in suite order" "$(printf '%s\n' "$out" | grep -E '^(ok   |FAIL ) ' | sed 's/ ([0-9]*s)$//' | tr -s ' ' | tr '\n' '|')" "ok skills/a/test-a.sh|FAIL skills/b/test-b.sh|ok skills/c/test-c.sh|FAIL .claude/test-d.sh|"
eq "test.sh TEST_JOBS: exit and summary" "$rc:$(printf '%s\n' "$out" | tail -1)" "1:test.sh: 2 of 4 suites failed: skills/b/test-b.sh .claude/test-d.sh"
# an interrupted TEST_JOBS run stops its running suites (they must not finish and write on as orphans)
for s in a b c; do printf 'sleep 3; touch "$0.late"\n' >"$V/skills/$s/test-$s.sh"; done
TEST_JOBS=3 bash "$V/test.sh" >/dev/null 2>&1 &
tjpid=$!
sleep 1.5; kill -TERM "$tjpid" 2>/dev/null; wait "$tjpid" 2>/dev/null; sleep 3.5
eq "test.sh TEST_JOBS: an interrupt stops the running suites" "$(ls "$V"/skills/*/*.late 2>/dev/null | wc -l | tr -d ' ')" 0
printf 'echo ok-a\n' >"$V/skills/a/test-a.sh"; printf 'echo boom; exit 3\n' >"$V/skills/b/test-b.sh"; printf 'echo ran-c >>"$0.ran"\n' >"$V/skills/c/test-c.sh"
rm -f "$V/skills/c/test-c.sh.ran"
out=$(TEST_JOBS=1 bash "$V/test.sh" --fail-fast 2>&1); rc=$?
eq "test.sh --fail-fast (TEST_JOBS=1): stops at the first failure" "$rc:$([ -f "$V/skills/c/test-c.sh.ran" ] && echo ran || echo not-run)" "1:not-run"
# #225: parallel --fail-fast stops as soon as any suite fails, also a later one while an earlier one still runs: the
# running suites are ended (no .late), the failed one is shown with its output, the run does not wait for the slow ones
rm -f "$V/.claude/test-d.sh"; for s in a c; do printf 'sleep 3; touch "$0.late"\n' >"$V/skills/$s/test-$s.sh"; done
s0=$SECONDS; out=$(TEST_JOBS=3 bash "$V/test.sh" --fail-fast 2>&1); rc=$?; took=$((SECONDS - s0)); sleep 3.5
eq "test.sh --fail-fast (TEST_JOBS=3): a later failure stops the run" "$rc:$(printf '%s\n' "$out" | grep -E '^(ok   |FAIL ) ' | sed 's/ ([0-9]*s)$//' | tr -s ' ' | tr '\n' '|')$(printf '%s' "$out" | grep -c boom)" "1:FAIL skills/b/test-b.sh|1"
eq "test.sh --fail-fast (TEST_JOBS=3): the running suites are ended, not waited for" "$(ls "$V"/skills/*/*.late 2>/dev/null | wc -l | tr -d ' '):$([ "$took" -lt 3 ] && echo fast || echo "waited ${took}s")" "0:fast"
eq "test.sh --fail-fast (TEST_JOBS=3): summary" "$(printf '%s\n' "$out" | tail -1)" "test.sh: 1 of 2 suites failed: skills/b/test-b.sh"
# the default runs suites in parallel (half the CPUs, at most 6): test-a passes only while test-c runs beside it
cpus=$(getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null)
if [ "${cpus:-0}" -ge 4 ] 2>/dev/null; then
  rm -f "$V/skills/b/test-b.sh" "$V"/skills/*/*.late "$V/skills/c/test-c.sh.up"
  printf 'i=0; while [ ! -f "${0%%/a/test-a.sh}/c/test-c.sh.up" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done; [ -f "${0%%/a/test-a.sh}/c/test-c.sh.up" ]\n' >"$V/skills/a/test-a.sh"
  printf 'touch "$0.up"; sleep 1\n' >"$V/skills/c/test-c.sh"
  out=$(cd "$T" && env -u TEST_JOBS bash "$V/test.sh" 2>&1); rc=$?
  eq "test.sh: the default runs suites in parallel ($cpus CPUs)" "$rc:$(printf '%s\n' "$out" | tail -1)" "0:test.sh: 2/2 suites passed"
  rm -f "$V/skills/c/test-c.sh.up"
fi
printf 'echo ok-a\n' >"$V/skills/a/test-a.sh"; printf 'echo boom; exit 3\n' >"$V/skills/b/test-b.sh"; printf 'echo ran-c >>"$0.ran"\n' >"$V/skills/c/test-c.sh"
rm -f "$V/skills/b/test-b.sh" "$V/.claude/test-d.sh"
out=$(bash "$V/test.sh" 2>&1); rc=$?
eq "test.sh: all green" "$rc:$(printf '%s\n' "$out" | tail -1)" "0:test.sh: 2/2 suites passed"
bash "$V/test.sh" --frob >/dev/null 2>&1; eq "test.sh: unknown argument exits 64" "$?" 64

# #184: every suite runs with a temp WF_PROTO_DIR of the run (an outer one is replaced) and WF_TEST_RUN; a suite that
# reserves a preview port without any setup of its own never reaches the real registry under HOME.
mkdir -p "$T/ps-home"
printf '%s\n' 'echo "$WF_PROTO_DIR|$WF_TEST_RUN" >>"$0.env"' 'bash "$PS_BIN" port 3 >"$0.port" 2>&1' >"$V/skills/a/test-a.sh"
printf '%s\n' 'echo "$WF_PROTO_DIR|$WF_TEST_RUN" >>"$0.env"' >"$V/skills/c/test-c.sh"
for jobs in 1 3; do
  rm -f "$V"/skills/*/*.env "$V"/skills/*/*.port
  (cd "$T" && HOME="$T/ps-home" PS_BIN="$DIR/../bin/proto-serve.sh" WF_PROTO_DIR="$T/outer-registry" TEST_JOBS=$jobs bash "$V/test.sh" >/dev/null 2>&1)
  envs=$(cat "$V"/skills/a/test-a.sh.env "$V"/skills/c/test-c.sh.env 2>/dev/null | tr '\n' ' ')
  eq "test.sh (jobs $jobs): both suites ran with WF_TEST_RUN=1 and a proto dir" "$(printf '%s' "$envs" | grep -o '/proto-serve|1 ' | wc -l | tr -d ' ')" 2
  eq "test.sh (jobs $jobs): the suites share the run's proto dir, not the outer one" "$(printf '%s\n' $envs | sort -u | wc -l | tr -d ' '):$(printf '%s' "$envs" | grep -c outer-registry)" "1:0"
  eq "test.sh (jobs $jobs): the run's proto dir is removed" "$([ -n "${envs%%|*}" ] && [ ! -d "${envs%%|*}" ] && echo gone || echo kept-or-unknown)" gone
  eq "test.sh (jobs $jobs): a suite's port reservation stays out of HOME" "$([ -e "$T/ps-home/.claude" ] && echo leaked || echo clean)" clean
  eq "test.sh (jobs $jobs): the reservation worked" "$(grep -Ec '^311[1-9]$' "$V/skills/a/test-a.sh.port")" 1
done

# wf_after_merge: bare origin, main checkout, a second clone that pushes.
O="$T/origin.git"; M="$T/main"; P="$T/pusher"
git init -q --bare "$O"; git clone -q "$O" "$M" 2>/dev/null; git clone -q "$O" "$P" 2>/dev/null
(cd "$M" && q checkout -q -b main && mkdir -p skills/one && echo 1 >skills/one/f && echo i >install.sh && q add -A && q commit -qm init && q push -q origin main 2>/dev/null)
(cd "$P" && q fetch -q && q checkout -q main 2>/dev/null)
load "$M" || exit 1; (cd "$M" && git add -A && q commit -qm cfg && q push -q origin main 2>/dev/null)
(cd "$P" && q pull -q origin main 2>/dev/null)
after() { # after: run wf_after_merge in the main checkout with install.sh stubbed; prints output and the install count
  (cd "$M" && . .claude/issue-workflow.sh && wf_install_skills() { echo INSTALL >&2; } && wf_after_merge) 2>&1
}
push() { (cd "$P" && "$@" && q add -A && q commit -qm x && q push -q origin main 2>/dev/null); }

push sh -c 'echo 2 >skills/one/f'
out=$(after); eq "ff, content change: no install" "$?:$(printf '%s' "$out" | grep -c INSTALL)" "0:0"
eq "main at origin/main" "$(git -C "$M" rev-parse HEAD)" "$(git -C "$M" rev-parse origin/main)"
out=$(after); eq "nothing new: ok, no install" "$?:$(printf '%s' "$out" | grep -c INSTALL)" "0:0"
push sh -c 'mkdir skills/two && echo 1 >skills/two/f'
out=$(after); eq "new skill dir: install" "$?:$(printf '%s' "$out" | grep -c INSTALL)" "0:1"
push git mv skills/two skills/three
out=$(after); eq "renamed skill dir: install" "$?:$(printf '%s' "$out" | grep -c INSTALL)" "0:1"
push git rm -rq skills/three
out=$(after); eq "removed skill dir: install" "$?:$(printf '%s' "$out" | grep -c INSTALL)" "0:1"
push sh -c 'echo changed >install.sh'
out=$(after); eq "install.sh changed: install" "$?:$(printf '%s' "$out" | grep -c INSTALL)" "0:1"
push sh -c 'echo 3 >skills/one/g'
out=$(after); eq "new file in a skill: no install" "$?:$(printf '%s' "$out" | grep -c INSTALL)" "0:0"
# failing install.sh and failing fetch are reported, not swallowed
push sh -c 'mkdir skills/four && echo 1 >skills/four/f'
out=$( (cd "$M" && . .claude/issue-workflow.sh && wf_install_skills() { return 1; } && wf_after_merge) 2>&1); eq "install fails: reported" "$?:$(printf '%s' "$out" | grep -c 'install.sh failed')" "1:1"
q -C "$M" remote set-url origin "$T/nowhere.git"
out=$(after); eq "fetch fails: reported" "$?:$(printf '%s' "$out" | grep -c 'fetch failed')" "1:1"
q -C "$M" remote set-url origin "$O"
# not on main: refuse, change nothing
push sh -c 'echo 4 >skills/one/f'
q -C "$M" checkout -q -b other
before=$(git -C "$M" rev-parse HEAD); out=$(after); rc=$?
eq "not on main: fails, untouched" "$rc:$(git -C "$M" rev-parse HEAD)" "1:$before"
q -C "$M" checkout -q main
# diverged local commit: ff-only fails with a message
(cd "$M" && echo l >local && q add -A && q commit -qm local)
out=$(after); eq "diverged: fails" "$?:$(printf '%s' "$out" | grep -c 'cannot fast-forward')" "1:1"

echo "$n checks, $fail failed"; [ "$fail" = 0 ]
