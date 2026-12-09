#!/usr/bin/env bash
# Docs lint: the README stays a newcomer's page (size, sections, no version number that bin/lib.sh owns), its
# relative links and those of docs/vocabulary.md resolve (with their #anchors), the anchors board clients cite survive, and every skill line
# that uses an optional skill says what to do without it. Run: bash .claude/test-docs.sh
set -u
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT" || exit 1
fail=0; n=0
check() { n=$((n + 1)); if eval "$2"; then :; else fail=$((fail + 1)); echo "FAIL [$1]"; fi; }

check "README is under 12 KB ($(wc -c <README.md | tr -d ' ') bytes)" '[ "$(wc -c <README.md)" -lt 12000 ]'
for h in Quickstart Requirements "Without and with Orca" "With Orca" Install Settings Updating Troubleshooting Vocabulary; do
  check "README has the section '$h'" 'grep -qxF "## $h" README.md'
done
check "README: a 10-step walkthrough" '[ "$(grep -cE "^(10|[1-9])\. " README.md)" -ge 10 ] && grep -q "^10\. " README.md'
check "README: requirements for macOS and Linux" 'grep -q "^- macOS: " README.md && grep -q "^- Linux: " README.md'
check "README: the audience line replaced 'published as is'" 'grep -q "^For any developer" README.md && ! grep -qi "published as is" README.md'
check "README: no longer calls macOS the tested platform" '! grep -qi "tested platform" README.md'
for s in WF_MAX_WORKERS WF_PORTS WF_PROTO_PORTS ORCA_MIN ORCA_TESTED "install.sh --check" "install.sh --update"; do
  check "README names $s" 'grep -qF -- "$s" README.md'
done
for t in "No profile" CLAUDE_CONFIG_DIR "Orca below the minimum" "not logged in or too old" "Hooks not firing"; do
  check "Troubleshooting covers: $t" 'sed -n "/^## Troubleshooting/,/^## Vocabulary/p" README.md | grep -qF -- "$t"'
done
check "README: coordinator-only settings are marked" '[ "$(grep -c "^| \`WF_.*| Coord. |" README.md)" -ge 6 ] && grep -q "^| \`WF_MAX_WORKERS\` | \`3\` | Coord. |" README.md && grep -q "^| \`WF_PROTO_PORTS\` | \`3111-3119\` | |" README.md'
check "README: the glossary has five terms and links to docs/vocabulary.md" '[ "$(sed -n "/^## Vocabulary/,/^Every term/p" README.md | grep -c "^- \*\*")" = 5 ] && grep -qF "](docs/vocabulary.md)" README.md'
# the supported versions live in bin/lib.sh alone: the docs name the constants, not their values
. bin/lib.sh
for v in "$GH_MIN" "$ORCA_MIN" "$ORCA_TESTED"; do
  [ -n "$v" ] || { n=$((n + 1)); fail=$((fail + 1)); echo "FAIL [bin/lib.sh sets no GH_MIN/ORCA_MIN/ORCA_TESTED value]"; continue; }
  check "no doc repeats the version $v of bin/lib.sh" '! grep -nF -- "$v" README.md CHANGELOG.md docs/releasing.md docs/vocabulary.md'
done
# every setting settings.sh reports is in the README table, and the defaults shown there are lib.sh's
wf_defaults
for s in $WF_SETTINGS; do
  case $s in WF_INSTALL_* | WF_INSTALLED_REV) continue ;; esac
  check "README settings table names $s" 'sed -n "/^## Settings/,/^## Updating/p" README.md | grep -qF -- "\`$s\`"'
done
for s in WF_MODEL_DEFAULT WF_MODEL_FAST WF_MODEL_STRONG WF_MODEL_HEAVY WF_MAX_WORKERS WF_PORTS WF_DIGEST_CAP WF_NO_WAIT_CI WF_PROTO_PORTS WF_COMMENT_CAP WF_PHASE_LABELS WF_PR_ATTRIBUTION WF_SPRINT; do
  eval "v=\$$s"
  check "README shows the default of $s ($v)" 'grep -qF -- "| \`$s\` | \`$v\` |" README.md'
done

# anchors a board client may cite: they stay in the README (pointing at the contract) and exist in the contract
for a in phases comment-markers; do
  check "README keeps the anchor #$a" 'grep -qF "<a id=\"$a\"></a>" README.md'
  check "docs/contract.md has the anchor #$a" 'grep -qF "<a id=\"$a\"></a>" docs/contract.md'
  check "README points #$a at the contract" 'grep -qF "](docs/contract.md#$a)" README.md'
done
check "README still has #settings and #vocabulary" 'grep -qx "## Settings" README.md && grep -qx "## Vocabulary" README.md'

# relative links and images resolve
links() { grep -oE '\]\([^)#: ]+(#[^)]*)?\)|(src|srcset)="[^":]+"' "$1" | sed -E 's/^\]\(//; s/^(src|srcset)="//; s/[)"]$//; s/#.*//'; }
for f in README.md docs/vocabulary.md; do
  d=$(dirname "$f")
  while IFS= read -r l; do
    [ -n "$l" ] || continue
    check "$f: link target exists: $l" '[ -e "$d/$l" ]'
  done < <(links "$f" | sort -u)
