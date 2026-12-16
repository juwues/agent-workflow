#!/usr/bin/env bash
# Tests for spec.sh. Run: bash skills/aw-coordinate/test-spec.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export WF_GLOBAL_SETTINGS="$T/no-global-settings.sh" # never the real ~/.claude settings
unset WF_REPO # a caller's repo override (merge-pr.sh prep sets it) would beat the fixture's origin
export WF_PROTO_DIR="$T/proto-serve" # never the real prototype-server registry
mkdir -p "$T/bin" "$T/repo/.claude" "$T/ledger"; git -C "$T/repo" init -q
cat >"$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  "issue view"*"-R other/repo"*) echo "Title of other/repo" ;;
  "issue view"*) if [ -f "$TITLE_FILE" ]; then cat "$TITLE_FILE"; else echo "Fix the thing"; fi ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"; export TITLE_FILE="$T/title"
cd "$T/repo" || exit 1
echo 'WF_PORTS=39101-39103' >.claude/issue-workflow.sh
git remote add origin https://github.com/acme/widgets.git

fail=0; n=0
check() { n=$((n + 1)); if eval "$2"; then :; else fail=$((fail + 1)); echo "FAIL [$1]"; fi; }

out=$(bash "$DIR/spec.sh" lead 7 --tier Standard --ledger "$T/ledger" 2>&1); rc=$?
check "lead exits 0" '[ $rc = 0 ]'
check "lead first line" 'printf "%s" "$out" | head -1 | grep -q "^Issue #7: Fix the thing. Stage: lead. Tier: Standard"'
for want in "/aw-specify 7" "/aw-build 7" "merge-pr.sh route" "## Review" "READY #7" "PARKED #7" "model: opus" "decide.sh log 7"; do
  check "lead contains $want" 'printf "%s" "$out" | grep -qF -- "$want"'
done
check "decide.sh calls carry WF_REPO (workers run them outside a checkout)" 'printf "%s" "$out" | grep -qF "\`WF_REPO=acme/widgets ~/.claude/agent-workflow/bin/decide.sh record 7 <file>\`" && printf "%s" "$out" | grep -qF "\$(WF_REPO=acme/widgets ~/.claude/agent-workflow/bin/decide.sh log --path 7)"'
oc=$(bash "$DIR/spec.sh" fix 9 --repo other/repo --no-port --ledger "$T/ledger" 2>&1)
check "--repo reaches the title lookup" 'printf "%s" "$oc" | head -1 | grep -qF "Issue #9: Title of other/repo."'
check "--repo beats origin for decide.sh" 'printf "%s" "$oc" | grep -qF "WF_REPO=other/repo ~/.claude/agent-workflow/bin/decide.sh" && ! printf "%s" "$oc" | grep -qF "WF_REPO=acme/widgets"'
lr=$(bash "$DIR/spec.sh" lead 9 --repo other/repo --no-port --ledger "$T/ledger" 2>&1)
check "--repo reaches the lead's helper briefs (review and delta-review)" 'printf "%s" "$lr" | grep -qF -- "/ledger --repo other/repo --pr <pr> --wt" && printf "%s" "$lr" | grep -qF -- "spec.sh delta-review … --repo other/repo"'
check "no --repo in helper briefs when the issue is in the run repo" '! printf "%s" "$out" | grep -qF -- " --repo "'
check "no unfilled placeholder" '! printf "%s" "$out" | grep -Eq "\{\{[A-Z_]+\}\}"'
p1=$(printf '%s' "$out" | sed -n 's/^PORT=//p')
check "port assigned" '[ -n "$p1" ]'
out2=$(bash "$DIR/spec.sh" design 8 --ledger "$T/ledger" 2>&1)
p2=$(printf '%s' "$out2" | sed -n 's/^PORT=//p')
check "design spec names the preview port" 'printf "%s" "$out2" | grep -Eq "preview port 31(1[1-9])"'
check "second port differs" '[ -n "$p2" ] && [ "$p1" != "$p2" ]'
check "reservation recorded" 'grep -q "^$p1 #7 lead" "$T/ledger/ports"'
bash "$DIR/spec.sh" release-port "$p1" --ledger "$T/ledger"
check "release drops reservation" '! grep -q "^$p1 " "$T/ledger/ports"'

# #146: a coordinator settles several workers in one turn, so releases (and reserves) run in parallel: nothing may stay
PL="$T/pl"; mkdir -p "$PL"; bad=0
diag() { echo "      round $round: ports=[$(tr '\n' ';' <"$PL/ports")] err=[$(head -c 300 "$PL/err" 2>/dev/null | tr '\n' ';')] dir=[$(ls -A "$PL" | tr '\n' ' ')]" >&2; }
for round in 1 2 3 4 5 6 7 8 9 10; do
  : >"$PL/ports"; for p in 39301 39302 39303 39304 39305 39306; do echo "$p #1 lead" >>"$PL/ports"; done
  for p in 39301 39302 39303 39304 39305 39306; do bash "$DIR/spec.sh" release-port $p --ledger "$PL" 2>>"$PL/err" & done; wait
  [ ! -s "$PL/ports" ] && [ ! -s "$PL/err" ] || { bad=$((bad + 1)); diag; }; : >"$PL/err"
