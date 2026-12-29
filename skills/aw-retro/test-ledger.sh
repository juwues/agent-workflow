#!/usr/bin/env bash
# Tests for ledger.sh -f placement (offline, scratch repo). Run: bash skills/aw-retro/test-ledger.sh
set -u
L=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ledger.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
git -C "$T" init -q; cd "$T" || exit 1
fail=0
ok() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want '$3', got '$2'"; fail=1; fi; }
lines() { grep -c '^- \[' "$1" 2>/dev/null || echo 0; }

A="$T/a.md"; B="$T/b.md"
bash "$L" -f "$A" add rediscovery 3 x "lead"; ok "-f before command" "$(lines "$A")" 1
bash "$L" add -f "$A" rediscovery 3 x "after command"; ok "-f after command" "$(lines "$A")" 2
bash "$L" add rediscovery 3 x "trailing" -f "$A"; ok "trailing -f exit 0" "$?" 0
ok "trailing -f writes to the named file" "$(lines "$A")" 3
bash "$L" add rediscovery 3 x "no f at all" -f 2>/dev/null; ok "dangling -f refused" "$?" 64
bash "$L" -f 2>/dev/null; ok "missing -f path refused with 64" "$?" 64
bash "$L" -f "$B" check -- true; ok "-f check" "$(lines "$B")" 1

bash "$L" due >/dev/null 2>&1; ok "plain due still works" "$([ $? -le 1 ] && echo y)" y
# due/close take PATHs: -f is refused in any position (never widens to every ledger)
D="$(bash "$L" dir)"
printf -- '- [wrong-instruction] 9m -> t: other (00:00)\n' >"$D/other.md"
for c in due close; do
  bash "$L" -f "$B" $c >/dev/null 2>&1; ok "leading -f $c refused" "$?" 64
  bash "$L" $c -f "$B" >/dev/null 2>&1; ok "$c -f <file> refused" "$?" 64
done
[ -f "$B" ] && [ -f "$D/other.md" ]; ok "refused close moved nothing" "$?" 0

# deep retro cadence: <base dir>/retro-history
H="$D/retro-history"; rm -f "$H"
bash "$L" close "$T/none" >/dev/null 2>&1
ok "close records a retro" "$(grep -c ' retro$' "$H")" 1
out=$(bash "$L" due "$T/none"); rc=$?
ok "first retro without a deep one: deep due" "$rc $(printf '%s' "$out" | grep -c '^deep retro due')" "0 1"
bash "$L" deep-done >/dev/null
out=$(bash "$L" due "$T/none"); rc=$?
ok "right after deep-done: not due" "$rc $(printf '%s' "$out" | grep -c '^deep')" "1 0"
for i in 1 2 3 4 5 6 7 8 9; do bash "$L" close "$T/none" >/dev/null; done
bash "$L" due "$T/none" >/dev/null; ok "9 retros in a day: not due" "$?" 1
bash "$L" close "$T/none" >/dev/null
out=$(bash "$L" due "$T/none"); ok "10 retros: deep due" "$(printf '%s' "$out" | grep -c '^deep retro due: 10 retros')" 1
old=$(( $(date +%s) - 8 * 86400 ))
printf '2026-01-01 %s deep\n2026-01-02 %s retro\n' "$old" "$old" >"$H"
out=$(bash "$L" due "$T/none"); ok "deep 8 days old, 1 retro since: due" "$(printf '%s' "$out" | grep -c 'last one 8 days ago')" 1
printf '2026-01-01 %s deep\n' "$old" >"$H"
bash "$L" due "$T/none" >/dev/null; ok "deep 8 days old, no retro since: not due" "$?" 1
six=$(( $(date +%s) - 6 * 86400 ))
printf '2026-01-01 %s deep\n2026-01-02 %s retro\n' "$six" "$six" >"$H"
bash "$L" due "$T/none" >/dev/null; ok "deep 6 days old, 1 retro since: not due" "$?" 1
printf '2026-01-01 %s deep\n2026-01-02 %s retro\n' "$old" "$old" >"$H"
printf -- '- [escaped] 3m -> t: x (00:00)\n' >"$T/due.md"
out=$(bash "$L" due "$T/due.md"); rc=$?
ok "ledgers and deep both due: both lines, exit 0" "$rc $(printf '%s\n' "$out" | grep -c -e '^retro due' -e '^deep retro due')" "0 2"
bash "$L" deep-start >/dev/null
out=$(bash "$L" due "$T/none"); rc=$?
ok "a claimed deep retro is not due twice" "$rc $(printf '%s\n' "$out" | grep -c '^deep retro running')" "1 1"
printf '2026-01-01 %s deep\n2026-01-02 %s retro\n2026-01-02 %s deep-start\n' "$old" "$old" "$old" >"$H"
bash "$L" due "$T/none" | grep -q '^deep retro due'; ok "a claim older than 24 hours lapses" "$?" 0
rm -f "$H"; bash "$L" deep-done >/dev/null; ok "deep-done without a history file" "$(grep -c ' deep$' "$H")" 1

# agent-workflow.ledgerDir: two clones share one store
S="$T/shared store"
for c in one two; do
  git init -q "$T/$c"; git -C "$T/$c" config agent-workflow.ledgerDir "$S/"
  (cd "$T/$c" && CLAUDE_CODE_SESSION_ID="$c-session" bash "$L" add rediscovery 3 x "from $c")
done
ok "ledgerDir: one file per clone's session in the shared dir" "$(find "$S" -name '*.md' | grep -c .)" 2
ok "ledgerDir: nothing in the clone's own dir" "$([ -e "$T/one/.git/agent-ledgers" ] && echo y || echo n)" n
out=$(cd "$T/one" && bash "$L" due); ok "ledgerDir: due adds up both clones" "$out" "retro due: 2 entries, 6 min, 0 escaped or wrong-instruction"
(cd "$T/one" && bash "$L" close >/dev/null && bash "$L" deep-done >/dev/null)
ok "ledgerDir: the other clone sees the closed retro" "$(cd "$T/two" && bash "$L" due | grep -c '^retro skipped: 0 entries')" 1
ok "ledgerDir: history is shared" "$(awk '{print $3}' "$S/retro-history" | paste -sd' ' -)" "retro deep"
git -C "$T/one" config agent-workflow.ledgerDir rel/dir
ok "ledgerDir: a relative path is ignored" "$(cd "$T/one" && bash "$L" dir 2>/dev/null)" "$(cd "$T/one" && git rev-parse --path-format=absolute --git-common-dir)/agent-ledgers"

exit $fail