done
# #fragments of those links (and in-page ](#x) links) name a heading (GitHub's slug) or an <a id> of the target file
anchors() { # anchors <md file>...: one "<file>: <link>" line per link whose #fragment the target Markdown file lacks
  python3 -I - "$@" <<'PY'
import os, re, sys
def slugs(path):
    out, seen, fence = set(), {}, False
    for line in open(path, encoding="utf-8"):
        if re.match(r"\s*(```|~~~)", line):
            fence = not fence
            continue
        if fence:
            continue
        out.update(re.findall(r'<a\s+(?:id|name)="([^"]+)"', line))
        m = re.match(r"#{1,6}\s+(.*?)\s*#*\s*$", line)
        if not m:
            continue
        t = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", m.group(1))  # a link's text only
        t = re.sub(r"<[^>]+>", "", t).lower()
        t = re.sub(r"[^\w\- ]", "", t).replace(" ", "-")
        k = seen.get(t, 0); seen[t] = k + 1
        out.add(t if k == 0 else "%s-%d" % (t, k))
    return out
for f in sys.argv[1:]:
    text = open(f, encoding="utf-8").read()
    text = re.sub(r"(?ms)^\s*(```|~~~).*?^\s*\1", "", text)
    for target, frag in re.findall(r"\]\(([^)#: ]*)#([^)\s]+)\)", text):
        dest = os.path.normpath(os.path.join(os.path.dirname(f), target)) if target else f
        if dest.endswith(".md") and os.path.isfile(dest) and frag not in slugs(dest):
            print("%s: %s#%s" % (f, target, frag))
PY
}
miss=$(anchors README.md docs/vocabulary.md) || miss="${miss:+$miss }(the anchor check failed to run)"
check "every #anchor of README.md and docs/vocabulary.md exists${miss:+: $miss}" '[ -z "$miss" ]'
# the anchor check catches what it guards (a fixture: a missing heading, a renamed one, a duplicate's suffix, <a id>)
FX=$(mktemp -d); mkdir -p "$FX/docs"
printf '# Title\n\n## Set up `gh` (Linux)\n\n## Notes\n\n## Notes\n\n<a id="kept"></a>\n\n```\n## Not a heading\n```\n' >"$FX/docs/t.md"
printf '[a](docs/t.md#set-up-gh-linux) [b](docs/t.md#notes-1) [c](docs/t.md#kept) [d](#self)\n\n## Self\n' >"$FX/ok.md"
printf '[a](docs/t.md#setup) [b](docs/t.md#notes-2) [c](docs/t.md#not-a-heading) [d](#nowhere)\n' >"$FX/bad.md"
check "anchor check: a fixture with good anchors passes" '[ -z "$(cd "$FX" && anchors ok.md)" ]'
check "anchor check: four broken anchors are found" '[ "$(cd "$FX" && anchors bad.md | wc -l | tr -d " ")" = 4 ]'
rm -rf "$FX"
check "docs/vocabulary.md holds the term table" 'grep -q "^| Term | Meaning |" docs/vocabulary.md && grep -q "^| Coordination log |" docs/vocabulary.md'

# optional skills: every skill line that names one carries the fallback; /wayfinder is named nowhere
OPT='/ui-canvas|[Ii]mpeccable|harvesting-session-knowledge'
miss=$(grep -rnE --include='*.md' -- "$OPT" skills reference/coordination.md | grep -v '(if installed; otherwise ' || :)
check "every optional-skill mention in skills/ and the coordination rules has '(if installed; otherwise …)'${miss:+: $miss}" '[ -z "$miss" ]'
check "the lint finds the mentions it guards" '[ "$(grep -rnE --include="*.md" -- "$OPT" skills reference/coordination.md | wc -l)" -ge 3 ]'
check "no /wayfinder anywhere" '! grep -rnqi --exclude-dir=.git --exclude=test-generic.sh --exclude=test-docs.sh wayfinder .'

# skill listing: Claude Code's always-loaded skill list has a budget, so the aw-* descriptions stay short (each at most
# DESC_MAX characters, all together at most DESC_TOTAL, quotes counted); a typed /aw-build runs on the default tier
DESC_MAX=240 DESC_TOTAL=1700
desc_len() { awk '/^description:/{sub(/^description: */,""); print length($0); exit}' "$1"; }
desc_over() { # desc_over <SKILL.md>...: one "<file> <length>" line per description over DESC_MAX
  local f l; for f in "$@"; do l=$(desc_len "$f"); [ "${l:-0}" -le "$DESC_MAX" ] || echo "$f $l"; done
}
over=$(desc_over skills/aw-*/SKILL.md)
check "every aw-* description is at most $DESC_MAX characters${over:+: $over}" '[ -z "$over" ]'
total=0; for f in skills/aw-*/SKILL.md; do total=$((total + $(desc_len "$f"))); done
check "the aw-* descriptions are at most $DESC_TOTAL characters together ($total)" '[ "$total" -le "$DESC_TOTAL" ]'
FX=$(mktemp -d)
printf -- '---\nname: x\ndescription: %s\n---\n' "$(printf 'a%.0s' $(seq 1 $((DESC_MAX + 1))))" >"$FX/long.md"
printf -- '---\nname: x\ndescription: %s\n---\n' "$(printf 'a%.0s' $(seq 1 $DESC_MAX))" >"$FX/ok.md"
check "the length check finds a description one character over" '[ "$(desc_over "$FX/long.md" "$FX/ok.md")" = "$FX/long.md $((DESC_MAX + 1))" ]'
rm -rf "$FX"
check "aw-build's frontmatter sets model: sonnet" 'sed -n "2,/^---$/p" skills/aw-build/SKILL.md | grep -qx "model: sonnet"'
check "no skill runs in a forked context (its model would cap a heavy-tier lead)" '! grep -lx "context: fork" skills/*/SKILL.md'

echo "docs: $((n - fail))/$n passed"
[ "$fail" = 0 ]