done
check "parallel release-port: 10 rounds of 6 leave nothing and print no error" '[ $bad = 0 ]'
check "release leaves no lock or tmp file behind" '[ ! -e "$PL/ports.lock" ] && [ -z "$(ls "$PL" | grep "^ports\." )" ]'
: >"$PL/ports"; bad=0
for round in 1 2 3 4 5; do
  : >"$PL/ports"; for i in 1 2 3 4; do WF_PORTS=39201-39208 bash "$DIR/spec.sh" lead 5$i --ledger "$PL" >/dev/null 2>&1 & done; wait
  [ "$(awk '{print $1}' "$PL/ports" | sort -u | wc -l | tr -d ' ')" = 4 ] || { bad=$((bad + 1)); diag; }
done
check "parallel reserves hand out distinct ports" '[ $bad = 0 ]'
printf '39301 #1 lead\n' >"$PL/ports"; err=$(bash "$DIR/spec.sh" release-port 39399 --ledger "$PL" 2>&1 >/dev/null); rc=$?
check "release of an unreserved port: exit 0, says nothing was freed, file untouched" '[ $rc = 0 ] && printf "%s" "$err" | grep -q "no reservation for port 39399" && grep -q "^39301 " "$PL/ports"'
err=$(bash "$DIR/spec.sh" release-port 39301 --ledger "$T/no-such-ledger" 2>&1); rc=$?
check "release against a missing ledger dir: exit 64, no dir created" '[ $rc = 64 ] && [ ! -e "$T/no-such-ledger" ] && printf "%s" "$err" | grep -q "does not exist"'
echo 999999 >"$PL/ports.lock"
SECONDS=0; bash "$DIR/spec.sh" release-port 39301 --ledger "$PL" 2>/dev/null; rc=$?
check "a lock left by a dead process does not block" '[ $rc = 0 ] && [ $SECONDS -lt 5 ] && [ ! -s "$PL/ports" ]'
# several waiters against one dead holder's lock: one takes it over at a time, every entry is freed
bad=0
for round in 1 2 3 4 5; do
  rm -f "$PL/ports.lock" "$PL/ports.lock.take"; echo 999999 >"$PL/ports.lock"
  : >"$PL/ports"; for p in 39301 39302 39303 39304 39305 39306; do echo "$p #1 lead" >>"$PL/ports"; done
  for p in 39301 39302 39303 39304 39305 39306; do bash "$DIR/spec.sh" release-port $p --ledger "$PL" 2>>"$PL/err" >/dev/null & done; wait
  [ ! -s "$PL/ports" ] && [ ! -s "$PL/err" ] && [ ! -e "$PL/ports.lock" ] || { bad=$((bad + 1)); diag; }; : >"$PL/err"
done
check "parallel waiters against a dead holder's lock: all freed, no error, lock gone" '[ $bad = 0 ]'
# a waiter that gives up after the timeout goes on without the lock and never removes the live holder's lock
sleep 30 & holder=$!; echo $holder >"$PL/ports.lock"; printf '39301 #1 lead\n' >"$PL/ports"
err=$(WF_LOCK_TRIES=10 bash "$DIR/spec.sh" release-port 39301 --ledger "$PL" 2>&1 >/dev/null); rc=$?
check "lock timeout: warns, frees, and leaves the live holder's lock alone" '[ $rc = 0 ] && printf "%s" "$err" | grep -q "going on without it" && [ -f "$PL/ports.lock" ] && [ ! -s "$PL/ports" ]'
kill $holder 2>/dev/null; rm -f "$PL/ports.lock"

# swap-port (#177): a reserved port taken by a foreign listener after assignment: a fresh, probed port under the same tag
SL="$T/swap-ledger"; mkdir -p "$SL"; printf '39101 #7 lead\n39199 #8 lead\n' >"$SL/ports"
python3 "$DIR/../../bin/dummy-server.py" 39102 >/dev/null 2>&1 & lis=$!
for _ in $(seq 50); do lsof -nP -tiTCP:39102 -sTCP:LISTEN >/dev/null 2>&1 && break; sleep 0.1; done
sw=$(bash "$DIR/spec.sh" swap-port 39101 --ledger "$SL" 2>&1); rc=$?
check "swap-port skips a listening port, prints the fresh one, keeps the old line" '[ $rc = 0 ] && [ "$sw" = 39103 ] && grep -q "^39103 #7 lead swap-of 39101$" "$SL/ports" && grep -q "^39101 #7 lead$" "$SL/ports"'
before=$(cat "$SL/ports")
err=$(bash "$DIR/spec.sh" swap-port 39101 --ledger "$SL" 2>&1); rc=$?
check "swap-port with no free port: exit 3, nothing changed" '[ $rc = 3 ] && printf "%s" "$err" | grep -q "no free port" && [ "$(cat "$SL/ports")" = "$before" ]'
kill $lis 2>/dev/null; wait $lis 2>/dev/null
sw2=$(bash "$DIR/spec.sh" swap-port 39103 --ledger "$SL" 2>&1); rc=$?
check "a repeated swap reserves one more port under the first port's root" '[ $rc = 0 ] && [ "$sw2" = 39102 ] && grep -q "^39102 #7 lead swap-of 39101$" "$SL/ports"'
err=$(bash "$DIR/spec.sh" swap-port 39150 --ledger "$SL" 2>&1); rc=$?
check "swap-port of an unreserved port: exit 64, nothing changed" '[ $rc = 64 ] && printf "%s" "$err" | grep -q "no reservation for port 39150" && [ "$(grep -c . "$SL/ports")" = 4 ]'
err=$(bash "$DIR/spec.sh" swap-port 39101 --ledger "$T/no-such-swap-ledger" 2>&1); rc=$?
check "swap-port with a missing ledger dir: exit 64, dir not created" '[ $rc = 64 ] && [ ! -e "$T/no-such-swap-ledger" ]'
err=$(bash "$DIR/spec.sh" swap-port x1 --ledger "$SL" 2>&1); rc=$?
check "swap-port of a non-number: exit 64" '[ $rc = 64 ]'
bash "$DIR/spec.sh" release-port 39101 --ledger "$SL" >/dev/null 2>&1
check "release of the original frees its swapped ports too, keeps the other tag" '[ "$(cat "$SL/ports")" = "39199 #8 lead" ]'
printf '39101 #7 lead\n39102 #7 lead swap-of 39101\n' >"$SL/ports"; bash "$DIR/spec.sh" release-port 39102 --ledger "$SL" >/dev/null 2>&1
check "release of a swapped port frees only that one" '[ "$(cat "$SL/ports")" = "39101 #7 lead" ]'
printf '39101 #7 lead\n\n39103 #9 lead\n' >"$SL/ports"; bash "$DIR/spec.sh" release-port 39101 --ledger "$SL" >/dev/null 2>&1
check "release with a blank line in the file keeps every other reservation" 'grep -q "^39103 #9 lead$" "$SL/ports" && ! grep -q "^39101 " "$SL/ports"'
printf '39101 #7 lead\n39102 #7 lead\n' >"$SL/ports"; bash "$DIR/spec.sh" release-port 39101 --ledger "$SL" >/dev/null 2>&1
check "release keeps another reservation of the same tag that is no swap" '[ "$(cat "$SL/ports")" = "39102 #7 lead" ]'

