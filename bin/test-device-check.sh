#!/usr/bin/env bash
# Tests for device-check.sh (#231) with a stubbed `gh` and a temp lock path (offline). Run: bash bin/test-device-check.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export WF_GLOBAL_SETTINGS="$T/no-global-settings.sh" # never the real ~/.claude settings
export WF_DEVICE_LOCK="$T/lock/device.lock"         # never the machine's real lock
unset WF_REPO GH_REPO # merge-pr.sh prep exports the PR repo; the tag must come from the fixture checkout
mkdir -p "$T/bin" "$T/repo/.claude"; git -C "$T/repo" init -q
# Stub gh: `pr diff <n> --name-only` prints $T/files (exit 1 when $T/fail exists); logs its args to $T/gh.args
cat >"$T/bin/gh" <<'EOF2'
#!/usr/bin/env bash
echo "$*" >>"$STUB/gh.args"
case "$*" in
  "pr diff"*) [ ! -f "$STUB/fail" ] || exit 1; cat "$STUB/files" ;;
  *) exit 1 ;;
esac
EOF2
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH" STUB="$T"
cd "$T/repo" || exit 1

fail=0; n=0
check() { n=$((n + 1)); if eval "$2"; then :; else fail=$((fail + 1)); echo "FAIL [$1]"; fi; }
DC() { bash "$DIR/device-check.sh" "$@"; }
cfg() { printf '%s\n' "$@" >"$T/repo/.claude/issue-workflow.sh"; }
run() { out=$(DC "$@" 2>"$T/err"); rc=$?; }
has() { printf '%s\n' "$out" | grep -qxF -- "$1"; }

# --- due ---
cfg 'WF_DEVICE_GLOBS=("native/**" "*.plist")' 'WF_DEVICE_SKILL=device-verify'
printf 'src/a.ts\nnative/App/x.swift\n' >"$T/files"
run due 12
check "due: a changed file under a glob: exit 0, names it" '[ $rc = 0 ] && has "due: 1 file(s): native/App/x.swift"'
printf 'native/a\nnative/b\nInfo.plist\nnative/c\nnative/d\n' >"$T/files"
run due 12
check "due: more than 3: first 3 and +k" '[ $rc = 0 ] && has "due: 5 file(s): native/a, native/b, Info.plist, +2"'
printf 'src/a.ts\nREADME.md\n' >"$T/files"
run due 12
check "due: no match: not due, exit 1" '[ $rc = 1 ] && has "not due: no changed file matches WF_DEVICE_GLOBS"'
: >"$T/files"; run due 12
check "due: an empty diff is not due" '[ $rc = 1 ] && has "not due: no changed file matches WF_DEVICE_GLOBS"'
: >"$T/gh.args"; printf 'native/x\n' >"$T/files"; run due 12 -R own/repo
check "due: -R reaches gh" '[ $rc = 0 ] && grep -q "pr diff 12 --name-only -R own/repo" "$T/gh.args"'
touch "$T/fail"; run due 12; rm -f "$T/fail"
check "due: an unreadable diff: exit 2, stderr" '[ $rc = 2 ] && grep -q "cannot read the diff of PR #12" "$T/err"'
cfg 'WF_DEVICE_SKILL=device-verify'; : >"$T/gh.args"; run due 12
check "due: no globs: off, exit 1, gh not asked" '[ $rc = 1 ] && has "off: WF_DEVICE_GLOBS is empty" && [ ! -s "$T/gh.args" ]'
cfg 'WF_DEVICE_GLOBS=("native/**")'; run due 12
check "due: globs without a skill: off, exit 1" '[ $rc = 1 ] && has "off: WF_DEVICE_SKILL is empty (the project names no device skill)"'
cfg 'WF_DEVICE_GLOBS=("native/**")' 'WF_DEVICE_SKILL=device-verify'
for bad in "" abc 12x; do run due $bad; check "due: bad PR '$bad' exits 64" '[ $rc = 64 ]'; done
run due 12 --bogus x; check "due: unknown flag exits 64" '[ $rc = 64 ]'

