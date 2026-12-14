#!/usr/bin/env bash
# Tests for retro-check.sh (offline, scratch repo). Run: bash skills/aw-retro/test-retro-check.sh
set -u
C=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/retro-check.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cd "$T" || exit 1
git init -q; git config user.email t@t; git config user.name t
fail=0
ok() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want '$3', got '$2'"; fail=1; fi; }
bytes() { head -c "$1" /dev/zero | tr '\0' x; }

mkdir -p rules skill; bytes 100 >rules/a.md; bytes 9000 >rules/big.md; bytes 50 >retro-log.md
git add -A; git commit -qm base
bytes 60 >rules/a.md; bytes 200 >rules/new.md; bytes 500 >retro-log.md
out=$(bash "$C" delta HEAD); rc=$?
ok "delta under cap exits 0" "$rc" 0
ok "delta sums net bytes" "$(printf '%s\n' "$out" | tail -1)" "net 160 bytes (+200 -40)"
ok "delta skips the retro log" "$(printf '%s\n' "$out" | grep -c retro-log)" 0
bytes 9001 >rules/big.md
out=$(bash "$C" delta HEAD); rc=$?
ok "a file over its cap that grew fails" "$rc $(printf '%s\n' "$out" | grep -c 'OVER CAP 8192')" "1 1"
bytes 8999 >rules/big.md
bash "$C" delta HEAD >/dev/null; ok "a file over its cap that shrank passes" "$?" 0
bash "$C" delta HEAD rules/a.md | grep -q 'rules/a.md'; ok "delta takes named files" "$?" 0

bytes 13000 >skill/SKILL.md; bytes 14000 >CLAUDE.md; mkdir -p .claude; bytes 15000 >.claude/issue-workflow.md
out=$(bash "$C" caps skill/SKILL.md CLAUDE.md .claude/issue-workflow.md rules/a.md); rc=$?
ok "caps: SKILL.md over 12288 only" "$rc $(printf '%s\n' "$out" | tr '\n' ' ')" "1 13000 > 12288  skill/SKILL.md "

cat >r.md <<'R'
- waits up to 5 min, then blocks (2-3 min, over the 120 s default)
- never nuxt dev (stale CSS cost two leads 37 min, #610)
- a monitor loop matches its own shell (25 min lost)
- the dep-optimize loop: 8 min, #469
- parallel runs 429 each other, #539 lost 6 min
R
out=$(bash "$C" residue r.md); rc=$?
ok "residue flags the cost notes" "$rc $(printf '%s\n' "$out" | grep -c .)" "1 4"
ok "a plain duration passes" "$(printf '%s\n' "$out" | grep -c '^r.md:1:')" 0
printf -- '- plain rule, no history\n' >clean.md
bash "$C" residue clean.md >/dev/null; ok "clean file passes" "$?" 0

exit $fail