out3=$(bash "$DIR/spec.sh" review 9 --pr 42 --wt /x/wt --model opus --no-port --ledger "$T/ledger" 2>&1)
check "review writes only ## Review" 'printf "%s" "$out3" | grep -qF "write only the \`## Review\` section"'
check "review has by line" 'printf "%s" "$out3" | grep -qF "by: opus"'
check "review names PR and worktree" 'printf "%s" "$out3" | grep -qF "PR #42" && printf "%s" "$out3" | grep -qF "/x/wt"'
check "no-port gives no PORT line" '! printf "%s" "$out3" | grep -q "^PORT="'

# Model tiers come from the settings (defaults sonnet / opus / haiku; review and delta-review default to the strong tier).
out7=$(bash "$DIR/spec.sh" review 9 --pr 42 --wt /x --no-port --ledger "$T/ledger" 2>&1)
check "review defaults to strong" 'printf "%s" "$out7" | grep -qF "by: opus"'
out7d=$(bash "$DIR/spec.sh" delta-review 9 --pr 42 --wt /x --no-port --ledger "$T/ledger" 2>&1)
check "delta-review defaults to strong" 'printf "%s" "$out7d" | grep -qF "by: opus"'
out7f=$(bash "$DIR/spec.sh" delta-review 9 --pr 42 --wt /x --no-port --model claude-fable-5-2 --ledger "$T/ledger" 2>&1)
check "--model takes a full model ID (heavy tier)" 'printf "%s" "$out7f" | grep -qF "by: claude-fable-5-2"'
printf 'WF_MODEL_STRONG=fable\nWF_MODEL_FAST=sonnet\n' >"$WF_GLOBAL_SETTINGS"
out8=$(bash "$DIR/spec.sh" lead 15 --no-port --ledger "$T/ledger" 2>&1)
check "lead names the strong tier" 'printf "%s" "$out8" | grep -qF "model: fable" && ! printf "%s" "$out8" | grep -qF "model: opus"'
check "lead names the fast tier" 'printf "%s" "$out8" | grep -qF "model: sonnet" && ! printf "%s" "$out8" | grep -qF "haiku"'
out9=$(bash "$DIR/spec.sh" review 9 --pr 42 --wt /x --no-port --ledger "$T/ledger" 2>&1)
check "review respects the global strong tier" 'printf "%s" "$out9" | grep -qF "by: fable"'
out10=$(bash "$DIR/spec.sh" review 9 --pr 42 --wt /x --no-port --model sonnet --ledger "$T/ledger" 2>&1)
check "--model still wins" 'printf "%s" "$out10" | grep -qF "by: sonnet"'
rm -f "$WF_GLOBAL_SETTINGS"

echo "extra note for #10" >"$T/extra.md"
out4=$(bash "$DIR/spec.sh" fix 10 --pr 43 --wt /y --ledger "$T/ledger" --extra "$T/extra.md" 2>&1)
check "extra appended" 'printf "%s" "$out4" | grep -qF "extra note for #10"'

mkdir -p "$T/Application Support"; echo "spaced note for #10" >"$T/Application Support/n.md"; echo "stray" >"$T/Application"
out4b=$(cd "$T" && bash "$DIR/spec.sh" fix 10 --pr 43 --wt /y --ledger "$T/ledger" --extra "$T/Application Support/n.md" --extra "$T/extra.md" 2>&1)
check "an --extra path with a space stays one file (and a second --extra is appended)" 'printf "%s" "$out4b" | grep -qF "spaced note for #10" && printf "%s" "$out4b" | grep -qF "extra note for #10" && ! printf "%s" "$out4b" | grep -qF stray'

bash "$DIR/spec.sh" lead 10 --ledger "$T/ledger" --extra "$T/missing.md" >"$T/o" 2>"$T/err"; rc=$?
check "missing --extra file: exit 64, names it, no spec" '[ $rc = 64 ] && grep -q "missing.md" "$T/err" && [ ! -s "$T/o" ]'

