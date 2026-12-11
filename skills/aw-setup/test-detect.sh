#!/usr/bin/env bash
# Tests for detect.sh on fixture repos with a stub gh. Run: bash skills/aw-setup/test-detect.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export WF_GLOBAL_SETTINGS="$T/no-global-settings.sh" # never the real ~/.claude settings
unset WF_REPO
fail=0; n=0
check() { n=$((n + 1)); if eval "$2"; then :; else fail=$((fail + 1)); echo "FAIL [$1]"; fi; }
has() { grep -qxF "$1" "$T/out"; }
mkdir -p "$T/bin"
printf '#!/usr/bin/env bash\necho "$*" >>"%s/calls"\nexit 1\n' "$T" >"$T/bin/gh"; chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"

W="$T/web"; mkdir -p "$W/.github/workflows" "$W/src"; git -C "$W" init -q
git -C "$W" remote add origin https://github.com/acme/web.git
cat >"$W/package.json" <<'J'
{"scripts": {"verify": "x", "dev": "vite", "test": "vitest"}, "dependencies": {"react": "^19"}}
J
touch "$W/package-lock.json" "$W/playwright.config.ts" "$W/.github/workflows/ci.yml" "$W/CLAUDE.md" "$W/src/App.tsx"
git -C "$W" add -A
(cd "$W" && bash "$DIR/detect.sh") >"$T/out"; rc=$?
check "web: exit 0 with gh failing" '[ $rc = 0 ]'
for want in "repo: acme/web" "pm: npm" "lockfile: package-lock.json" "script.verify: npm run verify" "script.dev: npm run dev" \
  "e2e: playwright" "ci.workflow: .github/workflows/ci.yml" "doc: CLAUDE.md" "ui: yes" "profile: absent" "config: absent" "gh: unavailable" "issue_statuses: unknown"; do
  check "web: $want" 'has "$want"'
done

check "web: dev_script is the raw dev script" 'has "dev_script: vite"'
M="$T/multi"; mkdir -p "$M"; git -C "$M" init -q
printf '{"scripts": {"dev":  "concurrently \\"npm:api\\"\\n  \\"vite --port 5173\\"", "test": "x"}}\n' >"$M/package.json"
(cd "$M" && bash "$DIR/detect.sh" --no-gh) >"$T/out"
check "multi: dev_script on one line, quotes kept" 'has "dev_script: concurrently \"npm:api\" \"vite --port 5173\""'
printf '{"scripts": {"test": "x"}}\n' >"$M/package.json"
(cd "$M" && bash "$DIR/detect.sh" --no-gh) >"$T/out"
check "no dev script: no dev_script key" '! grep -q "^dev_script:" "$T/out"'
printf '{"scripts": {"dev": 5}}\n' >"$M/package.json"
(cd "$M" && bash "$DIR/detect.sh" --no-gh) >"$T/out"
check "a dev script that is not a string: no dev_script key" '! grep -q "^dev_script:" "$T/out"'

printf '{"scripts": "build"}\n' >"$M/package.json"
(cd "$M" && bash "$DIR/detect.sh" --no-gh) >"$T/out" 2>"$T/err"
check "scripts that is not an object: no traceback, no dev_script" '[ ! -s "$T/err" ] && ! grep -q "^dev_script:" "$T/out"'

printf '[]\n' >"$M/package.json"
(cd "$M" && bash "$DIR/detect.sh" --no-gh) >"$T/out" 2>"$T/err"
check "package.json that is not an object: no traceback" '[ ! -s "$T/err" ]'

S="$T/sh"; mkdir -p "$S/.claude"; git -C "$S" init -q
printf "echo hi\\n" >"$S/run.sh"; mkdir -p "$S/docs"; touch "$S/.claude/issue-workflow.md" "$S/docs/diagram.html"; git -C "$S" add -A
rm -f "$T/calls"
(cd "$S" && bash "$DIR/detect.sh" --no-gh) >"$T/out"
for want in "pm: none" "ui: no" "profile: present" "e2e: none" "repo: none"; do check "shell: $want" 'has "$want"'; done
check "no changelog: no changelog key" '! grep -q "^changelog:" "$T/out"'
printf '# Changelog\n\n## [Unreleased]\n\n### Added\n' >"$S/CHANGELOG.md"
(cd "$S" && bash "$DIR/detect.sh" --no-gh) >"$T/out"
check "keep-a-changelog: changelog fact" 'has "changelog: keep-a-changelog"'
printf '# Changes\n\nv1\n' >"$S/CHANGELOG.md"
(cd "$S" && bash "$DIR/detect.sh" --no-gh) >"$T/out"
check "plain changelog: no changelog key" '! grep -q "^changelog:" "$T/out"'
rm -f "$T/calls"; (cd "$S" && bash "$DIR/detect.sh" --no-gh) >"$T/out"
check "no-gh: gh never called" '[ ! -f "$T/calls" ]'
check "no-gh: no gh line" '! grep -q "^gh:" "$T/out"'

# issue_statuses: a stub gh that answers the planningStatuses count
for pair in "2:yes" "0:no" "x:unknown"; do
  printf '#!/usr/bin/env bash\ncase "$*" in "auth status"*) exit 0 ;; "api graphql"*) echo %s ;; *) exit 1 ;; esac\n' "${pair%%:*}" >"$T/bin/gh"
  (cd "$W" && bash "$DIR/detect.sh") >"$T/out"
  check "issue_statuses ${pair%%:*} -> ${pair#*:}" 'has "issue_statuses: ${pair#*:}"'
done
(cd "$S" && bash "$DIR/detect.sh" --no-gh) >"$T/out"; check "no-gh: issue_statuses unknown" 'has "issue_statuses: unknown"'

echo "$((n - fail))/$n passed"
[ "$fail" = 0 ]
