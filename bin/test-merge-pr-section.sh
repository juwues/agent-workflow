#!/usr/bin/env bash
# Tests for merge-pr.sh section (offline): a helper writes one PR-body section and nothing else. Run: bash bin/test-merge-pr-section.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=testkit.sh
. "$DIR/testkit.sh" # $T, isolation, pinned git, gh stub, eq
mkdir -p "$T/repo"; git -C "$T/repo" init -q; cd "$T/repo" || exit 1

# Same stub shape as test-merge-pr-defer.sh: the body is $T/body (raw); the k-th `pr view` returns $T/body.<k> when it exists.
fx_gh_stub <<'EOF2'
  "pr view 7 --json state,body")
    k=$(( $(cat "$T/views" 2>/dev/null || echo 0) + 1 )); echo "$k" >"$T/views"
    f="$T/body"; [ -f "$T/body.$k" ] && f="$T/body.$k"
    jq -n --arg s "$(cat "$T/pstate" 2>/dev/null || echo OPEN)" --rawfile b "$f" '{state: $s, body: $b}' ;;
  "pr edit 7 --body-file "*) echo edit >>"$T/edits"; cp "$5" "$T/body" ;;
EOF2

reset() { rm -f "$T"/body* "$T/views" "$T/pstate" "$T/edits"; printf "$1" >"$T/body"; cp "$T/body" "$T/body.orig"; }
section() { bash "$DIR/merge-pr.sh" section 7 "$1" "$2" >"$T/out" 2>&1; echo $?; }
has() { n=$((n + 1)); grep -qF -- "$2" "$T/out" || { fail=$((fail + 1)); echo "FAIL [$1] want '$2' in: $(cat "$T/out")"; }; }
want() { n=$((n + 1)); printf "$2" >"$T/want"; cmp -s "$T/body" "$T/want" || { fail=$((fail + 1)); echo "FAIL [$1]"; diff "$T/want" "$T/body"; }; }
ATT='🤖 Generated with [Claude Code](https://claude.com/claude-code)'
printf '## Review\nroute: reviewer · by: opus\nlows: 0\n' >"$T/review.md"
printf '## Device check\nresult: pass\n' >"$T/device.md"

# replace: only the Review block changes, Summary, Closes and attribution stay
reset "## Summary\nA.\n\nCloses #70\n\n## Review\nroute: reviewer\n- [high] x -> open\n\n## Device check\nresult: pass\n\n$ATT"
eq "replace Review" "$(section Review "$T/review.md")" 0
want "replace keeps the rest" "## Summary\nA.\n\nCloses #70\n\n## Review\nroute: reviewer · by: opus\nlows: 0\n\n## Device check\nresult: pass\n\n$ATT"

# the last section: the attribution line stays
reset "## Summary\nA.\n\nCloses #70\n\n## Review\nold\n\n$ATT"
eq "replace last section" "$(section Review "$T/review.md")" 0
want "attribution stays" "## Summary\nA.\n\nCloses #70\n\n## Review\nroute: reviewer · by: opus\nlows: 0\n\n$ATT"

# insert Device check before ## Review, else before the attribution line
reset "## Summary\nA.\n\nCloses #70\n\n## Review\nroute: reviewer\n\n$ATT"
eq "insert before Review" "$(section 'Device check' "$T/device.md")" 0
want "inserted before Review" "## Summary\nA.\n\nCloses #70\n\n## Device check\nresult: pass\n\n## Review\nroute: reviewer\n\n$ATT"
reset "## Summary\nA.\n\nCloses #70\n\n$ATT"
eq "insert before attribution" "$(section 'Device check' "$T/device.md")" 0
want "inserted before attribution" "## Summary\nA.\n\nCloses #70\n\n## Device check\nresult: pass\n\n$ATT"
reset "## Summary\nA.\nCloses #70"
eq "append, no trailing newline kept" "$(section Review "$T/review.md")" 0
want "appended" "## Summary\nA.\nCloses #70\n\n## Review\nroute: reviewer · by: opus\nlows: 0"

# a heading inside a code fence or a backtick span is not a section
reset "## Summary\n\`\`\`\n## Review\nfake\n\`\`\`\nSee \`## Review\` text\n\nCloses #70\n\n$ATT"
eq "fenced heading ignored" "$(section Review "$T/review.md")" 0
want "inserted before attribution" "## Summary\n\`\`\`\n## Review\nfake\n\`\`\`\nSee \`## Review\` text\n\nCloses #70\n\n## Review\nroute: reviewer · by: opus\nlows: 0\n\n$ATT"

# refusals write nothing
reset "## Summary\nA.\n\nCloses #70\n\n$ATT"; cp "$T/body" "$T/body.2"; printf 'changed\n' >>"$T/body.2"
eq "body changed between the reads" "$(section Review "$T/review.md")" 1
has "names the race" "changed while section ran"
eq "no edit made" "$(cat "$T/edits" 2>/dev/null | wc -l | tr -d ' ')" 0
reset "## Summary\n"; echo CLOSED >"$T/pstate"
eq "closed PR" "$(section Review "$T/review.md")" 1
reset "## Summary\nA.\n\nCloses #70\n\n## Review\nroute: pending\n\n## Review\nroute: lead · by: opus\n\n$ATT"
eq "two Review headings" "$(section Review "$T/review.md")" 1
has "names the duplicate" "more than one '## Review' heading"
eq "no edit on a duplicate" "$(cat "$T/edits" 2>/dev/null | wc -l | tr -d ' ')" 0
reset "## Summary\n"; printf 'x\n' >"$T/bad.md"
eq "file without its heading" "$(section Review "$T/bad.md")" 64

fx_done merge-pr-section