bash "$DIR/spec.sh" lead 10 --ledger "$T/ledger" --extra >/dev/null 2>&1; rc=$?
check "a trailing --extra is a usage error (64), not an unbound variable" '[ $rc = 64 ]'

out5=$(bash "$DIR/spec.sh" lead 13 --interactive --ledger "$T/ledger" 2>&1)
check "interactive routes questions through ask" 'printf "%s" "$out5" | grep -qF "Interactive issue"'
check "interactive drops no-questions line" '! printf "%s" "$out5" | grep -qF "No questions to the user."'
out6=$(bash "$DIR/spec.sh" design 14 --no-port --ledger "$T/ledger" 2>&1)
check "design default branch is proto" 'printf "%s" "$out6" | grep -qF "proto/14-"'

echo 'WF_PORTS=39101-39101' >.claude/issue-workflow.sh
bash "$DIR/spec.sh" lead 11 --ledger "$T/ledger2" >/dev/null 2>&1
bash "$DIR/spec.sh" lead 12 --ledger "$T/ledger2" >/dev/null 2>"$T/err"; rc=$?
check "no free port exits 3" '[ $rc = 3 ] && grep -q "no free port" "$T/err"'

bash "$DIR/spec.sh" bogus 1 --ledger "$T/ledger" >/dev/null 2>&1; rc=$?
check "unknown stage exits 64" '[ $rc = 64 ]'

out7=$(cd "$T" && WF_REPO=zed/other bash "$DIR/spec.sh" lead 15 --no-port --ledger "$T/ledger" 2>&1)
check "WF_REPO env wins in the spec" 'printf "%s" "$out7" | grep -qF "WF_REPO=zed/other ~/.claude"'

# --runner subagent: the same stage rules as a brief for a Claude Code subagent (subagent-mode.md); no Orca mechanics
for st in lead sprint harden design review delta-review fix; do
  o=$(bash "$DIR/spec.sh" "$st" 21 --runner subagent --branch feat/21-x --pr 42 --no-port --ledger "$T/ledger" 2>&1); rc=$?
  check "subagent $st: exit 0" '[ $rc = 0 ]'
  check "subagent $st: no unfilled placeholder" '! printf "%s" "$o" | grep -Eq "\{\{[A-Z_]+\}\}"'
  check "subagent $st: names neither the orca CLI, worker_done nor ask" '! printf "%s" "$o" | grep -Eq "(^|[^A-Za-z])orca([^A-Za-z]|$)|worker_done|\`ask\`|--outcome|Stop hook|--report-path"'
  check "subagent $st: starts with wt.sh init on its branch" 'printf "%s" "$o" | grep -qF "Your first command: \`~/.claude/skills/aw-coordinate/wt.sh init feat/21-x\`"'
  check "subagent $st: wt.sh init gets a timeout for the worktree setup" 'printf "%s" "$o" | grep -qF "wt.sh init feat/21-x\`, with the Bash tool'"'"'s \`timeout: 600000\`"'
  check "subagent $st: pushes before its final message" 'printf "%s" "$o" | grep -qF "commit and push the branch"'
  check "subagent $st: parks with a final message" 'printf "%s" "$o" | grep -qF "end with a final message starting \`PARKED #21 D<k>\`"'
  # the stage rules are the same text for both runners: every line that holds no runner phrase is identical
  oo=$(bash "$DIR/spec.sh" "$st" 21 --branch feat/21-x --pr 42 --no-port --ledger "$T/ledger" 2>&1)
  same=$(printf '%s\n' "$oo" | grep -Ev "worker_done|\`ask\`|git branch -m|worker-stop" | grep -Fxvc -f <(printf '%s\n' "$o"))
  check "subagent $st: shares every rule line without a runner phrase with the Orca spec (differing: $same)" '[ "$same" = 0 ]'
done
os=$(bash "$DIR/spec.sh" lead 21 --runner subagent --branch feat/21-x --no-port --ledger "$T/ledger" 2>&1)
for want in "final message starting \`READY #21 PR <url> route=<lead|reviewer>\`" "\`FAILED #21: <reason>\`" "stop with final message \`ROUTED #21 needs-design\`" "on the branch \`feat/21-x\` that \`wt.sh init\` set" "/aw-specify 21" "merge-pr.sh route" "route: lead · by: <your model>"; do
  check "subagent lead contains $want" 'printf "%s" "$os" | grep -qF -- "$want"'
done
check "subagent review reports REVIEWED" 'bash "$DIR/spec.sh" review 21 --runner subagent --branch feat/21-x --pr 42 --no-port --ledger "$T/ledger" | grep -qF "final message starting \`REVIEWED #21 PR #42 open=<count>\`"'
check "subagent fix reports FIXED" 'bash "$DIR/spec.sh" fix 21 --runner subagent --branch feat/21-x --pr 42 --no-port --ledger "$T/ledger" | grep -qF "final message starting \`FIXED #21 PR #42\`"'
oi=$(bash "$DIR/spec.sh" lead 21 --runner subagent --branch feat/21-x --interactive --no-port --ledger "$T/ledger" 2>&1)
check "subagent interactive: every choice parks" 'printf "%s" "$oi" | grep -qF "becomes a decision request, one-way or not" && ! printf "%s" "$oi" | grep -qF "preamble"'
ob=$(bash "$DIR/spec.sh" lead 21 --runner subagent --branch feat/21-x --batch 22,23 --ledger "$T/ledger3" 2>&1)
check "subagent batch and port lines are kept" 'printf "%s" "$ob" | grep -qF "also #22, #23" && printf "%s" "$ob" | grep -q "^PORT=39101$"'
# the design gate is the profile's, sized by the change's tier; the brief names no tool (#138)
for rn in orca subagent; do
  og=$(bash "$DIR/spec.sh" lead 21 --runner $rn --branch feat/21-x --no-port --ledger "$T/ledger" 2>&1)
  check "$rn lead: the design gate is the profile's, by tier" 'printf "%s" "$og" | grep -qF "Design gate: <full|light> · <why> · <result>" && printf "%s" "$og" | grep -qF "\"gate (light)\""'
  check "$rn lead: the brief names no design tool" '! printf "%s" "$og" | grep -qiF "impeccable"'
