#!/usr/bin/env bash
# Tests for sprint-close.sh (the sweep's safety net for sprint trackers whose closing PR did not name them), offline:
# gh stubbed through testkit.sh. Run: bash bin/test-sprint-close.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=testkit.sh
. "$DIR/testkit.sh" # $T, isolation, pinned git, gh stub, eq, fx_done
export WF_REPO=acme/widgets
G=$T/g; mkdir -p "$G"
q() { git -c user.email=t@t -c user.name=t "$@"; }
# a bare origin and a clone on main: the integration branch is `main-sprint` on origin (absent unless a case pushes it)
git init -q --bare "$T/origin.git"; git clone -q "$T/origin.git" "$T/main" 2>/dev/null
cd "$T/main" || exit 1
q checkout -q -b main; echo a >a; q add a; q commit -qm one; q push -q -u origin main 2>/dev/null
git remote set-head origin main >/dev/null 2>&1
BASE=$(git rev-parse HEAD)

fx_gh_stub <<'EOF2'
  "issue list --label sprint --state open --json number,body --limit 100") [ ! -f "$G/fail-list" ] || { echo "gh down" >&2; exit 1; }; cat "$G/list" ;;
  "issue view "*" --json state -q .state") [ ! -f "$G/fail-view-$3" ] || { echo "gh down" >&2; exit 1; }; cat "$G/state-$3" ;;
  "pr list --state open --json number,baseRefName,headRefName,body --limit 200") [ ! -f "$G/fail-prs" ] || { echo "gh down" >&2; exit 1; }; cat "$G/prs" ;;
  "issue comment "*) [ ! -f "$G/fail-comment" ] || exit 1; [ "$4" != --body-file ] || cat "$5" >>"$G/posted"; echo "comment $3" >>"$G/acts" ;;
  "issue close "*) echo "close $3 $4 $5" >>"$G/acts" ;;
  "issue edit "*) echo "edit $*" >>"$G/acts" ;;
EOF2
export G

