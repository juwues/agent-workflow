#!/usr/bin/env bash
# Tests for spec-ready.sh: the Claims check and the `ready` edit (offline; `gh` is a stub that logs its calls).
# Run: bash bin/test-spec-ready.sh   (also under /bin/bash: bash 3.2)
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
printf '%s\n' '#!/usr/bin/env bash' 'echo "GH_REPO=${GH_REPO:-} $*" >>"$T/calls"' '[ ! -f "$T/gh-fails" ] || exit 1' >"$T/bin/gh"
chmod +x "$T/bin/gh"; export PATH="$T/bin:$PATH" T
unset GH_REPO WF_REPO

fail=0; n=0
eq() { n=$((n + 1)); [ "$2" = "$3" ] || { fail=$((fail + 1)); echo "FAIL [$1] want '$3' got '$2'"; }; }
chk() { bash "$DIR/spec-ready.sh" check "$1" 2>&1; }
rc() { bash "$DIR/spec-ready.sh" "$@" >/dev/null 2>&1; echo $?; }
ncalls() { [ -f "$T/calls" ] && wc -l <"$T/calls" | tr -d ' ' || echo 0; }
HEAD='| ID | Claim | Probe | Observed |
|---|---|---|---|'
body() { # body <name> <claims section text> [<extra text before ## Claims>]
  { printf '## Problem\nx\n\n## Solution\n%s\n\n## Claims\n%s\n\n## Original notes\nold text [C9] stays\n' "${3:-nothing tagged}" "$2"; } >"$T/$1.md"
}
ROW='| C1 | a thing holds | `rg -n x src` | `src/a:1` |'