done
bash "$DIR/spec.sh" lead 21 --runner subagent --no-port --ledger "$T/ledger" >"$T/o" 2>"$T/err"; rc=$?
check "subagent without --branch: exit 64, names the flag, no brief" '[ $rc = 64 ] && grep -q -- "--branch" "$T/err" && [ ! -s "$T/o" ]'
bash "$DIR/spec.sh" lead 21 --runner cloud --branch b --no-port --ledger "$T/ledger" >/dev/null 2>&1; rc=$?
check "unknown runner: exit 64" '[ $rc = 64 ]'
# the default runner is Orca, and its spec keeps every Orca phrase (the template only moved them into phrase lines)
od=$(bash "$DIR/spec.sh" lead 21 --no-port --ledger "$T/ledger" 2>&1)
check "the orca runner (--runner orca) is the default" '[ "$od" = "$(bash "$DIR/spec.sh" lead 21 --runner orca --no-port --ledger "$T/ledger" 2>&1)" ]'
for want in "then park: worker_done --outcome succeeded, body starting \`PARKED #21 D<k>\`, worktree left as is. Never merge. Never end your turn while" "A Stop hook blocks ending your turn once without \`worker_done\`" "continue; no \`ask\` to the coordinator. A route to \`needs-design\`: stop with worker_done body \`ROUTED #21 needs-design\`." "in this worktree: first \`git branch -m the profile" "A rebase after the first push needs a force-push: \`ask\` the coordinator, workers cannot. Pass longer findings or context as a file path (--report-path), not pasted into messages. The guard hook" "5. worker_done --outcome succeeded with a body starting \`READY #21 PR <url> route=<lead|reviewer>\`" "name them in \`worker_done\`; the coordinator files them" "Constraints: follow CLAUDE.md"; do
  check "orca lead keeps: $(printf '%s' "$want" | cut -c1-50)" 'printf "%s" "$od" | grep -qF -- "$want"'
done
check "the phrase lines themselves never reach a spec" '! printf "%s\n%s" "$od" "$os" | grep -Eq "^(START|PARK|TURN|REBASE|FINDINGS|BRANCH_STEP|NO_ASK|REPORT|REPORT_IN|LEAD_DONE|HELPER_START|HELPER_STOP)=|phrases:"'

# the lead runs the reviewer route itself: a reviewer helper per runner (issue #1)
for want in "spec.sh review 21 --helper --runner orca" "orca orchestration worker-start --from <your orca_session_id> --spec-file <brief> --worktree current --agent claude --model opus" "rounds.sh start 21 <pr>" "rounds.sh delta 21 <pr> open=<m>" "reviewer: not started (<reason>)" "orca orchestration worker-stop --dispatch <id>"; do
  check "orca lead reviewer route: $(printf '%s' "$want" | cut -c1-50)" 'printf "%s" "$od" | grep -qF -- "$want"'