# body <integration branch or ""> <row>...: a tracker body; add_tracker appends it to $G/list as an issue
body() {
  local ib=$1; shift
  printf '<!-- sprint-tracker -->\n# Sprint 2026-12-01\n'
  [ -z "$ib" ] || printf 'Integration branch: `%s`\n' "$ib"
  printf '\n| Issue | State | PRs |\n|---|---|---|\n'
  [ $# -eq 0 ] || printf '%s\n' "$@"
}
fresh() { git push -q origin :refs/heads/main-sprint 2>/dev/null; rm -rf "$G"; mkdir -p "$G"; echo '[]' >"$G/prs"; rm -f "$T/gh.log"; rm -rf "$T/issue-logs"; }
add_tracker() { # add_tracker <n> <body file>
  jq -c --argjson n "$1" --rawfile b "$2" '. + [{number: $n, body: $b}]' <(cat "$G/list" 2>/dev/null || echo '[]') >"$G/list.t"; mv "$G/list.t" "$G/list"
}
state() { echo "$2" >"$G/state-$1"; }
run() { OUT=$(bash "$DIR/sprint-close.sh" "$@" 2>&1); RC=$?; ACTS=$(cat "$G/acts" 2>/dev/null | tr '\n' ';'); }
has() { eq "$1" "$(printf '%s\n' "$OUT" | grep -cE -- "$2")" 1; }

# every non-dropped member closed, nothing open: closed, with the note, the label drop and the log removed
fresh; echo '[]' >"$G/list"
body main-sprint '| #10 Alpha | `passt` | #11 |' '| #12 Beta | passt | #13 |' >"$T/b"; add_tracker 9 "$T/b"
state 10 CLOSED; state 12 CLOSED
mkdir -p "$T/issue-logs/acme/widgets"; echo log >"$T/issue-logs/acme/widgets/9.md"
run
eq "all closed: exit 0" "$RC" 0
has "all closed: says closed" '^closed tracker #9'
eq "all closed: note, close, label drop" "$ACTS" "comment 9;close 9 --reason completed;edit issue edit 9 --remove-label needs-decision;"
eq "all closed: the note is marked and says why" "$(grep -c 'decision-note' "$G/posted"):$(grep -c 'no open PR belongs to it' "$G/posted")" "1:1"
eq "all closed: coordination log removed" "$([ -e "$T/issue-logs/acme/widgets/9.md" ] && echo left || echo gone)" gone

# --dry-run changes nothing
fresh; echo '[]' >"$G/list"; body main-sprint '| #10 Alpha | passt | #11 |' >"$T/b"; add_tracker 9 "$T/b"; state 10 CLOSED
mkdir -p "$T/issue-logs/acme/widgets"; echo log >"$T/issue-logs/acme/widgets/9.md"
run --dry-run
has "dry run: would close" '^would close tracker #9'
eq "dry run: no write" "$ACTS:$([ -e "$T/issue-logs/acme/widgets/9.md" ] && echo log-kept)" ":log-kept"
run --nope; eq "unknown flag: usage, 64" "$RC" 64

# a member still open: kept
fresh; echo '[]' >"$G/list"; body main-sprint '| #10 Alpha | passt | #11 |' '| #12 Beta | testing | #13 |' >"$T/b"; add_tracker 9 "$T/b"
state 10 CLOSED; state 12 OPEN
run; has "open member: kept" '^kept tracker #9: member #12 is OPEN'; eq "open member: nothing written" "$ACTS" ""

# a dropped member that is open is ignored
fresh; echo '[]' >"$G/list"; body main-sprint '| #10 Alpha | passt | #11 |' '| #12 Beta | `dropped` | #13 |' >"$T/b"; add_tracker 9 "$T/b"
state 10 CLOSED; state 12 OPEN
run; has "dropped open member ignored: closed" '^closed tracker #9'
eq "dropped member is never read" "$(grep -c 'issue view 12' "$T/gh.log")" 0

# no member rows / only dropped rows: kept
fresh; echo '[]' >"$G/list"; body main-sprint >"$T/b"; add_tracker 9 "$T/b"
run; has "no rows: kept" '^kept tracker #9: no member row parses'; eq "no rows: nothing written" "$ACTS" ""
fresh; echo '[]' >"$G/list"; body main-sprint '| #12 Beta | dropped | #13 |' '| #14 Gamma | dropped | |' >"$T/b"; add_tracker 9 "$T/b"
run; has "all dropped: kept" '^kept tracker #9: every member is dropped'; eq "all dropped: nothing written" "$ACTS" ""

# a row whose state cannot be read is not dropped: its member must be closed
fresh; echo '[]' >"$G/list"; body main-sprint '| #12 Beta |' >"$T/b"; add_tracker 9 "$T/b"; state 12 OPEN
run; has "unparseable row counts as live: kept on its open member" '^kept tracker #9: member #12 is OPEN'

# open PR tied to the sprint: kept
fresh; echo '[]' >"$G/list"; body main-sprint '| #10 Alpha | passt | #11 |' >"$T/b"; add_tracker 9 "$T/b"; state 10 CLOSED
echo '[{"number":50,"baseRefName":"main","headRefName":"harden/next","body":"Closes #10\nPart of the sprint"}]' >"$G/prs"
run; has "open hardening PR naming the member: kept" '^kept tracker #9: open PR tied to the sprint: #50'; eq "PR mention: nothing written" "$ACTS" ""
echo '[{"number":51,"baseRefName":"main-sprint","headRefName":"feat/1","body":"x"}]' >"$G/prs"
run; has "open PR into the integration branch: kept" '^kept tracker #9: .*#51'
echo '[{"number":52,"baseRefName":"main","headRefName":"main-sprint","body":""}]' >"$G/prs"
run; has "open PR from the integration branch: kept" '^kept tracker #9: .*#52'
echo '[{"number":53,"baseRefName":"main","headRefName":"x","body":"see #9."}]' >"$G/prs"
run; has "open PR naming the tracker: kept" '^kept tracker #9: .*#53'
echo '[{"number":54,"baseRefName":"main","headRefName":"x","body":"closes #100 and #109 and #1000"}]' >"$G/prs"
run; has "a longer number is no mention: closed" '^closed tracker #9'

# a state is compared whole: `dropped (reverted)` is no `dropped`
fresh; echo '[]' >"$G/list"; body main-sprint '| #10 Alpha | passt | #11 |' '| #12 Beta | dropped (reverted) | #13 |' >"$T/b"; add_tracker 9 "$T/b"
state 10 CLOSED; state 12 OPEN
run; has "dropped plus words is a live member: kept" '^kept tracker #9: member #12 is OPEN'

# the integration branch: ahead of the default branch = unhardened work, kept; contained or absent = closed
tracker_closed() { fresh; echo '[]' >"$G/list"; body main-sprint '| #10 Alpha | passt | #11 |' >"$T/b"; add_tracker 9 "$T/b"; state 10 CLOSED; }
tracker_closed; git push -q origin "$BASE:refs/heads/main-sprint" 2>/dev/null
run; has "ib equal to the default branch: closed" '^closed tracker #9'
tracker_closed; echo b >b; q add b; q commit -qm two; git push -q origin HEAD:refs/heads/main-sprint 2>/dev/null; q reset -q --hard "$BASE"
run; has "ib ahead of the default branch: kept" '^kept tracker #9: origin/main-sprint holds commits origin/main lacks'; eq "ib ahead: nothing written" "$ACTS" ""
q push -q origin HEAD:refs/heads/main 2>/dev/null; git fetch -q origin; q merge -q --ff-only origin/main-sprint 2>/dev/null
q push -q origin main 2>/dev/null; tracker_closed; git push -q origin HEAD:refs/heads/main-sprint 2>/dev/null
run; has "ib merged into the default branch (hardening PR from a branch off it): closed" '^closed tracker #9'
tracker_closed
run; has "ib absent: closed" '^closed tracker #9'
tracker_closed; git push -q origin "HEAD:refs/heads/main-sprint" 2>/dev/null; git remote set-url origin "$T/nowhere.git"
run; has "git fails: kept" '^kept tracker #9: cannot read origin'; eq "git fails: nothing written" "$ACTS" ""
git remote set-url origin "$T/origin.git"

# gh failures: kept, with the reason
for f in view-10 prs; do
  fresh; echo '[]' >"$G/list"; body main-sprint '| #10 Alpha | passt | #11 |' >"$T/b"; add_tracker 9 "$T/b"; state 10 CLOSED; : >"$G/fail-$f"
  run; has "gh $f fails: kept" '^kept tracker #9: cannot (read|list)'; eq "gh $f fails: nothing written" "$ACTS" ""
done
fresh; echo '[]' >"$G/list"; body main-sprint '| #10 Alpha | passt | #11 |' >"$T/b"; add_tracker 9 "$T/b"; state 10 CLOSED; : >"$G/fail-list"
run; eq "tracker list fails: exit 1" "$RC" 1; has "tracker list fails: says so" '^sprint-close: cannot list the open sprint trackers'
fresh; echo '[]' >"$G/list"; body main-sprint '| #10 Alpha | passt | #11 |' >"$T/b"; add_tracker 9 "$T/b"; state 10 CLOSED; : >"$G/fail-comment"
run; has "note fails: kept" '^kept tracker #9: decide.sh note failed'; eq "note fails: not closed" "$(printf '%s' "$ACTS" | grep -c close)" 0

# no integration-branch line: kept
fresh; echo '[]' >"$G/list"; body "" '| #10 Alpha | passt | #11 |' >"$T/b"; add_tracker 9 "$T/b"; state 10 CLOSED
run; has "no integration branch line: kept" '^kept tracker #9: no .Integration branch'; eq "no integration branch: nothing written" "$ACTS" ""

# an issue labelled sprint without the marker is no tracker; two trackers are judged apart
fresh; echo '[]' >"$G/list"
printf 'just an issue\n| #10 Alpha | passt | |\n' >"$T/b"; add_tracker 8 "$T/b"
body main-sprint '| #10 Alpha | passt | #11 |' >"$T/b"; add_tracker 9 "$T/b"
body main-sprint '| #20 Gamma | testing | |' >"$T/b"; add_tracker 19 "$T/b"
state 10 CLOSED; state 20 OPEN
run; eq "marker and two trackers: #9 closed, #19 kept, #8 untouched" "$(printf '%s\n' "$OUT" | grep -c '^closed tracker #9'):$(printf '%s\n' "$OUT" | grep -c '^kept tracker #19: member #20 is OPEN'):$(printf '%s\n' "$OUT" | grep -c '#8')" "1:1:0"

fx_done test-sprint-close