body ok "$HEAD
$ROW" "the thing holds [C1]"
eq "pass: one row, tag resolves" "$(chk "$T/ok.md")" "ok: 1 claims, 0 unverified"
body multi "$HEAD
| C1 | one | \`a\\|b\` | out |
$ROW" "x [C1]"
eq "refuse: duplicate id" "$(chk "$T/multi.md")" "refused: duplicate row ID C1"
body pipe "$HEAD
| C1 | one | \`grep a\\|b f\` | out | " "x [C1]"
eq "pass: escaped pipe in probe, multi-word probe" "$(chk "$T/pipe.md")" "ok: 1 claims, 0 unverified"
body unv "$HEAD
$ROW
| C2 | needs the app | open the page | unverified: needs a running server |" "[C1] [C2]"
eq "pass: unverified with a reason is counted" "$(chk "$T/unv.md")" "ok: 2 claims, 1 unverified"
body unv0 "$HEAD
| C1 | a | b | unverified |"
eq "refuse: unverified without reason" "$(chk "$T/unv0.md")" "refused: C1: unverified needs a reason (unverified: <why it cannot be probed>)"
body unv1 "$HEAD
| C1 | a | b | unverified: |"
eq "refuse: unverified: with empty reason" "$(chk "$T/unv1.md" | cut -c1-38)" "refused: C1: unverified needs a reason"
body none "none: the spec only adds a new script and states no old behaviour"
eq "pass: none with a reason" "$(chk "$T/none.md")" "ok: no claims (the spec only adds a new script and states no old behaviour)"
body none0 "none: short"
eq "refuse: none without a real reason" "$(chk "$T/none0.md")" "refused: none: needs a real reason of 10+ characters (not a placeholder)"
body nonerows "none: nothing claimed here at all
$HEAD
$ROW"
eq "refuse: none and rows" "$(chk "$T/nonerows.md")" "refused: ## Claims has both a none: line and rows"
body empty "$HEAD"
eq "refuse: header only" "$(chk "$T/empty.md")" "refused: ## Claims is empty"
printf '## Problem\nx\n\n## Solution\ny\n' >"$T/nosec.md"
eq "refuse: no section" "$(chk "$T/nosec.md" | cut -c1-32)" "refused: no ## Claims section (a"
body blank "$HEAD
| C1 | a thing |  | out |"
eq "refuse: blank probe" "$(chk "$T/blank.md" | cut -c1-34)" "refused: C1: probe cell is blank o"
body blank2 "$HEAD
| C1 | a thing | cmd |  |"
eq "refuse: blank observed" "$(chk "$T/blank2.md" | cut -c1-35)" "refused: C1: observed cell is blank"
body blank3 "$HEAD
| C1 |  | cmd | out |"
eq "refuse: blank claim" "$(chk "$T/blank3.md")" "refused: C1: claim cell is blank or a placeholder"
body ph "$HEAD
| C1 | a thing | <command> | out |
| C2 | b | cmd | TBD |"
eq "refuse: bare placeholder and TBD (two lines)" "$(chk "$T/ph.md" | wc -l | tr -d ' ')" 2
body angle "$HEAD
| C1 | a thing | \`gh issue view <n>\` | out |" "[C1]"
eq "pass: a probe that merely contains <n>" "$(chk "$T/angle.md")" "ok: 1 claims, 0 unverified"
body badid "$HEAD
| X1 | a | b | c |"
eq "refuse: id not C<n>" "$(chk "$T/badid.md")" 'refused: row ID "X1" is not C<n>'
body cells "$HEAD
| C1 | a | b |"
eq "refuse: three cells" "$(chk "$T/cells.md" | cut -c1-41)" "refused: table row with 3 cells, want 4 ("
body notag "$HEAD
$ROW" "tag [C3] has no row"
eq "refuse: tag without row" "$(chk "$T/notag.md")" "refused: tag [C3] has no row in ## Claims"
body fenced "$HEAD
$ROW" '```
[C4] inside a fence
```'
eq "pass: tag in fenced code ignored; [C9] in Original notes ignored" "$(chk "$T/fenced.md")" "ok: 1 claims, 0 unverified"
eq "untagged claims pass (the tag is the author's contract)" "$(chk "$T/ok.md" | head -c2)" "ok"
eq "refuse: missing file exit" "$(rc check "$T/none-such.md")" 2
: >"$T/zero.md"; eq "refuse: empty file exit" "$(rc check "$T/zero.md")" 2
eq "refuse exit code is 1" "$(rc check "$T/notag.md")" 1
eq "pass exit code is 0" "$(rc check "$T/ok.md")" 0

# the <n> form: gh only after a passing check
: >"$T/calls"
eq "n form refused body: exit 1" "$(rc 222 "$T/notag.md")" 1
eq "n form refused body: no gh call" "$(ncalls)" 0
eq "n form unreadable body: exit 2, no gh call" "$(rc 222 "$T/none-such.md")$(ncalls)" "20"
eq "n form non-numeric: usage" "$(rc abc "$T/ok.md")" 2
eq "n form: no args: usage" "$(rc)" 2
eq "n form: too many args: usage" "$(rc 222 "$T/ok.md" x)" 2
eq "no gh call for any usage error" "$(ncalls)" 0
eq "n form passing body prints ready" "$(bash "$DIR/spec-ready.sh" 222 "$T/ok.md" 2>&1 | tail -1)" "#222 ready"
eq "n form: exactly one gh edit" "$(ncalls)" 1
eq "n form: the edit" "$(cat "$T/calls")" "GH_REPO= issue edit 222 --body-file $T/ok.md --remove-label needs-spec --add-label ready"
eq "n form repeated: the same edit again" "$(rc 222 "$T/ok.md")$(ncalls)" "02"
: >"$T/calls"; eq "WF_REPO names the repo" "$(WF_REPO=acme/w bash "$DIR/spec-ready.sh" 5 "$T/ok.md" >/dev/null 2>&1; cut -d' ' -f1 "$T/calls")" "GH_REPO=acme/w"
touch "$T/gh-fails"
eq "gh fails: exit 1 and no ready line" "$(bash "$DIR/spec-ready.sh" 222 "$T/ok.md" 2>&1 | grep -c ready)$(rc 222 "$T/ok.md")" "01"

# the dogfood fixture: the Claims table of issue 222 itself (inlined) passes
cat >"$T/self.md" <<'EOT'
## Solution
spec tags [C1] and [C6].

## Claims
| ID | Claim | Probe (run on `main`) | Observed |
|---|---|---|---|
| C1 | only aw-specify sets ready | `rg -n "add-label ready" skills` | `skills/aw-specify/SKILL.md:65` |
| C6 | both bash are 3.2 | `bash --version \| head -1` | `GNU bash, version 3.2.57(1)-release` |
EOT
eq "the issue's own table shape (escaped pipe in a probe) passes" "$(chk "$T/self.md")" "ok: 2 claims, 0 unverified"

# review findings: HTML output is not a placeholder, a placeholder is no reason, tilde fences, CRLF, usage text
body html "$HEAD
| C1 | button has a pressed state | rg -n aria-pressed src | <button aria-pressed=\"false\"> |" "[C1]"
eq "pass: unbackticked HTML as observed output" "$(chk "$T/html.md")" "ok: 1 claims, 0 unverified"
body unvph "$HEAD
| C1 | a | b | unverified: <reason> |"
eq "refuse: unverified with the template reason" "$(chk "$T/unvph.md" | cut -c1-38)" "refused: C1: unverified needs a reason"
body unvtbd "$HEAD
| C1 | a | b | unverified: TBD |"
eq "refuse: unverified: TBD" "$(chk "$T/unvtbd.md" | cut -c1-38)" "refused: C1: unverified needs a reason"
body noneph "none: <reason, 10+ characters>"
eq "refuse: none with the template reason" "$(chk "$T/noneph.md")" "refused: none: needs a real reason of 10+ characters (not a placeholder)"
body tilde "none: the spec states no old behaviour at all" '~~~
[C4] in a tilde fence
## Claims
~~~'
eq "pass: tag in a tilde fence ignored" "$(chk "$T/tilde.md" | head -c2)" "ok"
sed 's/$/\r/' "$T/ok.md" >"$T/crlf.md"
eq "pass: CRLF body" "$(chk "$T/crlf.md")" "ok: 1 claims, 0 unverified"
eq "usage text ends at the last header line" "$(bash "$DIR/spec-ready.sh" 2>&1 | tail -1 | cut -c1-12)" "Exit: 0 pass"
# the template's own example row, copied unedited, is refused (a placeholder row cannot slip through)
{ printf '## Claims\n'; sed -n '/^| ID/,/^| C1/p' "$DIR/../skills/aw-specify/spec-template.md"; } >"$T/tpl.md"
eq "the unedited template row is refused (3 cells)" "$(chk "$T/tpl.md" | wc -l | tr -d ' ')" 3

echo "spec-ready: $((n - fail))/$n passed"; [ "$fail" = 0 ]