done
check "lead never dismisses a reviewer finding; skipped only when every finding was fixed" 'for t in "$od" "$os"; do printf "%s" "$t" | grep -qF "you never dismiss one" && printf "%s" "$t" | grep -qF "only when every finding was fixed" && printf "%s" "$t" | grep -qF -- "--extra <file>" || exit 1; done; ! printf "%s" "$od" | grep -qF "or \`-> dismissed: <reason>\` with evidence); \`rounds.sh fixed 21"'
check "lead skips a delta-review only after rounds.sh fixed (rounds.sh refuses a skip on a started round)" 'printf "%s" "$od" | grep -qF "only after \`rounds.sh fixed\`"'
check "lead stops its own dev server before the helper takes its port" 'printf "%s" "$od" | grep -qF "stop it first, by its port"'
check "no lead hands the route back by default" '! printf "%s\n%s" "$od" "$os" | grep -qF "A separate reviewer takes over"'
sl=$(bash "$DIR/spec.sh" lead 21 --runner subagent --branch fix/21-x --no-port --ledger "$T/ledger" 2>&1)
check "subagent lead starts its reviewer as a foreground Agent" 'printf "%s" "$sl" | grep -qF -- "spec.sh review 21 --helper --runner subagent" && printf "%s" "$sl" | grep -qF -- "\`run_in_background: false\`, no \`isolation\`" && ! printf "%s" "$sl" | grep -qF "worker-stop"'
: >"$T/ledger/ports"
hs=$(bash "$DIR/spec.sh" review 21 --helper --runner subagent --pr 5 --wt /w/t --port 39102 --ledger "$T/ledger" 2>&1); rc=$?
check "subagent helper: exit 0, works in the lead's worktree, no wt.sh" '[ $rc = 0 ] && printf "%s" "$hs" | grep -qF "\`cd /w/t\` first" && ! printf "%s" "$hs" | grep -q "wt.sh init"'
check "subagent helper: reports by final message, reuses the lead's port, reserves none" 'printf "%s" "$hs" | grep -qF "final message starting \`REVIEWED #21 PR #5" && printf "%s" "$hs" | grep -q "^PORT=39102$" && [ ! -s "$T/ledger/ports" ]'
ho=$(bash "$DIR/spec.sh" delta-review 21 --helper --pr 5 --wt /w/t --ledger "$T/ledger" 2>&1); rc=$?
check "orca helper: worker_done to the lead, no port" '[ $rc = 0 ] && printf "%s" "$ho" | grep -qF "your worker_done goes to it" && ! printf "%s" "$ho" | grep -q "^PORT=" && [ ! -s "$T/ledger/ports" ]'
check "helper: no unfilled placeholder" '! printf "%s\n%s" "$hs" "$ho" | grep -Eq "\{\{[A-Z_]+\}\}"'
bash "$DIR/spec.sh" fix 21 --helper --wt /w/t --ledger "$T/ledger" >/dev/null 2>&1; rc=$?
check "--helper refuses a fix stage" '[ $rc = 64 ]'
bash "$DIR/spec.sh" review 21 --helper --ledger "$T/ledger" >/dev/null 2>&1; rc=$?
check "--helper needs --wt" '[ $rc = 64 ]'
# #231: the device-check helper a lead starts when device-check.sh due says so
: >"$T/ledger/ports"
bash "$DIR/spec.sh" device-check 21 --helper --wt /w/t --pr 5 --ledger "$T/ledger" >/dev/null 2>"$T/err"; rc=$?
check "device-check: no WF_DEVICE_SKILL: exit 64 naming it, no port reserved" '[ $rc = 64 ] && grep -q "WF_DEVICE_SKILL is empty" "$T/err" && [ ! -s "$T/ledger/ports" ]'
cp .claude/issue-workflow.sh "$T/cfg.bak"; echo 'WF_DEVICE_SKILL=device-verify' >>.claude/issue-workflow.sh
dc=$(bash "$DIR/spec.sh" device-check 21 --helper --wt /w/t --pr 5 --ledger "$T/ledger" 2>&1); rc=$?
check "device-check: exit 0, its own port reserved under its stage" '[ $rc = 0 ] && p=$(printf "%s" "$dc" | sed -n "s/^PORT=//p") && [ -n "$p" ] && grep -q "^$p #21 device-check$" "$T/ledger/ports"'
for want in "Stage: device-check" "device-check.sh lock 21 --wait 1800" "/device-verify" "device-check.sh unlock 21" "## Device check" "result: pass | fail <k> | blocked (<reason>)" "worker_done body starting \`CHECKED #21 PR #5 fail=<k>\`" "the profile's \"Devices\" section" "your worker_done goes to it" "-f $(cd "$T/ledger" && pwd -P)/21-device-check.md"; do
  check "device-check brief contains $want" 'printf "%s" "$dc" | grep -qF -- "$want"'
done
check "device-check: no unfilled placeholder" '! printf "%s" "$dc" | grep -Eq "\{\{[A-Z_]+\}\}"'
: >"$T/ledger/ports"
dp=$(bash "$DIR/spec.sh" device-check 21 --helper --wt /w/t --pr 5 --port 39102 --ledger "$T/ledger" 2>&1)
check "device-check --port: that port, nothing reserved" 'printf "%s" "$dp" | grep -q "^PORT=39102$" && [ ! -s "$T/ledger/ports" ]'
dn=$(bash "$DIR/spec.sh" device-check 21 --no-port --helper --wt /w/t --pr 5 --ledger "$T/ledger" 2>&1)
check "device-check --no-port (before --helper): no port" '! printf "%s" "$dn" | grep -q "^PORT=" && [ ! -s "$T/ledger/ports" ]'
ds=$(bash "$DIR/spec.sh" device-check 21 --helper --runner subagent --wt /w/t --pr 5 --no-port --ledger "$T/ledger" 2>&1); rc=$?
check "device-check subagent: final message report, works in the lead's worktree" '[ $rc = 0 ] && printf "%s" "$ds" | grep -qF "final message starting \`CHECKED #21 PR #5" && printf "%s" "$ds" | grep -qF "\`cd /w/t\` first"'
dr=$(bash "$DIR/spec.sh" device-check 21 --helper --wt /w/t --pr 5 --no-port --repo other/repo --ledger "$T/ledger" 2>&1)
check "device-check --repo reaches lock and unlock" 'printf "%s" "$dr" | grep -qF "device-check.sh lock 21 --repo other/repo --wait 1800" && printf "%s" "$dr" | grep -qF "device-check.sh unlock 21 --repo other/repo"'
for bad in "--wt /w/t --pr 5" "--helper --pr 5" "--helper --wt /w/t"; do
  # shellcheck disable=SC2086
  bash "$DIR/spec.sh" device-check 21 $bad --no-port --ledger "$T/ledger" >/dev/null 2>&1; rc=$?
  check "device-check refuses '$bad' (64)" '[ $rc = 64 ]'