# --- lock / unlock / status ---
L=$WF_DEVICE_LOCK
run status; check "status: free without a lock file, creates nothing" '[ $rc = 0 ] && has free && [ ! -e "$L" ]'
run lock 7 --repo o/r; check "lock: free: taken (dir created)" '[ $rc = 0 ] && has "locked: o/r#7" && grep -q "^o/r#7 [0-9]*$" "$L"'
echo "o/r#7 100" >"$L"; cfg 'WF_DEVICE_LOCK_TTL=999999999h'
run lock 7 --repo o/r; check "lock: repeated call by the holder: exit 0, time refreshed" '[ $rc = 0 ] && has "locked: o/r#7" && [ "$(cut -d" " -f2 "$L")" -gt 100 ]'
run lock 8 --repo o/r; check "lock: another holder: busy, exit 3, lock unchanged" '[ $rc = 3 ] && printf "%s" "$out" | grep -q "^busy: o/r#7 since [0-9]* min$" && grep -q "^o/r#7 " "$L"'
run lock 7 --repo other/r; check "lock: same issue number of another repo is another holder" '[ $rc = 3 ]'
run status; check "status: held, not stale" '[ $rc = 0 ] && printf "%s" "$out" | grep -q "^held: o/r#7 since [0-9]* min$"'
run unlock 8 --repo o/r; check "unlock: another's lock: exit 3, nothing removed, holder named" '[ $rc = 3 ] && [ -e "$L" ] && grep -q "held by o/r#7" "$T/err"'
run unlock 7 --repo o/r; check "unlock: own lock removed" '[ $rc = 0 ] && has "unlocked: o/r#7" && [ ! -e "$L" ]'
run unlock 7 --repo o/r; check "unlock: repeated: nothing held, exit 0" '[ $rc = 0 ] && has "unlocked: nothing held"'
run unlock 9 --repo o/r; check "unlock before any lock: nothing held, exit 0" '[ $rc = 0 ] && has "unlocked: nothing held"'
# TTL: a lock older than it is stale and taken over
cfg 'WF_DEVICE_LOCK_TTL=90m'; echo "o/r#7 $(($(date +%s) - 91 * 60))" >"$L"
run status; check "status: a lock past the TTL reads stale" 'printf "%s" "$out" | grep -q "^held: o/r#7 since 91 min (stale)$"'
run lock 8 --repo o/r; check "lock: past the TTL (90m form): taken over with a note" '[ $rc = 0 ] && has "locked: o/r#8 (took over a stale lock of o/r#7, 91 min old)" && grep -q "^o/r#8 " "$L"'
echo "o/r#7 $(($(date +%s) - 89 * 60))" >"$L"
run lock 8 --repo o/r; check "lock: inside the TTL: busy" '[ $rc = 3 ]'
for junk in "" "garbage" "o/r#7 abc"; do
  printf '%s\n' "$junk" >"$L"; run lock 8 --repo o/r
  check "lock: unreadable content '$junk' counts as stale" '[ $rc = 0 ] && printf "%s" "$out" | grep -q "^locked: o/r#8 (took over a stale lock of "'
done
cfg 'WF_DEVICE_LOCK_TTL=soon'; rm -f "$L"; run lock 8 --repo o/r
check "lock: an unusable TTL warns and uses 2h" '[ $rc = 0 ] && grep -q "WF_DEVICE_LOCK_TTL=.soon. is no duration" "$T/err"'
cfg ''
# --wait: polls until the holder unlocks, or gives up
rm -f "$L"; DC lock 7 --repo o/r >/dev/null
( sleep 1; DC unlock 7 --repo o/r >/dev/null ) &
out=$(DEVICE_POLL=1 DC lock 8 --repo o/r --wait 20 2>&1); rc=$?; wait
check "lock --wait: takes the lock once the holder unlocks" '[ $rc = 0 ] && has "locked: o/r#8"'
t0=$SECONDS; out=$(DEVICE_POLL=1 DC lock 9 --repo o/r --wait 2 2>&1); rc=$?; dt=$((SECONDS - t0))
check "lock --wait: out of time: busy, exit 3" '[ $rc = 3 ] && [ $dt -ge 2 ] && [ $dt -lt 8 ] && printf "%s" "$out" | grep -q "^busy: o/r#8"'
DC unlock 8 --repo o/r >/dev/null
# race: parallel lock calls on a free lock, exactly one wins
for i in 1 2 3 4 5 6; do ( DC lock "$i" --repo o/r >"$T/race.$i" 2>&1; echo $? >"$T/race.$i.rc" ) & done; wait
wins=$(cat "$T"/race.*.rc | grep -c '^0$'); busy=$(cat "$T"/race.*.rc | grep -c '^3$')
check "race: 6 parallel locks: exactly one wins, five are busy" '[ "$wins" = 1 ] && [ "$busy" = 5 ]'
check "race: the guard file is gone" '[ ! -e "$L.guard" ]'
rm -f "$L"
# a guard left by a dead process is taken away
echo 999999 >"$L.guard"; run lock 7 --repo o/r
check "lock: a dead process's guard does not block" '[ $rc = 0 ] && [ ! -e "$L.guard" ]'
DC unlock 7 --repo o/r >/dev/null
# the repo comes from the checkout without --repo
git -C "$T/repo" remote add origin https://github.com/acme/app.git
run lock 4; check "lock: the tag's repo comes from the checkout" '[ $rc = 0 ] && has "locked: acme/app#4"'
run unlock 4; check "unlock: the same tag without --repo" '[ $rc = 0 ] && has "unlocked: acme/app#4"'
# usage
for args in "lock" "lock x" "unlock" "lock 7 --wait" "lock 7 --wait 1m" "unlock 7 --wait 3" "lock 7 --bogus" "bogus"; do
  # shellcheck disable=SC2086
  run $args; check "usage: '$args' exits 64" '[ $rc = 64 ]'
done
check "usage: no lock file was written by a refused call" '[ ! -e "$L" ]'
DC >/dev/null 2>&1; rc=$?; check "no command: usage, exit 64" '[ $rc = 64 ]'

echo "device-check: $((n - fail))/$n passed"
[ $fail = 0 ]