done
cp "$T/cfg.bak" .claude/issue-workflow.sh
for r in orca subagent; do
  ld=$(bash "$DIR/spec.sh" lead 21 --runner $r --branch fix/21-x --no-port --ledger "$T/ledger" 2>&1)
  check "lead ($r): device check step: due, brief, default model, port release, open row" 'printf "%s" "$ld" | grep -qF "device-check.sh due <pr>\`;" && printf "%s" "$ld" | grep -qF "spec.sh device-check 21 --helper --runner $r --ledger $(cd "$T/ledger" && pwd -P) --pr <pr>" && printf "%s" "$ld" | grep -qF "with model \`sonnet\`" && printf "%s" "$ld" | grep -qF "spec.sh release-port <its port>" && printf "%s" "$ld" | grep -qF -- "- [high] device check: <device> · <check> (<where>) -> open"'
done
bash "$DIR/spec.sh" review 21 --port 12ab --ledger "$T/ledger" >/dev/null 2>&1; rc=$?
check "--port needs a number" '[ $rc = 64 ]'

# an issue title is data: a placeholder written in it stays as written in the brief
echo 'Fix {{BRANCH}} and {{N}} in {{DECIDE}}' >"$TITLE_FILE"
out=$(bash "$DIR/spec.sh" lead 9 --ledger "$T/ledger" --no-port 2>&1)
check "a title with placeholders is not expanded" 'printf "%s" "$out" | head -1 | grep -qF "Issue #9: Fix {{BRANCH}} and {{N}} in {{DECIDE}}."'
rm -f "$TITLE_FILE"
# sprint mode (reference/sprint.md): a sprint build and the hardening run reuse the lead's parts; no marker leaks
for st in lead sprint design review delta-review fix; do
  o=$(bash "$DIR/spec.sh" "$st" 31 --branch next --pr 42 --no-port --ledger "$T/ledger" 2>&1)
  check "$st: no part marker or part placeholder in the spec" '! printf "%s" "$o" | grep -Eq "<!-- /?part|\{\{part:"'
done
os=$(bash "$DIR/spec.sh" sprint 31 --no-port --ledger "$T/ledger" 2>&1); rc=$?
check "sprint exits 0" '[ $rc = 0 ]'
check "sprint first line" 'printf "%s" "$os" | head -1 | grep -q "^Issue #31: .*Stage: sprint\."'
for want in "reference/sprint.md" "/aw-specify 31" "/aw-build 31" "--base <integration branch>" "before the first push rebase onto it, after it merge it in" "the integration branch is meant; never the default branch" "step 2 goes on on that PR: the \`Notes:\` tasks first" "Sprint: <integration branch>" "## Try this" "## Deferred to hardening" "READY #31 PR <url> route=sprint" "PARKED #31" "earlier iteration, not work in progress"; do
  check "sprint contains $want" 'printf "%s" "$os" | grep -qF -- "$want"'
done
check "sprint runs no review route" '! printf "%s" "$os" | grep -qE "merge-pr.sh route|rounds.sh|/code-review"'
ol=$(bash "$DIR/spec.sh" lead 31 --no-port --ledger "$T/ledger" 2>&1)
check "sprint shares the lead's Specify step word for word" '[ -n "$(printf "%s\n" "$ol" | grep "^1\. Issue labelled")" ] && [ "$(printf "%s\n" "$ol" | grep "^1\. Issue labelled")" = "$(printf "%s\n" "$os" | grep "^1\. Issue labelled")" ]'
check "sprint takes a batch, as a sprint worker" 'bash "$DIR/spec.sh" sprint 31 --batch 32 --no-port --ledger "$T/ledger" | grep -qF "BATCH: this sprint worker owns #31 and also #32"'
check "a lead batch still says lead" 'bash "$DIR/spec.sh" lead 31 --batch 32 --no-port --ledger "$T/ledger" | grep -qF "BATCH: this lead owns #31 and also #32"'
bash "$DIR/spec.sh" review 31 --batch 32 --pr 42 --no-port --ledger "$T/ledger" >"$T/o" 2>/dev/null; rc=$?
check "review refuses a batch before printing a spec" '[ $rc = 64 ] && [ ! -s "$T/o" ]'
bash "$DIR/spec.sh" harden 31 --no-port --ledger "$T/ledger" >"$T/o" 2>"$T/err"; rc=$?
check "harden without --branch exits 64 and prints no spec" '[ $rc = 64 ] && [ ! -s "$T/o" ] && grep -qF "harden needs --branch" "$T/err"'
oh=$(bash "$DIR/spec.sh" harden 31 --branch next --no-port --ledger "$T/ledger" 2>&1); rc=$?
check "harden exits 0" '[ $rc = 0 ]'
for want in "sprint tracker #31" "git checkout -B next origin/next" "already on it (a resumed run): keep its commits" "git revert --no-edit" "hardening checklist" "## Deferred to hardening" "decide.sh request 31" "--base <default branch> --head next" "Closes #31" "merge-pr.sh route <pr>" "rounds.sh start 31" "route: lead · by:" "READY #31 PR <url> route=<lead|reviewer>" "Design gate" "are the accepted members' ACs" "to the reviewer and delta-review briefs with \`--extra <file>\`" "name its path in your report"; do
  check "harden contains $want" 'printf "%s" "$oh" | grep -qF -- "$want"'
done
check "harden shares the lead's review route word for word" '[ "$(printf "%s\n" "$ol" | sed -n "/^3\. Right after/,/^Subagents:/p")" = "$(printf "%s\n" "$oh" | sed -n "/^3\. Right after/,/^Subagents:/p")" ]'
check "harden has no Specify or build step of a lead" '! printf "%s" "$oh" | grep -qE "^1\. Issue labelled|^2\. Run \`/aw-build"'
ohs=$(bash "$DIR/spec.sh" harden 31 --branch next --runner subagent --no-port --ledger "$T/ledger" 2>&1)
check "subagent harden starts on the integration branch" 'printf "%s" "$ohs" | grep -qF "wt.sh init next\`"'
check "subagent sprint ends with a final message" 'bash "$DIR/spec.sh" sprint 31 --runner subagent --branch feat/31-x --no-port --ledger "$T/ledger" | grep -qF "End with a final message starting \`READY #31 PR <url> route=sprint\`"'

# subagent mode: shell rules, per-worker scratch folder, one result (field report: refused chains, shared scratchpad, repeated READY)
sa=$(bash "$DIR/spec.sh" lead 21 --runner subagent --branch fix/21-x --no-port --ledger "$T/ledger" 2>&1)
oa=$(bash "$DIR/spec.sh" lead 21 --no-port --ledger "$T/ledger" 2>&1)
ha=$(bash "$DIR/spec.sh" review 21 --helper --runner subagent --wt /w --pr 42 --ledger "$T/ledger" 2>&1)
hd=$(bash "$DIR/spec.sh" delta-review 21 --helper --runner subagent --wt /w --pr 42 --ledger "$T/ledger" 2>&1)
ho=$(bash "$DIR/spec.sh" review 21 --helper --runner orca --wt /w --pr 42 --ledger "$T/ledger" 2>&1)
for who in sa ha hd; do
  b=${!who}
  check "$who: one simple command per Bash call, no chain, no cd, no heredoc, no variable across calls" 'printf "%s" "$b" | grep -qF "One simple command per Bash call: no \`&&\`/\`;\`/\`|\` chain, no \`cd <path> && …\`, no heredoc, no variable set in one call and used in another"'
  check "$who: bodies and scripts through the Write tool, literal absolute --body-file path" 'printf "%s" "$b" | grep -qF "with the Write tool and pass its literal absolute path (\`gh pr edit <n> --body-file /abs/path\`)"'
  check "$who: never into another worker's folder or the scratchpad root" 'printf "%s" "$b" | grep -qF "never into another worker'"'"'s folder or the scratchpad root"'
  check "$who: stops its background jobs and sends nothing after the final message (settled)" 'printf "%s" "$b" | grep -qF "stop every background job you started" && printf "%s" "$b" | grep -qF "one line starting \`settled\`"'
done
check "subagent lead: scratch folder w<n>-<stage> under the scratchpad, ledger fallback" 'printf "%s" "$sa" | grep -qF "<your scratchpad directory>/w21-lead/" && printf "%s" "$sa" | grep -qF "$T/ledger/w21-lead/"'
check "subagent review helper: its own scratch folder (lead and helper share a scratchpad)" 'printf "%s" "$ha" | grep -qF "<your scratchpad directory>/w21-review/" && printf "%s" "$hd" | grep -qF "<your scratchpad directory>/w21-delta-review/"'
check "orca briefs carry no shell-rule, scratch-folder or settled text (Orca mode unchanged)" '! printf "%s\n%s" "$oa" "$ho" | grep -Eq "One simple command per Bash call|scratchpad directory|starting \`settled\`|w21-"'
for who in sa oa ha ho; do
  b=${!who}
  check "$who: names the workflow token scope and the PR-body diff" 'printf "%s" "$b" | grep -qF "refused when the token lacks the \`workflow\` scope" && printf "%s" "$b" | grep -qF "Workflow change (needs a token with the workflow scope)" && printf "%s" "$b" | grep -qF "Check \`gh auth status\` before you commit such a file" && printf "%s" "$b" | grep -qF "take the file out of your unpushed commits"'
  check "$who: no unfilled placeholder" '! printf "%s" "$b" | grep -Eq "\{\{[A-Z_]+\}\}"'
done
# wf_pr_body_check is named only as "when defined": no brief line demands it unconditionally
for b in "$oa" "$ho" "$(bash "$DIR/spec.sh" fix 21 --no-port --pr 42 --ledger "$T/ledger" 2>&1)"; do
  check "every wf_pr_body_check line says when the project defines it" '[ "$(printf "%s\n" "$b" | grep -F "wf_pr_body_check" | grep -vcE "defines|(when|if) it defines|when the project defines")" = 0 ]'
done
check "the lead review step and the reviewer stage skip wf_pr_body_check when undefined" '[ "$(printf "%s\n" "$oa" "$ho" | grep -cF "none: skip this, do not search for it")" = 2 ]'
check "spec-template: the E2E-at-risk line names wf_pr_body_check only when defined" 'grep -F "wf_pr_body_check" "$DIR/../aw-specify/spec-template.md" | grep -qF "only when \`.claude/issue-workflow.sh\` defines one"'
check "subagent-mode.md: a repeat of a settled worker is no result" 'grep -qF "A repeat is no result." "$DIR/subagent-mode.md" && grep -qF "settle nothing twice, start no retry" "$DIR/subagent-mode.md"'

# the kinds the template's Ledger line lists are exactly those of ledger.sh kinds (#27)
want=$(bash "$DIR/../aw-retro/ledger.sh" kinds | awk 'NF{print $1}' | paste -sd, - | sed 's/,/, /g')
check "task-template lists the ledger kinds (in sync with ledger.sh kinds)" 'grep -qF "(kinds: $want;" "$DIR/task-template.md"'
echo "spec: $((n - fail))/$n passed"
[ $fail = 0 ]
