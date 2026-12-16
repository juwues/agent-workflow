#!/usr/bin/env bash
# Table test for guard.sh (PreToolUse hook for Bash and Monitor). Run: bash bin/test-guard.sh
set -u
DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export WF_GLOBAL_SETTINGS="$T/no-global-settings.sh" # never the real ~/.claude settings
export WF_PROTO_DIR="$T/proto-serve" # never the real prototype-server registry
export WF_GATE_DIR="$T/gate" # never the real merge-gate records (#233)
unset CLAUDE_PROJECT_DIR GH_REPO # the merge-gate check (#233) runs only where a session's project dir is set: the rows below set it
mkdir -p "$T/.claude"; git -C "$T" init -q
# a stub gh first on PATH: a quoting slip in a row (a backtick or $( ) the test shell expands) never reaches GitHub (#166)
mkdir -p "$T/stub-bin"; printf '#!/bin/sh\necho "test-guard.sh: stub gh $*" >&2; exit 97\n' >"$T/stub-bin/gh"; chmod +x "$T/stub-bin/gh"
export PATH="$T/stub-bin:$PATH" GH_TOKEN=test-guard-no-token
ATTR='🤖 Generated with [Claude Code](https://claude.com/claude-code)'
printf 'Summary\n\n%s\n' "$ATTR" >"$T/no-closes.md"
printf 'Closes #3\n\nSummary\n' >"$T/no-attr.md"
printf 'Closes #3\n\nSummary\n\n%s\n' "$ATTR" >"$T/good.md"
printf 'Closes #3\n\n%s\n' "$ATTR" >"$T/no-e2e.md"
printf 'Closes #3\nE2E-specs: smoke\n\n%s\n' "$ATTR" >"$T/with-e2e.md"
printf 'PR: https://x\n' >"$T/plain.md"
printf '<!-- decision-note -->\nPR: https://x\n' >"$T/marked.md"
{ echo '<!-- decision-note round R1 -->'; python3 -c 'print("word " * 400)'; } >"$T/marked-long.md"

fail=0; n=0
expect() { # expect <exit> <label> <command> [cwd]
  local want=$1 label=$2 cmd=$3 cwd=${4:-$T} got out
  out=$(jq -n --arg t "${TOOL:-Bash}" --arg c "$cmd" --arg d "$cwd" '{tool_name:$t,tool_input:{command:$c},cwd:$d}' | (cd "$cwd" && bash "$DIR/guard.sh") 2>&1)
  got=$?; n=$((n + 1))
  if [ "$got" != "$want" ]; then fail=$((fail + 1)); echo "FAIL [$label] want $want got $got: $out"; fi
}

# gh pr create
expect 2 "pr create inline body without Closes" "gh pr create --title x --body \"no closes $ATTR\""
expect 2 "pr create body-file without Closes" "gh pr create --title x --body-file $T/no-closes.md"
expect 2 "pr create body-file without attribution" "gh pr create --title x --body-file $T/no-attr.md"
expect 0 "pr create good body-file" "gh pr create --title x --body-file $T/good.md"
expect 0 "pr create relative body-file" "gh pr create --title x --body-file good.md"
expect 0 "pr create body-file missing at hook time" "gh pr create --title x --body-file $T/later.md"
expect 2 "pr create without any body" "gh pr create --title x --fill"
expect 0 "pr create after cd &&" "cd $T && gh pr create --title x --body-file good.md --attach a.png#alt"
# project check wf_pr_body_check
printf 'wf_pr_body_check() { grep -q "^E2E-specs:" "$1" || { echo "missing E2E-specs: line"; return 1; }; }\n' >"$T/.claude/issue-workflow.sh"
expect 2 "project check fails" "gh pr create --title x --body-file $T/no-e2e.md"
expect 0 "project check passes" "gh pr create --title x --body-file $T/with-e2e.md"
expect 2 "project check on pr edit" "gh pr edit 5 --body-file $T/no-e2e.md"
# The project check belongs to the session's repo: a PR for another repo (-R, --repo, GH_REPO=) skips it, the generic
# checks stay. No GitHub remote, or a target the shell builds at run time: the check applies (it cannot be told).
expect 2 "-R without a GitHub remote: project check applies" "gh pr create -R other/repo --title x --body-file $T/no-e2e.md"
git -C "$T" remote add origin git@github.com:Acme/Widgets.git
git -C "$T" remote add upstream https://github.com/up/widgets
expect 2 "no -R: project check applies" "gh pr create --title x --body-file $T/no-e2e.md"
expect 2 "-R the session repo: project check applies" "gh pr create -R acme/widgets --title x --body-file $T/no-e2e.md"
expect 2 "--repo= the session repo as a URL" "gh pr create --repo=https://github.com/acme/widgets.git --title x --body-file $T/no-e2e.md"
expect 2 "-R HOST/OWNER/REPO of the session repo" "gh pr create --title x --body-file $T/no-e2e.md -R github.com/acme/widgets"
expect 2 "-R another remote of the checkout (fork to upstream)" "gh pr create -R up/widgets --title x --body-file $T/no-e2e.md"
expect 2 "-R built at run time: project check applies" "gh pr create -R \"\$REPO\" --title x --body-file $T/no-e2e.md"
expect 0 "-R another repo: project check skipped" "gh pr create -R other/repo --title x --body-file $T/no-e2e.md"
expect 0 "--repo another repo, after the body" "gh pr create --title x --body-file $T/no-e2e.md --repo other/repo"
expect 0 "--repo= another repo" "gh pr create --repo=other/repo --title x --body-file $T/no-e2e.md"
expect 0 "GH_REPO= another repo" "GH_REPO=other/repo gh pr create --title x --body-file $T/no-e2e.md"
expect 0 "pr edit -R another repo: project check skipped" "gh pr edit 5 -R other/repo --body-file $T/no-e2e.md"
expect 2 "pr edit -R the session repo" "gh pr edit 5 -R acme/widgets --body-file $T/no-e2e.md"
expect 2 "-R another repo: Closes still required" "gh pr create -R other/repo --title x --body-file $T/no-closes.md"
expect 2 "-R another repo: attribution still required" "gh pr create -R other/repo --title x --body-file $T/no-attr.md"
expect 2 "-R another repo, then one for the session repo in the same call" "gh pr create -R other/repo --title x --body-file $T/no-e2e.md && gh pr create --title y --body-file $T/no-e2e.md"
# A flag before or between the command group and the subcommand hides nothing (#45)
expect 2 "gh pr -R x create: Closes still required" "gh pr -R other/repo create --title x --body-file $T/no-closes.md"
expect 2 "gh -R x pr create: attribution still required" "gh -R other/repo pr create --title x --body-file $T/no-attr.md"
expect 2 "gh -R x pr create without any body" "gh -R acme/widgets pr create --fill"
expect 2 "gh pr -R session repo create: project check applies" "gh pr -R acme/widgets create --title x --body-file $T/no-e2e.md"
expect 2 "gh pr --repo= session repo create" "gh pr --repo=acme/widgets create --title x --body-file $T/no-e2e.md"
expect 2 "gh pr -Rsession-repo create" "gh pr -Racme/widgets create --title x --body-file $T/no-e2e.md"
expect 0 "gh pr --repo another repo create: project check skipped" "gh pr --repo other/repo create --title x --body-file $T/no-e2e.md"
expect 0 "gh pr -R x create good body" "gh pr -R acme/widgets create --title x --body-file $T/with-e2e.md"
expect 2 "gh pr -R session repo edit" "gh pr -R acme/widgets edit 5 --body-file $T/no-e2e.md"
expect 0 "gh pr -R another repo edit: project check skipped" "gh pr -R other/repo edit 5 --body-file $T/no-e2e.md"
expect 2 "gh pr new alias without any body" "gh pr new --fill"
expect 2 "gh pr -R x new alias without Closes" "gh pr -R other/repo new --title x --body-file $T/no-closes.md"
expect 0 "env GH_REPO= another repo: project check skipped (#155)" "env GH_REPO=other/repo gh pr create --title x --body-file $T/no-e2e.md"
expect 0 "env -i GH_REPO= another repo (#155)" "env -i GH_REPO=other/repo gh pr create --title x --body-file $T/no-e2e.md"
expect 2 "env without GH_REPO: project check applies (#155)" "env FOO=1 gh pr create --title x --body-file $T/no-e2e.md"
git -C "$T" remote remove origin; git -C "$T" remote remove upstream
rm "$T/.claude/issue-workflow.sh"

# WF_PR_ATTRIBUTION (global settings file or repo config): on by default, off drops the attribution check only
expect 2 "attribution default on: pr create" "gh pr create --title x --body-file $T/no-attr.md"
expect 2 "attribution default on: pr edit" "gh pr edit 5 --body-file $T/no-attr.md"
expect 2 "attribution: an exported value does not switch it off" "WF_PR_ATTRIBUTION=off gh pr create --title x --body-file $T/no-attr.md"
echo 'WF_PR_ATTRIBUTION=on' >"$T/.claude/issue-workflow.sh"
expect 2 "attribution on in the repo config" "gh pr create --title x --body-file $T/no-attr.md"
echo 'WF_PR_ATTRIBUTION=off' >"$T/.claude/issue-workflow.sh"
expect 0 "attribution off in the repo config: pr create" "gh pr create --title x --body-file $T/no-attr.md"
expect 0 "attribution off in the repo config: pr edit" "gh pr edit 5 --body-file $T/no-attr.md"
expect 0 "attribution off: a body with the line still passes" "gh pr create --title x --body-file $T/good.md"
expect 2 "attribution off: Closes still required" "gh pr create --title x --body-file $T/no-closes.md"
expect 2 "attribution off: pr edit fragment still blocked" "gh pr edit 5 --body 'Review: ok'"
expect 2 "attribution off: pr create without a body still blocked" "gh pr create --title x --fill"
printf 'WF_PR_ATTRIBUTION=off\nwf_pr_body_check() { grep -q "^E2E-specs:" "$1" || { echo "missing E2E-specs: line"; return 1; }; }\n' >"$T/.claude/issue-workflow.sh"
expect 2 "attribution off: project check still runs" "gh pr create --title x --body-file $T/no-attr.md"
rm "$T/.claude/issue-workflow.sh"
echo 'WF_PR_ATTRIBUTION=off' >"$WF_GLOBAL_SETTINGS"
expect 0 "attribution off in the global settings: pr create" "gh pr create --title x --body-file $T/no-attr.md"
expect 0 "attribution off in the global settings: pr edit" "gh pr edit 5 --body-file $T/no-attr.md"
echo 'WF_PR_ATTRIBUTION=on' >"$T/.claude/issue-workflow.sh"
expect 2 "attribution: the repo config (on) wins over global (off)" "gh pr create --title x --body-file $T/no-attr.md"
rm "$T/.claude/issue-workflow.sh" "$WF_GLOBAL_SETTINGS"
expect 2 "attribution back on without the files" "gh pr create --title x --body-file $T/no-attr.md"
n=$((n + 2))
[ "$(cd "$T" && bash "$DIR/settings.sh" get WF_PR_ATTRIBUTION)" = on ] || { fail=$((fail + 1)); echo "FAIL [WF_PR_ATTRIBUTION defaults to on]"; }
(cd "$T" && bash "$DIR/settings.sh" show) | grep -q '^WF_PR_ATTRIBUTION=on *(default)$' || { fail=$((fail + 1)); echo "FAIL [settings.sh show lists WF_PR_ATTRIBUTION]"; }

# gh issue comment
expect 2 "issue comment inline body" "gh issue comment 5 --body \"hi\""
expect 2 "issue comment unmarked file" "gh issue comment 5 --body-file $T/plain.md"
expect 0 "issue comment marked file" "gh issue comment 5 --body-file $T/marked.md --attach $T/a.png"
expect 2 "issue comment over the visible cap" "gh issue comment 5 --body-file $T/marked-long.md"
expect 0 "issue comment marked inline" "gh issue comment 5 --body '<!-- decision-note -->
ok'"
expect 0 "issue comment file missing at hook time" "gh issue comment 5 --body-file /nonexistent/x.md"
: >"$T/empty.md"; printf '\n  \n' >"$T/blank.md"
expect 2 "issue edit empty body-file" "gh issue edit 5 --body-file $T/empty.md"
expect 2 "issue edit whitespace body-file" "gh issue edit 5 --body-file $T/blank.md"
expect 2 "pr edit empty inline body" "gh pr edit 5 --body ''"
expect 2 "pr edit fragment body" "gh pr edit 5 --body 'Review: ok'"
printf 'No-issue: ad-hoc\n\n## Review\nok\n\n🤖 Generated with [Claude Code](https://claude.com/claude-code)\n' >"$T/noissue.md"
expect 0 "pr edit No-issue body-file" "gh pr edit 5 --body-file $T/noissue.md"

# The PR-issue link is one rule (lib.sh wf_pr_links_issue), shared with merge-pr.sh prep and plan.sh (#135): every form
# gets the same verdict from the guard (pr create and whole-body pr edit) and from the lib function.
. "$DIR/lib.sh"
link_case() { # link_case <ok|bad> <label> <body, printf %b>
  local want=$1 label=$2 f="$T/link-$RANDOM.md" gwant=0 lwant=0
  { printf '%b\n\n' "$3"; printf '%s\n' "$ATTR"; } >"$f"
  [ "$want" = ok ] || { gwant=2; lwant=1; }
  expect "$gwant" "link $label: pr create" "gh pr create --title x --body-file $f"
  expect "$gwant" "link $label: pr edit" "gh pr edit 5 --body-file $f"
  wf_pr_links_issue "$f"; local got=$?; n=$((n + 1))
  [ "$got" = "$lwant" ] || { fail=$((fail + 1)); echo "FAIL [link $label: wf_pr_links_issue] want $lwant got $got"; }
}
link_case ok "Closes" 'Closes #3'
link_case ok "Fixes owner/repo#n" 'Summary\nFixes acme/widgets#3'
link_case ok "bullet Closes" 'Summary\n- Closes #3'
link_case ok "No-issue" 'No-issue: an own PR'
link_case ok "Part of #n" 'Summary\nPart of #3'
link_case ok "Part of owner/repo#n" 'Part of acme/widgets#3 (slice 2)'
link_case bad "Part of mid-line" 'This is Part of #3.'
link_case bad "quoted Part of" '> Part of #3'
link_case bad "indented Part of" '  Part of #3'
link_case bad "Part of without a number" 'Part of the epic\nPart of #x'
link_case bad "closes mid-line" 'This closes #3 once merged.'
link_case bad "Closes without a number" 'Closes the loop'
link_case bad "No-issue without a reason" 'No-issue: '
link_case ok "Closes another repo's issue (#145 D2: still a link)" 'Summary\nCloses other/lib#3'
# The issues a PR closes are its own repo's (#145): `owner/repo#n` counts only when owner/repo is the PR's repo
# (case-insensitive; the second argument, else wf_repo_slug); a repo that cannot be compared drops qualified refs (D1).
closes_case() { # closes_case <label> <want, space-separated> <body, printf %b> [repo argument]
  local f="$T/closes-$RANDOM.md" got; printf '%b\n' "$3" >"$f"; n=$((n + 1))
  got=$(wf_pr_closes "$f" ${4+"$4"} | tr '\n' ' '); got=${got% }
  [ "$got" = "$2" ] || { fail=$((fail + 1)); echo "FAIL [closes $1] want '$2' got '$got'"; }
}
(
  export WF_REPO=acme/widgets
  closes_case "unqualified" "3" 'Closes #3'
  closes_case "own repo qualified" "3" 'Fixes acme/widgets#3'
  closes_case "own repo, other case" "3" '- Resolves ACME/Widgets#3'
  closes_case "another repo is not a local issue" "" 'Fixes other/lib#12'
  closes_case "same name, other owner" "" 'Fixes other/widgets#12'
  closes_case "mixed: only the local ones" "13 14" 'Fixes other/lib#12\nCloses #13\ncloses acme/widgets#14'
  closes_case "the argument overrides WF_REPO" "12" 'Fixes other/lib#12\nCloses acme/widgets#13' other/lib
  closes_case "the argument is case-insensitive too" "12" 'Fixes other/lib#12' Other/Lib
  echo "$n $fail" >"$T/closes-count"
)
read -r n fail <"$T/closes-count"
(
  # no repo to compare with: no WF_REPO, a directory without a remote, gh unavailable
  unset WF_REPO GH_REPO; cd "$T" || exit 1; PATH=/usr/bin:/bin
  closes_case "repo unknown: qualified dropped, unqualified kept (D1)" "13" 'Fixes acme/widgets#12\nCloses #13'
  echo "$n $fail" >"$T/closes-count"
)
read -r n fail <"$T/closes-count"
expect 2 "Part of: the block message names all three forms" "gh pr create --title x --body-file $T/no-closes.md"
n=$((n + 1)); out=$(jq -n --arg c "gh pr create --title x --body-file $T/no-closes.md" --arg d "$T" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' | (cd "$T" && bash "$DIR/guard.sh") 2>&1)
printf '%s' "$out" | grep -q "Part of #<n>" && printf '%s' "$out" | grep -q "No-issue" || { fail=$((fail + 1)); echo "FAIL [block message names Closes, Part of and No-issue]: $out"; }
# no second copy of the rule in the checks that share it
n=$((n + 1)); [ -z "$(grep -Fl '(closes|fixes|resolves)' "$DIR/guard.sh" "$DIR/merge-pr.sh" "$DIR/../skills/aw-coordinate/plan.sh")" ] || { fail=$((fail + 1)); echo "FAIL [a (closes|fixes|resolves) regex outside lib.sh]"; }
expect 0 "issue edit good body-file" "gh issue edit 5 --body-file $T/plain.md"
expect 0 "issue edit labels only" "gh issue edit 5 --add-label ready"
expect 0 "issue edit body-file missing at hook time" "gh issue edit 5 --body-file /nonexistent/x.md"
expect 0 "issue create inbox" "gh issue create --label inbox --title t --body x"
expect 2 "gh issue -R x comment unmarked" "gh issue -R a/b comment 5 --body-file $T/plain.md"
expect 2 "gh -R x issue comment unmarked" "gh -R a/b issue comment 5 --body-file $T/plain.md"
expect 0 "gh issue -R x comment marked" "gh issue -R a/b comment 5 --body-file $T/marked.md"
expect 2 "gh issue -R x edit empty body-file" "gh issue -R a/b edit 5 --body-file $T/empty.md"
expect 2 "gh issue --repo x create empty body-file" "gh issue --repo a/b create --title t --body-file $T/empty.md"
expect 2 "gh issue new alias empty body-file" "gh issue new --title t --body-file $T/empty.md"
expect 0 "gh issue -R x create inbox" "gh issue -R a/b create --label inbox --title t --body x"
expect 2 "gh pr -R x create after a line continuation" "gh pr -R a/b \\
create --fill"
expect 2 "gh -R x issue comment after a line continuation" "gh -R a/b \\
issue comment 5 --body-file $T/plain.md"
expect 2 "gh pr -R x merge chained after a line continuation" "gh pr -R a/b \\
merge 5 --squash && echo done"
expect 0 "gh alone" "gh"
expect 0 "gh pr -R without value" "gh pr -R"
expect 0 "gh issue -R x list" "gh issue -R a/b list"
expect 0 "pr comment not covered" "gh pr comment 5 --body x"
expect 0 "decide.sh note" "~/.claude/agent-workflow/bin/decide.sh note 5 \"PR: x\""

# trailing & on orca waits
expect 2 "ask with trailing &" "orca orchestration ask --to x --body y &"
expect 2 "check --wait with trailing &" "orca orchestration check --wait --timeout-ms 5 &"
expect 2 "check --wait with trailing & and redirect" "orca orchestration check --wait --json > /tmp/o 2>&1 &"
expect 2 "check --wait foreground (V3)" "orca orchestration check --wait --timeout-ms 5"
expect 2 "check --wait chained (V3)" "orca orchestration check --wait && echo done"
expect 0 "check without wait backgrounded" "orca orchestration check --json &"

# review I1: real-world forms
HEREDOC_CMD="gh pr create --title x --body \"\$(cat <<'EOF'
Closes #3
The \"Jetzt starten\" button
$ATTR
EOF
)\""
expect 0 "heredoc body with inner quotes" "$HEREDOC_CMD"
expect 2 "body from \$(cat missing file) blocks (#97)" 'gh pr create --title x --body "$(cat body.md)"'
expect 0 "body from \$(cat good file)" 'gh pr create --title x --body "$(cat good.md)"'
expect 0 "body from variable" 'gh pr create --title x --body "$BODY"'
expect 2 "check --wait with 2>&1 (V3)" "orca orchestration check --wait --timeout-ms 5 2>&1"
expect 0 "ask with 2>&1 piped" "orca orchestration ask --to x --body y 2>&1 | tail -3"
expect 2 "check --wait with &> file (V3)" "orca orchestration check --wait &> /tmp/o"
expect 0 "plain check piped to msgs.sh" "orca orchestration check --json | msgs.sh"
expect 0 "ask foreground" "orca orchestration ask --question q"
expect 2 "check --wait 2>&1 then trailing &" "orca orchestration check --wait 2>&1 &"

# gh pr merge is its own call (guard check 5)
MC="bash ~/.claude/agent-workflow/bin/merge-pr.sh"
expect 2 "merge && after" "gh pr merge 5 --squash && $MC after 5 \"x\""
expect 2 "merge ; after" "gh pr merge 5 --squash; $MC after 5 x"
expect 2 "merge || after" "gh pr merge 5 --squash || $MC after 5 x"
expect 2 "merge | tail" "gh pr merge 5 --squash 2>&1 | tail -3"
expect 2 "merge newline after" "gh pr merge 5 --squash
$MC after 5 x"
expect 2 "merge & after" "gh pr merge 5 --squash & $MC after 5 x"
expect 2 "merge && echo" "gh pr merge 5 && echo done"
expect 2 "cd && merge && after" "cd $T && gh pr merge 5 --squash --delete-branch && $MC after 5 x"
expect 2 "env prefix merge && after" "GH_TOKEN=x gh pr merge 5 && $MC after 5 x"
expect 2 "merge in subshell chained" "($MC prep 5; gh pr merge 5 && $MC after 5 x)"
expect 2 "merge in if/then" "if gh pr merge 5; then $MC after 5 x; fi"
expect 2 "merge inside bash -c" "bash -c 'gh pr merge 5 && $MC after 5 x'"
expect 2 "merge, comment line, then after" "gh pr merge 5
# done
$MC after 5 x"
expect 2 "merge after a heredoc with an apostrophe" "cat <<EOF >/dev/null
it's a note
EOF
gh pr merge 5 && $MC after 5 x"
expect 2 "merge inside bash -lc chained" "bash -lc 'gh pr merge 5 && $MC after 5 x'"
expect 2 "merge in bash -c, chain outside" "bash -c \"gh pr merge 5\"; $MC after 5 x"
expect 0 "bash -c without merge, chained" "bash -c 'echo hi' && $MC after 5 x"
expect 2 "gh -R repo merge chained" "gh -R a/b pr merge 5 && $MC after 5 x"
expect 2 "gh --repo repo merge chained" "gh --repo a/b pr merge 5; $MC after 5 x"
expect 2 "gh pr -R repo merge chained" "gh pr -R a/b merge 5 && $MC after 5 x"
expect 0 "gh -R repo lone merge" "gh -R a/b pr merge 5 --squash"
expect 0 "comment after lone merge with separators" "gh pr merge 5 --squash # done; ok && more | x"
expect 0 "comment line after lone merge" "gh pr merge 5 --squash
# then: $MC after 5 x"
expect 2 "quoted # is not a comment" "gh pr merge 5 --body '#12' && $MC after 5 x"
expect 2 "# inside a word is not a comment" "gh pr merge 5 --attach a.png#alt && $MC after 5 x"
expect 0 "lone merge" "gh pr merge 5 --squash --delete-branch"
expect 0 "lone merge with trailing semicolon" "gh pr merge 5 --squash;"
expect 0 "lone merge with trailing newline" "gh pr merge 5 --squash
"
expect 0 "lone merge with redirects" "gh pr merge 5 --squash > /tmp/o 2>&1"
expect 0 "lone merge with trailing comment" "gh pr merge 5 --squash # then after"
expect 0 "merge-pr.sh after alone" "$MC after 5 \"summary\""
expect 0 "prep alone" "$MC prep 5"
expect 0 "cd then merge" "cd $T && gh pr merge 5 --squash"
expect 0 "prep piped before merge" "$MC prep 5 | head -3 && gh pr merge 5 --squash"
expect 0 "merge in a subshell alone" "(gh pr merge 5 --squash)"
expect 0 "merge in if with fi" "if true; then gh pr merge 5; fi"
expect 0 "merge inside bash -c alone" "bash -c 'gh pr merge 5'"
expect 0 "commit message mentions merge chain" "git commit -m \"run gh pr merge 5 && merge-pr.sh after\""
expect 0 "echo mentions merge chain" "echo \"gh pr merge 5 && $MC after 5\""
expect 0 "quoted mention across lines" "echo 'first
gh pr merge 5
second'"
expect 0 "grep mentions merge" "grep -n 'gh pr merge' SKILL.md && echo ok"
expect 0 "heredoc body mentions merge" "cat <<'EOF'
Run gh pr merge 5 --squash
then $MC after 5 x
EOF"
expect 0 "indented heredoc (<<-) mentions merge" "cat <<-EOF
	gh pr merge 5
	next line
	EOF
echo done"
expect 0 "commit via heredoc mentions merge" "git commit -F - <<'EOF'
fix: block gh pr merge chains
EOF"
expect 0 "not merge: gh pr view" "gh pr view 5 && gh pr checks 5"
expect 0 "line continuation in lone merge" "gh pr merge 5 \\
  --squash"

# unbalanced quotes outside real quoting (#29): every check still runs after an apostrophe in a comment or heredoc
expect 2 "apostrophe comment, then pr create (the issue example)" "# don't
gh pr create --title x --body y"
expect 2 "apostrophe comment, then pr create without body" "# don't forget
gh pr create --title x --fill"
expect 0 "apostrophe comment, then pr create good body-file" "# don't forget
gh pr create --title x --body-file good.md"
expect 2 "apostrophe comment, pr create body-file without Closes" "# it's late
gh pr create --title x --body-file $T/no-closes.md"
expect 2 "apostrophe trailing comment, then pr create" "echo hi # it's late
gh pr create --title x --body-file $T/no-attr.md"
expect 2 "apostrophe in bare heredoc body, then pr create" "cat > $T/b.md <<EOF
it's a note
EOF
gh pr create --title x --fill"
expect 2 "apostrophe in quoted heredoc body, then pr create" "cat > $T/b.md <<'EOF'
it's a note
EOF
gh pr create --title x --body-file $T/no-closes.md"
expect 0 "apostrophe in heredoc body, then good pr create" "cat > $T/b.md <<EOF
it's a note
EOF
gh pr create --title x --body-file good.md"
expect 0 "apostrophe comment, then pr create with heredoc body" "# it's late
gh pr create --title x --body \"\$(cat <<'EOF'
Closes #3
$ATTR
EOF
)\""
expect 2 "apostrophe comment, then unmarked issue comment" "# don't
gh issue comment 5 --body-file $T/plain.md"
expect 0 "apostrophe comment, then marked issue comment" "# don't
gh issue comment 5 --body-file $T/marked.md"
expect 2 "apostrophe heredoc, then unmarked issue comment" "cat <<EOF >/dev/null
don't
EOF
gh issue comment 5 --body-file $T/plain.md"
expect 2 "apostrophe comment, then empty issue edit body" "# don't
gh issue edit 5 --body-file $T/empty.md"
expect 2 "apostrophe comment, then check --wait" "# don't
orca orchestration check --wait --timeout-ms 5"
expect 2 "apostrophe comment, then ask with trailing &" "# don't
orca orchestration ask --to x --body y &"
expect 2 "apostrophe comment, then merge chain" "# don't
gh pr merge 5 && $MC after 5 x"
expect 0 "apostrophe comment, then lone merge" "# don't
gh pr merge 5 --squash"
expect 2 "comment mentioning a heredoc does not hide the next command" "# write it via <<EOF later
gh pr create --title x --fill"
expect 2 "two apostrophe comments around a command" "# don't
gh pr create --title x --fill
# won't matter"
expect 2 "command on a later line (newline separates)" "echo hi
gh pr create --title x --fill"
expect 2 "command after cd on its own line" "cd $T
gh issue comment 5 --body-file plain.md"
expect 0 "pr create in a loop body, good body" "for i in 1; do
  gh pr create --title x --body-file good.md
done"
expect 0 "commented-out pr create" "# gh pr create --title x --fill
echo ok"
expect 0 "apostrophe commit message mentions pr create" "git commit -m \"docs: don't run gh pr create\""
expect 0 "heredoc commit message mentions pr create" "git commit -F - <<'EOF'
fix: guard doesn't skip gh pr create
EOF"
expect 0 "multi-line quoted title" "gh pr create --title \"a
b\" --body-file good.md"
expect 0 "backslash continuation after an apostrophe comment" "# don't
gh pr create --title x \\
  --body-file good.md"
expect 2 "comment ending in a backslash does not join the next line" "# don't \\
gh pr create --title x --fill"
expect 2 "arithmetic << does not hide the next command" "echo \$((1<<n))
gh pr create --title x --fill"
expect 2 "continuation inside double quotes in a body-file path" "gh pr create --title x --body-file \"$T/no-closes\\
.md\""
expect 0 "escaped space before # is not a comment" "gh pr create --title x --body Closes\\ #3\\ \"$ATTR\""
expect 2 "trailing & followed by a newline and more commands, apostrophe comment" "# don't
orca orchestration ask --to x --body y &
echo next"
expect 2 "trailing & followed by blank lines, apostrophe heredoc" "cat <<EOF >/dev/null
it's a note
EOF
orca orchestration ask --to x --body y &

echo next"
expect 0 "&& at a line end is not a trailing &, apostrophe comment" "# don't
orca orchestration ask --to x --body y &&
echo next"
expect 2 "line starting with # inside a quote does not hide a heredoc opener" "git commit -m \"x
# y\" && cat <<'EOF'
it's a note
EOF
gh pr merge 1 && echo x"
expect 0 "line starting with # inside a quote, lone merge after the heredoc" "git commit -m \"x
# y\" && cat <<'EOF'
it's a note
EOF
gh pr merge 1"
# still unbalanced after stripping: deliberately allowed (the shell rejects it too; a block would hit ordinary commands)
expect 0 "unbalanced double quote after stripping" "echo \"oops
gh pr create --title x --fill"

# #36: a quoted or arithmetic << opens no heredoc, so the commands after it are still checked
expect 2 "quoted << does not open a heredoc (pr create)" "git log -m \"use <<EOF here\"
gh pr create --title x --fill"
expect 2 "quoted << does not open a heredoc (merge chain)" "git log -m \"use <<EOF here\"
gh pr merge 5 && $MC after 5 x"
expect 2 "single-quoted << does not open a heredoc" "echo 'a <<EOF b'
gh pr create --title x --fill"
expect 2 "arithmetic << in \$(( )) does not hide the next command" "echo \$((1<<n))
gh pr create --title x --fill"
expect 2 "arithmetic << inside double quotes" "echo \"\$((1<<n))\"
gh pr create --title x --fill"
expect 2 "arithmetic << in a (( )) command" "((i = 1<<n))
gh pr create --title x --fill"
expect 2 "arithmetic << then merge chain" "x=\$((1<<n))
gh pr merge 5 && $MC after 5 x"
expect 2 "backtick in heredoc delimiter: the heredoc body still hides nothing after it (#3 review)" "echo \`cat <<EOF\`x\`\`
body
EOF
gh pr merge 1 && echo hi"
expect 2 "legacy arithmetic \$[1<<3] opens no heredoc (#3 review)" "echo \$[1<<3]
gh pr merge 1 && echo hi"
expect 2 "here-string <<< opens no heredoc" "cat <<< \"it's\"
gh pr create --title x --fill"
expect 2 "escaped-delimiter heredoc (<<\\EOF) is skipped, the next command is checked" "cat <<\\EOF >/dev/null
it's a note
EOF
gh pr create --title x --fill"
expect 2 "two heredocs on one line, then a command" "cat <<A <<'B' >/dev/null
it's
A
don't
B
gh pr create --title x --fill"
expect 0 "heredoc body hides a separator plus guarded command" "cat <<-EOF >/dev/null
	x; gh pr create --title x --fill
	EOF
echo done"

# #37: text quoted in a comment or heredoc body is never read as a real command
expect 0 "guarded command quoted in a trailing comment after a separator" "echo hi # then; gh pr create --fill"
expect 0 "guarded command quoted after a separator in a quoted heredoc body" "cat > $T/a.md <<'EOF'
run: x; gh pr create --fill
EOF"
expect 0 "guarded command quoted after a separator in a bare heredoc body" "cat > $T/a.md <<EOF
it's: x && gh pr create --fill
EOF"
expect 0 "comment line quoting a chain" "# try: a; orca orchestration check --wait
echo ok"
expect 0 "continued flag line without indent" "gh pr create --title x \\
--body-file good.md"
expect 0 "continued flag line without indent (ask)" "orca orchestration ask --to x \\
--body y"
expect 2 "real command after a comment with a separator" "echo hi # then; gh pr create --fill
gh pr create --title x --fill"
expect 2 "real command after a heredoc quoting one" "cat > $T/a.md <<'EOF'
run: x; gh pr create --fill
EOF
gh pr create --title x --fill"

# #38: ANSI-C strings and nested quotes in a quoted substitution are lexed, so the next command is checked
expect 2 "ANSI-C string with an escaped quote, then pr create" "echo \$'it\\'s'
gh pr create --title x --fill"
expect 0 "ANSI-C string as an argument, good body" "gh pr create --title \$'a b' --body-file good.md"
expect 2 "ANSI-C string as an argument, no body" "gh pr create --title \$'it\\'s' --fill"
expect 2 "nested quotes in a quoted substitution, then pr create" "msg=\"\$(echo \"it's done\")\"
gh pr create --title x --fill"
expect 2 "nested quotes in a quoted substitution, then merge chain" "x=\"\$(echo \"it's\")\"
gh pr merge 5 && $MC after 5 x"
# review of PR 43: an ANSI-C body is built at run time (escapes not decoded here), so it stays unverifiable like "$VAR"
expect 0 "ANSI-C issue comment body, escaped newlines (run-time built)" "gh issue comment 5 --body \$'<!-- decision-note -->\\nheadline\\n\\n$(python3 -c 'print("word " * 100)')'"
expect 0 "ANSI-C issue comment body without the marker (run-time built)" "gh issue comment 5 --body \$'plain'"
expect 2 "ANSI-C title, then an unmarked plain comment still blocked" "gh issue comment 5 --title \$'a b' --body 'plain'"
expect 0 "nested quotes in a quoted substitution, good pr create" "gh pr create --title \"\$(echo \"it's done\")\" --body-file good.md"
expect 0 "backticks in double quotes" "gh pr create --title \"\`echo it's\`\" --body-file good.md"

# #39: a trailing & followed by a newline and a bare paren is still a trailing &
expect 2 "ask & newline bare paren, apostrophe comment" "# don't
(
  orca orchestration ask --to x --body y &
)"
expect 2 "ask & newline bare paren" "(
  orca orchestration ask --to x --body y &
)"
expect 2 "ask & newline bare open paren" "orca orchestration ask --to x --body y &
(echo hi)"
expect 0 "&& newline bare paren is no trailing &" "# don't
(
  orca orchestration ask --to x --body y &&
  echo next
)"

# unparsable input: fail open, but say so (stderr + systemMessage); a crash of the parse block exits 1 with a warning
printf 'echo "oops\ngh pr create --title x --fill' >"$T/unbalanced.txt"
out=$(jq -n --rawfile c "$T/unbalanced.txt" --arg d "$T" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' | bash "$DIR/guard.sh" 2>"$T/err.txt"); rc=$?; n=$((n + 1))
{ [ $rc = 0 ] && grep -q systemMessage <<<"$out" && grep -q WARNING "$T/err.txt"; } || { fail=$((fail + 1)); echo "FAIL [unparsable warns] rc=$rc out=$out err=$(cat "$T/err.txt")"; }
printf '#!/bin/sh\necho Traceback >&2\nexit 1\n' >"$T/crash.sh"
out=$(jq -n --arg d "$T" '{tool_name:"Bash",tool_input:{command:"gh pr create --title x --fill"},cwd:$d}' | GUARD_PYTHON="$T/crash.sh" bash "$DIR/guard.sh" 2>&1); rc=$?; n=$((n + 1))
{ [ $rc = 1 ] && grep -q WARNING <<<"$out"; } || { fail=$((fail + 1)); echo "FAIL [parse-block crash warns] rc=$rc out=$out"; }
out=$(jq -n --arg d "$T" '{tool_name:"Bash",tool_input:{command:"gh pr create --title x --fill"},cwd:$d}' | GUARD_PYTHON="$T/nonexistent" bash "$DIR/guard.sh" 2>&1); rc=$?; n=$((n + 1))
{ [ $rc = 1 ] && grep -q WARNING <<<"$out"; } || { fail=$((fail + 1)); echo "FAIL [missing python warns] rc=$rc out=$out"; }

# #3: heredoc delimiters are any shell word, and an empty token before & does not hide the separator
for d in PR-BODY EOF.md 1 a.b-c A1 'x,y'; do
  expect 2 "heredoc <<$d: the end line matches, the next command is checked" "cat <<$d >/dev/null
it's a note
$d
gh pr create --title x --fill"
  expect 0 "heredoc <<$d: a body line with a guarded command is not a command" "cat <<$d >/dev/null
x; gh pr create --fill
$d
echo done"
  expect 2 "heredoc <<-$d (tab-indented end line), then a command" "cat <<-$d >/dev/null
	it's
	$d
gh pr create --title x --fill"
  expect 2 "heredoc <<\\$d (escaped), then a command" "cat <<\\$d >/dev/null
it's
$d
gh pr create --title x --fill"
done
expect 2 "heredoc delimiter stops at a redirect (<<EOF>out)" "cat <<EOF>$T/o.txt
it's
EOF
gh pr create --title x --fill"
expect 2 "heredoc delimiter stops at ; (<<EOF;)" "cat <<EOF; echo hi
it's
EOF
gh pr create --title x --fill"
expect 2 "heredoc delimiter stops at ) (<<EOF)" "(cat <<EOF)
it's
EOF
gh pr create --title x --fill"
expect 2 "<<1 in arithmetic still opens no heredoc" "echo \$((1<<3))
gh pr create --title x --fill"
expect 2 "ask with an empty --body before the trailing &" "orca orchestration ask --to x --body \"\" &"
expect 2 "ask with an empty single-quoted token before the trailing &" "orca orchestration ask --to x --body '' &"
expect 2 "ask with an empty token first, trailing &" "orca orchestration ask '' &"
expect 2 "ask, &> redirect, trailing &" "orca orchestration ask --to x --body y &>/dev/null &"
expect 2 "ask, 2>&1, empty token, trailing &" "orca orchestration ask --to x --body \"\" 2>&1 &"
expect 2 "merge with an empty token, then & echo is a merge chain" "gh pr merge 1 \"\" & echo hi"
expect 0 "lone merge with an empty token" "gh pr merge 1 \"\""

# #71: a help call is not the real command; a help word gh reads as a value or a positional still is
expect 0 "pr create --help" "gh pr create --help"
expect 0 "pr create -h" "gh pr create -h"
expect 0 "pr create --help=true" "gh pr create --help=true"
expect 0 "gh -R x pr create --help" "gh -R o/r pr create --help"
expect 0 "pr new --help" "gh pr new --help"
expect 0 "pr create --draft --help (bool flag before)" "gh pr create --draft --help"
expect 0 "pr create --fill -h (bool flag before)" "gh pr create --fill -h"
expect 0 "pr create --body-file --help: help, nothing created" "gh pr create --body-file $T/no-closes.md --help"
expect 0 "pr edit --help with a fragment body" "gh pr edit 5 --body-file $T/no-closes.md --help"
expect 0 "issue comment --help" "gh issue comment 5 --help"
expect 0 "issue comment unmarked body --help" "gh issue comment 5 --body-file $T/plain.md --help"
expect 0 "issue edit -h" "gh issue edit 5 -h"
expect 0 "issue create --help" "gh issue create --help"
expect 0 "pr merge --help && echo is no merge chain" "gh pr merge 5 --help && echo x"
expect 0 "pr merge --squash --help; echo" "gh pr merge 5 --squash --help; echo x"
expect 2 "pr create --title --help: the title value" "gh pr create --title --help"
expect 2 "pr create -t -h --fill: -h is the title value" "gh pr create -t -h --fill"
expect 2 "pr create --body-file --help-me: not a help flag" "gh pr create --body-file $T/no-closes.md --help-me"
expect 2 "pr create -- --help: a positional" "gh pr create --fill -- --help"
expect 2 "pr create --help=false" "gh pr create --fill --help=false"
expect 2 "pr create -r --help: a reviewer value on create" "gh pr create -r --help --fill"
expect 2 "pr create --unknown-flag --help: fail closed" "gh pr create --unknown --help --fill"
expect 2 "help call, then a real body-less create" "gh pr create --help; gh pr create --fill"
expect 2 "issue comment -R --help: the repo value" "gh issue comment 5 --body-file $T/plain.md -R --help"
expect 2 "pr create -dh: combined short flags stay checked" "gh pr create -dh --fill"
expect 0 "pr create --help=1" "gh pr create --help=1"
expect 2 "pr merge --match-head-commit --help: the SHA value, so a merge chain" "gh pr merge 5 --match-head-commit --help && echo x"

expect 2 "pr create -dt --help: bundle ends in a value flag" "gh pr create -dt --help --fill"
expect 2 "pr merge -st --help && echo: bundle ends in a value flag" "gh pr merge 5 -st --help && echo x"
expect 0 "pr create -tx --help: value attached in the bundle, --help is help" "gh pr create -tx --help --fill"
expect 2 "pr create -t >/dev/null --help: a redirect is no value" "gh pr create -t >/dev/null --help --fill"
expect 2 "pr create -t 2>/dev/null --help: digit before a redirect, fail closed" "gh pr create -t 2>/dev/null --help --fill"
expect 2 "pr create -t &>x --help" "gh pr create -t &>$T/x --help --fill"
expect 0 "pr merge -ds --help: a bool bundle is fine" "gh pr merge 5 -ds --help && echo x"
expect 0 "pr create --help 2>&1 | head" "gh pr create --help 2>&1 | head -5"
expect 2 "pr create --title <<<x --help: a here-string is no value" "gh pr create --title <<<x --help --fill"
expect 2 "pr create -t x >/dev/null --help: a redirect before help (#90 D2)" "gh pr create -t x >/dev/null --help"

expect 2 "pr create -t >| x --help: clobber redirect" "gh pr create -t >| $T/x --help --fill"
expect 2 "pr merge --match-head-commit >| x --help && echo" "gh pr merge 5 --match-head-commit >| $T/x --help && echo x"
expect 2 "pr create -t {fd}>x --help: named fd before a redirect" "gh pr create -t {fd}>$T/x --help --fill"
expect 2 "pr create -t >! x --help: zsh clobber" "gh pr create -t >! $T/x --help --fill"
expect 0 "pr create --help >| x" "gh pr create --help >| $T/x"

# #90: fail closed: a help word counts only after plain words; redirections are no arguments; zsh >! is >|
expect 2 "pr create --title x >! --help: zsh clobber target, not help (#71 D2)" "gh pr create --title x >! --help"
expect 2 "pr create -t >|x --help" "gh pr create -t >|$T/x --help --fill"
expect 2 "pr create \$X --help: a variable before help" "gh pr create \$X --help"
expect 2 "pr create \`x\` --help: a substitution before help" "gh pr create \`echo -t\` --help"
expect 2 "pr create --title a* --help: a glob before help" "gh pr create --title a* --help"
expect 2 "pr merge --subject x >! --help && echo: merge chain" "gh pr merge 5 --subject x >! --help && echo x"
expect 0 "pr create --draft --help >/dev/null: redirect after help" "gh pr create --draft --help >/dev/null"
expect 2 "issue edit: a redirect target is no flag" "gh issue edit 1 > --body-file --body-file $T/empty.md"
expect 2 "issue edit: zsh >! takes the next word as its target" "gh issue edit 1 >! --body-file --body-file $T/empty.md"
expect 2 "issue edit: 2>&1 before the body flag" "gh issue edit 1 2>&1 --body-file $T/empty.md"
expect 2 "gh >x pr create: a redirect before the group" "gh >$T/x pr create --fill"
expect 2 "gh 2>/dev/null issue edit: an fd word before the group" "gh 2>/dev/null issue edit 1 --body-file $T/empty.md"
expect 2 "gh {fd}>x pr create: a named fd before the group" "gh {fd}>$T/x pr create --fill"
expect 2 "--body-file 2>/dev/null x: the fd is no path" "gh issue edit 1 --body-file 2>/dev/null $T/empty.md"
expect 0 "--body-file 2 >/dev/null: a path named 2" "gh issue edit 1 --body-file 2 >/dev/null"
expect 0 "quoted >! is text" "gh pr create --title '>!' --body-file $T/good.md"

# #88: a --body-file path is resolved the way the shell would; what cannot be resolved blocks
expect 2 "S=dir; body-file \$S/empty" "S=$T; gh issue edit 1 --body-file \$S/empty.md"
expect 2 "S=dir && body-file \$S/empty" "S=$T && gh issue edit 1 --body-file \$S/empty.md"
expect 2 "S=dir newline body-file \$S/empty" "S=$T
gh issue edit 1 --body-file \$S/empty.md"
expect 2 "export S, \${S}/empty" "export S=$T; gh issue edit 1 --body-file \${S}/empty.md"
expect 2 "quoted \"\$S/empty\"" "S=$T; gh issue edit 1 --body-file \"\$S/empty.md\""
expect 2 "--body-file=\$S/empty" "S=$T; gh issue edit 1 --body-file=\$S/empty.md"
expect 2 "-F \$S/empty" "S=$T; gh issue create --title t -F \$S/empty.md"
expect 2 "a variable built from another" "S=$T; B=\$S/empty.md; gh issue edit 1 --body-file \$B"
expect 2 "the last assignment wins" "S=/nonexistent; S=$T; gh issue edit 1 --body-file \$S/empty.md"
expect 0 "S=dir; body-file \$S/good" "S=$T; gh issue edit 1 --body-file \$S/plain.md"
expect 2 "pr create \$S/no-closes" "S=$T; gh pr create --title x --body-file \$S/no-closes.md"
expect 0 "pr create \$S/good" "S=$T; gh pr create --title x --body-file \$S/good.md"
expect 2 "pr edit \$S/fragment" "S=$T; gh pr edit 5 --body-file \$S/no-closes.md"
expect 2 "issue comment \$S/unmarked" "S=$T; gh issue comment 5 --body-file \$S/plain.md"
expect 0 "issue comment \$S/marked" "S=$T; gh issue comment 5 --body-file \$S/marked.md"
GUARD_TEST_DIR=$T expect 2 "a variable from the environment" "gh issue edit 1 --body-file \$GUARD_TEST_DIR/empty.md"
HOME=$T expect 2 "~/ is HOME" "gh issue edit 1 --body-file ~/empty.md"
HOME=$T expect 2 "\$HOME" "gh issue edit 1 --body-file \$HOME/empty.md"
expect 2 "cd dir && relative path" "cd $T && gh issue edit 1 --body-file empty.md" /
expect 2 "cd \$S && relative path" "S=$T; cd \$S; gh issue edit 1 --body-file empty.md" /
expect 0 "cd dir && good relative path" "cd $T && gh issue edit 1 --body-file plain.md" /
expect 2 "unresolvable: \$(mktemp)" "gh issue edit 1 --body-file \$(mktemp)"
expect 2 "unresolvable: \${S:-x}" "gh issue edit 1 --body-file \${S:-x}/a.md"
expect 2 "unresolvable: \$1" "gh issue edit 1 --body-file \$1"
expect 2 "unresolvable: an unset variable" "gh issue edit 1 --body-file \$GUARD_UNSET_VAR_X/a.md"
expect 2 "unresolvable: a variable built at run time" "S=\$(mktemp -d); gh issue edit 1 --body-file \$S/b.md"
expect 2 "unresolvable: a backtick value" "S=\`mktemp -d\`; gh issue edit 1 --body-file \$S/b.md"
expect 2 "unresolvable: relative path after an unresolvable cd" "cd \$(mktemp -d) && gh issue edit 1 --body-file b.md"
expect 2 "unresolvable: pr create" "gh pr create --title x --body-file \"\$(mktemp)\""
GUARD_TEST_DIR=/nonexistent expect 0 "a prefix assignment of the gh call does not count" "GUARD_TEST_DIR=$T gh issue edit 1 --body-file \$GUARD_TEST_DIR/empty.md"
expect 2 "a prefix assignment, nothing in the environment: unresolvable" "GUARD_UNSET_VAR_X=$T gh issue edit 1 --body-file \$GUARD_UNSET_VAR_X/empty.md"
expect 0 "resolved but missing at hook time" "S=$T; gh issue edit 1 --body-file \$S/later.md"
expect 0 "--body-file - is stdin" "gh issue edit 1 --body-file - <$T/plain.md"

# #96: a guarded call wrapped in bash|sh|zsh -c is checked like a direct one
expect 2 "zsh -c pr create without body" "zsh -c \"gh pr create --title x\""
expect 0 "bash -c pr create good body" "bash -c 'gh pr create --title x --body-file $T/good.md'"
expect 2 "bash -c pr create no Closes" "bash -c 'gh pr create --title x --body-file $T/no-closes.md'"
expect 2 "bash -c issue edit empty body-file" "bash -c 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "sh -c issue edit empty" "sh -c 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -lc issue edit empty" "bash -lc 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "/bin/zsh -c issue edit empty" "/bin/zsh -c 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -c after cd &&" "cd /tmp && bash -c 'gh issue edit 1 --body-file $T/empty.md'"
expect 0 "bash -c issue edit good" "bash -c 'gh issue edit 1 --body-file $T/plain.md'"
expect 2 "bash -c unmarked comment" "bash -c 'gh issue comment 5 --body plain'"
expect 0 "bash -c marked comment" "bash -c 'gh issue comment 5 --body-file $T/marked.md'"
expect 2 "bash -c pr edit fragment" "bash -c 'gh pr edit 5 --body-file $T/no-closes.md'"
expect 2 "bash -c check --wait" "bash -c 'orca orchestration check --wait'"
expect 2 "bash -c unresolvable body-file" "bash -c 'gh issue edit 1 --body-file \$(mktemp)'"
expect 2 "outer S= inherited by a double-quoted script" "S=$T; bash -c \"gh issue edit 1 --body-file \$S/empty.md\""
expect 0 "outer S= inherited, good file" "S=$T; bash -c \"gh issue edit 1 --body-file \$S/plain.md\""
expect 2 "inner cd followed" "bash -c 'cd $T && gh issue edit 1 --body-file empty.md'" /
expect 2 "inner assignment followed" "bash -c 'S=$T; gh issue edit 1 --body-file \$S/empty.md'"
expect 0 "bash -c help call" "bash -c 'gh pr create --help'"
expect 2 "nested twice" "bash -c \"zsh -c 'gh issue edit 1 --body-file $T/empty.md'\""
expect 0 "nested three times is not followed" "bash -c \"zsh -c \\\"sh -c 'gh issue edit 1 --body-file $T/empty.md'\\\"\""
expect 2 "bash -c -- script (review)" "bash -c -- 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -c with options before the script" "bash -c -e -o pipefail 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -c +x then script" "bash -c +x 'gh issue edit 1 --body-file $T/empty.md'"
expect 0 "bash -c -- good script" "bash -c -- 'gh issue edit 1 --body-file $T/plain.md'"
expect 2 "merge inside bash -c --, chained" "bash -c -- 'gh pr merge 5 && echo x'"
expect 2 "merge inside bash -c -e, chained" "bash -c -e 'gh pr merge 5; echo x'"
expect 2 "bash -c -o at the end: no crash, other calls still checked (delta review)" "gh pr create --title x; bash -c -o"
expect 2 "bash -c -O extglob then script" "bash -c -O extglob 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -c +O extglob then script" "bash -c +O extglob 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "merge in bash -c -O extglob, chained" "bash -c -O extglob 'gh pr merge 5; echo x'"
expect 2 "bash -c -eo pipefail bundle then script" "bash -c -eo pipefail 'gh issue edit 1 --body-file $T/empty.md'"
expect 0 "bash -c -O at the end" "bash -c -O"
# every o/O in an option bundle takes the next word (bash 3.2 and /bin/sh checked; zsh refuses -oe) (#96 delta review 2, #114)
expect 2 "bash -c -oe pipefail: value-taking letter at the start of a bundle" "bash -c -oe pipefail 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -c -Oe extglob: -O at the start of a bundle" "bash -c -Oe extglob 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -c -eo pipefail: o at the end" "bash -c -eo pipefail 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -c -eoe pipefail: o in the middle" "bash -c -eoe pipefail 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -c -ooe pipefail nounset: repeated oo then e" "bash -c -ooe pipefail nounset 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -c -oeo pipefail nounset: o twice, not adjacent" "bash -c -oeo pipefail nounset 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -c -oO pipefail extglob: o and O" "bash -c -oO pipefail extglob 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -c -eOo extglob pipefail: O then o" "bash -c -eOo extglob pipefail 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -c +oe pipefail: +o form at the start" "bash -c +oe pipefail 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -c +Oo extglob pipefail: +Oo form" "bash -c +Oo extglob pipefail 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -c -oe pipefail -e: bundle then another option" "bash -c -oe pipefail -e 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -c -oe pipefail --: bundle then --" "bash -c -oe pipefail -- 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -co pipefail: o after c in the same bundle" "bash -co pipefail 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -oc pipefail: c after o in the same bundle" "bash -oc pipefail 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -oec pipefail: bundle with o before c" "bash -oec pipefail 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -o pipefail -c: options before -c" "bash -o pipefail -c 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -eo pipefail -c: bundle before -c" "bash -eo pipefail -c 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -O extglob -c: -O before -c" "bash -O extglob -c 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -c -o pipefail -o nounset: two separate -o" "bash -c -o pipefail -o nounset 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash --norc -c: long option before -c" "bash --norc -c 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash --rcfile /dev/null -c: long option with a value before -c" "bash --rcfile /dev/null -c 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -cc: c twice in a bundle" "bash -cc 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "bash -c -ec: c in a later bundle" "bash -c -ec 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "sh -oe bundle" "sh -c -oe pipefail 'gh issue edit 1 --body-file $T/empty.md'"
expect 2 "merge in -oe bundle, chained" "bash -c -oe pipefail 'gh pr merge 5; echo x'"
expect 0 "good body in an -oe bundle" "bash -c -oe pipefail 'gh issue edit 1 --body-file $T/plain.md'"
expect 2 "--: end of options, then script" "bash -c -oe pipefail -- 'gh issue edit 1 --body-file $T/empty.md'"
expect 0 "-- before -c: -c is a script file, not an option" "bash -- -c 'gh issue edit 1 --body-file $T/empty.md'"
expect 0 "-oe with no value and no script" "bash -c -oe"
expect 0 "-oe with only the value" "bash -c -oe pipefail"
expect 0 "-ooe missing the second value" "bash -c -ooe pipefail"
expect 2 "a bad call before a value-starved bundle" "gh pr create --title x; bash -c -oe pipefail"
expect 0 "bash -c echo mentions pr create" "bash -c 'echo gh pr create'"
expect 0 "bash script file" "bash script.sh gh pr create"
expect 0 "bash -c with no script" "bash -c"
expect 2 "bash -c then a direct bad call" "bash -c 'echo hi'; gh issue edit 1 --body-file $T/empty.md"

# #116: option rules per shell. `real` pins what the shell itself does with a form (S = the script), so each guard case
# below rests on measured behaviour; skipped when the shell is missing. The guard must find the word a shell runs; a
# form the shell refuses may parse any way (fail closed).
real() { # real <yes|no> <shell> <args…>
  local want=$1 sh=$2 a=() w out got; shift 2
  command -v "$sh" >/dev/null || return 0
  for w in "$@"; do if [ "$w" = S ]; then a+=("printf %s:%s RA N"); else a+=("$w"); fi; done
  out=$(cd "$T" && ZDOTDIR=$T "$sh" "${a[@]}" </dev/null 2>&1); n=$((n + 1))
  case $out in *RA:N*) got=yes ;; *) got=no ;; esac
  [ "$got" = "$want" ] || { fail=$((fail + 1)); echo "FAIL [real: $sh $*] want runs=$want: $out"; }
}
E="gh issue edit 1 --body-file $T/empty.md"
# zsh: -O / +O are plain flags
real yes zsh -c -O S; real yes zsh -cO S; real yes zsh -Oc S; real yes zsh -c +O S; real yes zsh -O -c S
expect 2 "zsh -c -O: -O is a plain flag in zsh" "zsh -c -O '$E'"
expect 2 "zsh -cO: O after c in a bundle" "zsh -cO '$E'"
expect 2 "zsh -Oc: O before c in a bundle" "zsh -Oc '$E'"
expect 2 "zsh -c +O" "zsh -c +O '$E'"
expect 2 "zsh -O -c: -O before -c" "zsh -O -c '$E'"
expect 2 "/bin/zsh -c -O" "/bin/zsh -c -O '$E'"
expect 2 "merge in zsh -c -O, chained" "zsh -c -O 'gh pr merge 5; echo x'"
expect 2 "merge in zsh -c +O, chained" "zsh -c +O 'gh pr merge 5; echo x'"
expect 0 "good body in zsh -c -O" "zsh -c -O 'gh issue edit 1 --body-file $T/plain.md'"
expect 0 "zsh -c -O extglob: zsh runs extglob, not the gh call" "zsh -c -O extglob '$E'"
# zsh: -o / +o take the rest of their word, else the next word
real yes zsh -c -oerrexit S; real yes zsh -c -eoerrexit S; real yes zsh -c -o errexit S; real yes zsh -co errexit S
real yes zsh -c +o errexit S; real yes zsh -c -eo errexit S; real yes zsh -c +Oo errexit S; real no zsh -c -oe errexit S
expect 2 "zsh -c -oerrexit: value in the same word" "zsh -c -oerrexit '$E'"
expect 2 "zsh -c -eoerrexit: value after e o" "zsh -c -eoerrexit '$E'"
expect 2 "zsh -c -o errexit" "zsh -c -o errexit '$E'"
expect 2 "zsh -co errexit: o last in the bundle takes the next word" "zsh -co errexit '$E'"
expect 2 "zsh -c +o errexit" "zsh -c +o errexit '$E'"
expect 2 "zsh -c -eo errexit" "zsh -c -eo errexit '$E'"
expect 2 "zsh -c +Oo errexit: plain O, then o" "zsh -c +Oo errexit '$E'"
expect 2 "merge in zsh -c -oerrexit, chained" "zsh -c -oerrexit 'gh pr merge 5; echo x'"
expect 0 "zsh -c -o with no value: no crash" "zsh -c -o"
expect 2 "a bad call before a value-starved zsh -c -o" "gh pr create --title x; zsh -c -o"
# zsh: -b ends option processing after its word; long options take no value
real yes zsh -c -b S; real yes zsh -cb S; real yes zsh --emacs -c S; real no zsh -c -b -e S
real yes zsh -c -bo errexit S; real no zsh -c +b -e S
expect 2 "zsh -c -bo errexit: o in the -b word still takes the next word" "zsh -c -bo errexit '$E'"
expect 0 "zsh -c +b -e: +b ends the options too" "zsh -c +b -e '$E'"
expect 2 "zsh -c -b" "zsh -c -b '$E'"
expect 2 "zsh -cb" "zsh -cb '$E'"
expect 0 "zsh -c -b -e: -e is the script after -b" "zsh -c -b -e '$E'"
expect 2 "zsh --emacs -c: a long option takes no value" "zsh --emacs -c '$E'"
# dash: scanned like bash; o takes the next word, -O and long options are illegal
real yes dash -c S; real yes dash -c -o errexit S; real yes dash -co errexit S; real yes dash -c -oe errexit S
real no dash -c -O S; real no dash -c -O extglob S
expect 2 "dash -c" "dash -c '$E'"
expect 2 "/bin/dash -c" "/bin/dash -c '$E'"
expect 2 "dash -c -o errexit" "dash -c -o errexit '$E'"
expect 2 "dash -co errexit" "dash -co errexit '$E'"
expect 2 "dash -c -oe errexit" "dash -c -oe errexit '$E'"
expect 2 "merge in dash -c, chained" "dash -c 'gh pr merge 5; echo x'"
expect 0 "good body in dash -c" "dash -c 'gh issue edit 1 --body-file $T/plain.md'"
expect 0 "dash -c -o with no value: no crash" "dash -c -o"
# bash and sh keep their rules: every o / O takes the next word
real yes bash -c -O extglob S; real yes bash -cO extglob S; real yes bash -Oc extglob S; real yes bash -c +O extglob S
real no bash -c -O S; real no bash -cO S
expect 2 "sh -cO extglob" "sh -cO extglob '$E'"
expect 2 "bash -Oc extglob" "bash -Oc extglob '$E'"
expect 2 "sh -c +O extglob" "sh -c +O extglob '$E'"
expect 0 "bash -c -O: bash takes the script as -O's value, nothing runs" "bash -c -O '$E'"
expect 0 "bash -cO: the same in a bundle" "bash -cO '$E'"
expect 2 "ksh -c is scanned (#155)" "ksh -c '$E'"
# a bare + is a no-op option word in bash and dash and ends the options in zsh, like - (review of #154)
real yes bash -c + S; real yes dash -c + S; real yes zsh -c + S; real yes bash + -c S; real no zsh + -c S
expect 2 "bash -c + script" "bash -c + '$E'"
expect 2 "sh -c + script" "sh -c + '$E'"
expect 2 "dash -c + script" "dash -c + '$E'"
expect 2 "zsh -c + script: + ends the options" "zsh -c + '$E'"
expect 2 "bash + -c script" "bash + -c '$E'"
expect 2 "merge in dash -c +, chained" "dash -c + 'gh pr merge 5; echo x'"
expect 0 "zsh + -c: -c is a script file after +" "zsh + -c '$E'"
# zsh bundles: digits are option letters, a trailing - ends the options, trailing whitespace is ignored (review of #154)
real yes zsh -1c S; real yes zsh -c -1 S; real yes zsh -c -e1 S; real yes zsh -c- S; real yes zsh -ce- S; real yes zsh -c +- S
real no zsh -c -e-x S; real no bash -1c S; real no dash -c- S
expect 2 "zsh -1c: digit option in the -c bundle" "zsh -1c '$E'"
expect 2 "zsh -c -1: digit option" "zsh -c -1 '$E'"
expect 2 "zsh -c -e1" "zsh -c -e1 '$E'"
expect 2 "zsh -c-: a trailing - ends the options" "zsh -c- '$E'"
expect 2 "zsh -ce-" "zsh -ce- '$E'"
expect 2 "zsh -c +-" "zsh -c +- '$E'"
expect 0 "zsh -c- -e: -e is the script after the trailing -" "zsh -c- -e '$E'"
expect 2 "zsh '-c ': trailing whitespace in the bundle" "zsh '-c ' '$E'"
expect 2 "zsh -c '- ': a sign and whitespace only" "zsh -c '- ' '$E'"
expect 2 "zsh '-c  ' -e: whitespace, then more options" "zsh '-c  ' -e '$E'"
expect 2 "merge in zsh -1c, chained" "zsh -1c 'gh pr merge 5; echo x'"

# #155: shells without a measured model (ksh, mksh, ash, yash, busybox sh, csh, fish, …) are scanned fail closed: with a -c,
# every non-option word after the shell name is checked as a script; bash, sh, dash and zsh keep their models above
real yes ksh -c S; real yes ksh -c -o errexit S; real yes ksh -o errexit -c S; real yes ksh -c -- S
real yes csh -c S; real yes tcsh -fc S; real yes tcsh -c S
expect 2 "/bin/ksh -c" "/bin/ksh -c '$E'"
expect 0 "good body in ksh -c" "ksh -c 'gh issue edit 1 --body-file $T/plain.md'"
for sh in ksh93 rksh mksh oksh pdksh ash yash posh hush csh tcsh fish /usr/local/bin/mksh; do
  expect 2 "$sh -c" "$sh -c '$E'"
done
expect 2 "busybox sh -c" "busybox sh -c '$E'"
expect 2 "busybox ash -c" "busybox ash -c '$E'"
expect 2 "busybox hush -c" "busybox hush -c '$E'"
expect 0 "busybox with another applet is not a shell" "busybox echo -c '$E'"
expect 2 "ksh -c -o errexit" "ksh -c -o errexit '$E'"
expect 2 "ksh -o errexit -c" "ksh -o errexit -c '$E'"
expect 2 "ksh -c -- script" "ksh -c -- '$E'"
expect 2 "tcsh -fc" "tcsh -fc '$E'"
expect 2 "mksh -T x -c: an unknown option value does not hide the script" "mksh -T x -c '$E'"
expect 2 "fish --command=script" "fish --command='$E'"
expect 2 "fish --command script" "fish --command '$E'"
expect 2 "fish -c script" "fish -c '$E'"
expect 2 "merge in ksh -c, chained" "ksh -c 'gh pr merge 5; echo x'"
expect 0 "a lone merge in ksh -c" "ksh -c 'gh pr merge 5'"
expect 2 "merge in fish --command=, chained" "fish --command='gh pr merge 5; echo x'"
expect 0 "ksh without -c runs a script file, not scanned" "ksh script.sh 'gh pr create --title x'"
expect 2 "bash -c then ksh -c: two levels" "bash -c \"ksh -c '$E'\""
expect 2 "ksh -c then bash -c: two levels" "ksh -c \"bash -c '$E'\""
expect 0 "three levels with ksh are not followed" "bash -c \"zsh -c \\\"ksh -c '$E'\\\"\""
expect 0 "an argument with an apostrophe does not warn" "ksh -c 'gh issue edit 1 --body-file $T/plain.md' \"it's\""
out=$(jq -n --arg c "ksh -c 'gh issue edit 1 --body-file $T/plain.md' \"it's\"" '{tool_name:"Bash",tool_input:{command:$c}}' | bash "$DIR/guard.sh" 2>&1); n=$((n + 1))
[ -z "$out" ] || { fail=$((fail + 1)); echo "FAIL [ksh argument that does not lex: no warning] got: $out"; }
out=$(jq -n --arg c "ksh -c \"gh issue edit 1 --body-file x 'open\"" '{tool_name:"Bash",tool_input:{command:$c}}' | bash "$DIR/guard.sh" 2>&1); n=$((n + 1))
case $out in *unparsable*|*"could not parse"*|*WARNING*|*warning*) ;; *) fail=$((fail + 1)); echo "FAIL [ksh script that does not lex: warns] got: $out" ;; esac
expect 2 "an argument after the script is scanned too (accepted trade-off)" "ksh -c 'echo \"\$1\"' 'gh pr create --title x'"
expect 2 "a bad call before ksh -c with no script" "gh pr create --title x; ksh -c"
expect 0 "ksh -c with no script: no crash" "ksh -c"

# #155: env and nohup wrappers are stripped like a NAME=value prefix when a command follows them
expect 2 "env gh issue edit" "env $E"
expect 2 "/usr/bin/env gh issue edit" "/usr/bin/env $E"
expect 0 "env gh issue edit good" "env gh issue edit 1 --body-file $T/plain.md"
expect 2 "env zsh -c" "env zsh -c '$E'"
expect 2 "env bash -c" "env bash -c '$E'"
expect 2 "/usr/bin/env ksh -c" "/usr/bin/env ksh -c '$E'"
for o in "-i" "-" "-0" "-v" "-u NAME" "-uNAME" "--unset=NAME" "--unset NAME" "-P /bin" "-P/bin" "-a x" "--argv0=x" \
  "--ignore-signal=INT" "--ignore-signal" "--default-signal" "--block-signal=INT" "--debug" "--null" "--ignore-environment" \
  "--" "FOO=1 BAR=2" "-i -u X FOO=1" "-iv" "-iu X"; do
  expect 2 "env $o gh issue edit" "env $o $E"
done
printf 'x\n' >"$T/sub-good.md"; mkdir -p "$T/sub"; : >"$T/sub/rel.md"; printf 'x\n' >"$T/sub/good.md"
expect 2 "env -C DIR: a relative body file resolves against DIR" "env -C $T/sub gh issue edit 1 --body-file rel.md" /
expect 0 "env -C DIR: good relative body file" "env -C $T/sub gh issue edit 1 --body-file good.md" /
expect 2 "env --chdir=DIR" "env --chdir=$T/sub gh issue edit 1 --body-file rel.md" /
expect 2 "env --chdir DIR" "env --chdir $T/sub gh issue edit 1 --body-file rel.md" /
expect 2 "env -CDIR" "env -C$T/sub gh issue edit 1 --body-file rel.md" /
expect 0 "env -C relative DIR after cd" "cd $T && env -C sub gh issue edit 1 --body-file good.md" /
expect 2 "env -C unresolvable DIR: relative path blocks" "env -C \"\$(mktemp -d)\" gh issue edit 1 --body-file good.md"
expect 2 "env -C unset variable: relative path blocks" "env -C \$GUARD_UNSET_VAR_X gh issue edit 1 --body-file good.md"
expect 0 "env -C unresolvable DIR, absolute body path" "env -C \"\$(mktemp -d)\" gh issue edit 1 --body-file $T/plain.md"
expect 0 "env -C does not move later commands" "env -C $T/sub true; gh issue edit 1 --body-file good.md" "$T/sub"
expect 2 "env -C inside, then later relative path in the session cwd" "env -C $T/sub true; gh issue edit 1 --body-file rel.md" "$T/sub"
expect 2 "env -C DIR bash -c: the script runs in DIR" "env -C $T/sub bash -c 'gh issue edit 1 --body-file rel.md'" /
expect 0 "env -C DIR bash -c: good relative file in DIR" "env -C $T/sub bash -c 'gh issue edit 1 --body-file good.md'" /
expect 2 "two env -C, the second relative to the first" "env -C $T env -C sub gh issue edit 1 --body-file rel.md" /
expect 2 "env -S with -C inside" "env -S '-C $T/sub gh issue edit 1 --body-file rel.md'" /
# GNU env (getopt_long) takes any unique prefix of a long option: --spl is --split-string, --uns --unset (review of #163)
expect 2 "env --spl string" "env --spl '$E'"
expect 2 "env --spl=string" "env --spl='$E'"
expect 2 "env --uns X" "env --uns X $E"
expect 2 "env --unse=X" "env --unse=X $E"
expect 2 "env --arg x" "env --arg x $E"
expect 2 "env --ch DIR: relative body file in DIR" "env --ch $T/sub gh issue edit 1 --body-file rel.md" /
expect 0 "env --ch DIR: good relative body file" "env --ch $T/sub gh issue edit 1 --body-file good.md" /
expect 2 "env --ignore-e: a bool prefix" "env --ignore-e $E"
expect 2 "env --nu: --null" "env --nu $E"
expect 2 "env --ign: ambiguous (env errors), still scanned" "env --ign $E"
real yes env -S S
expect 2 "env -S string" "env -S '$E'"
expect 2 "env -S glued" "env -S'$E'"
expect 2 "env --split-string=" "env --split-string='$E'"
expect 2 "env --split-string string" "env --split-string '$E'"
expect 2 "env -S split words, then more arguments" "env -S 'gh issue edit' 1 --body-file $T/empty.md"
expect 2 "env -S with a shell -c inside" "env -S \"bash -c 'gh pr merge 5; echo x'\""
expect 0 "env -S good" "env -S 'gh issue edit 1 --body-file $T/plain.md'"
out=$(jq -n --arg c "env -S \"gh issue edit 1 'open\"" '{tool_name:"Bash",tool_input:{command:$c}}' | bash "$DIR/guard.sh" 2>&1); n=$((n + 1))
case $out in *WARNING*|*warning*|*parse*) ;; *) fail=$((fail + 1)); echo "FAIL [env -S that does not split: warns] got: $out" ;; esac
expect 2 "env merge && after" "env gh pr merge 5 && $MC after 5 x"
expect 2 "merge && bare env: env is a command" "gh pr merge 5 && env"
expect 2 "merge && env with a command" "gh pr merge 5 && env X=1 printenv X"
expect 0 "a lone env is no gh call" "env"
GUARD_TEST_DIR=/nonexistent expect 0 "env NAME=v alone sets nothing the guard tracks" "env GUARD_TEST_DIR=$T; gh issue edit 1 --body-file \$GUARD_TEST_DIR/empty.md"
expect 2 "nohup gh pr merge && echo" "nohup gh pr merge 5 && echo x"
expect 2 "nohup gh issue edit" "nohup $E"
expect 2 "env nohup ksh -c" "env nohup ksh -c '$E'"
expect 2 "nohup env -i zsh -c" "nohup env -i zsh -c '$E'"
expect 0 "nohup alone" "nohup"
expect 0 "env mentions only" "env | grep 'gh pr create'"

# #160: wrappers with their own option grammar (nice, timeout, sudo, xargs, stdbuf, setsid, caffeinate, exec, command, time;
# busybox <applet>, g-prefixed coreutils) are stripped like env, so the command after them is checked like a direct one
realw() { # realw <yes|no> <cmd> <args…>: S becomes the words of a printf that marks a run; measures where the wrapper finds its command
  local want=$1 a=() w out got; shift
  command -v "$1" >/dev/null || return 0
  for w in "$@"; do if [ "$w" = S ]; then a+=(printf %s:%s RA N); else a+=("$w"); fi; done
  out=$(cd "$T" && printf 'a\n' | "${a[@]}" 2>&1); n=$((n + 1))
  case $out in *RA:N*) got=yes ;; *) got=no ;; esac
  [ "$got" = "$want" ] || { fail=$((fail + 1)); echo "FAIL [realw: $*] want runs=$want: $out"; }
}
realw yes nice -n 5 S; realw yes nice -5 S; realw yes nice -n5 S; realw yes stdbuf -o L S; realw yes stdbuf -oL -eL S
realw yes caffeinate -i -t 1 S; realw yes xargs S; realw yes xargs -n 1 -P 2 S; realw yes xargs -I{} S; realw yes xargs -0 S
realw yes timeout 60 S; realw yes timeout -s KILL -k 5 60 S; realw yes timeout --signal=INT 60 S; realw yes setsid -f S
G="gh issue edit 1 --body-file $T/plain.md"
for w in "nice -n 5" "nice -5" "nice -n5" "nice --adjustment=5" "nice --adj 5" "timeout 60" "timeout -s KILL -k 5 60" \
  "timeout --signal=INT 60" "timeout --foreground 60" "timeout -- 60" "gtimeout 60" "sudo -u x" "sudo -E -u x FOO=1" \
  "sudo --user=x" "sudo --user x" "sudo -nu x" "sudo -g staff --" "xargs" "xargs -0 -n 1 -I{}" "xargs -P 4" "xargs -i" \
  "xargs --max-args=1" "xargs --replace" "xargs -L 1 -r" "exec -a name" "exec -cl" "exec" "command -p" "command" "time -p" \
  "time" "stdbuf -o L" "stdbuf -oL -eL" "stdbuf --output=L" "setsid -f" "setsid --wait" "caffeinate -i -t 60" "caffeinate" \
  "nohup" "busybox env" "busybox nohup" "busybox timeout 60" "busybox nice -n 5" "/usr/bin/nice -n 5" "gnice -n 5" \
  "genv -i" "gxargs" "gstdbuf -o L" "sudo nice -n 5 timeout 60" "env nohup xargs" "command exec -a x"; do
  expect 2 "$w gh issue edit" "$w $E"
  expect 0 "$w good body" "$w $G"
  expect 2 "$w merge chain" "$w gh pr merge 5 && echo x"
done
expect 2 "sudo bash -c" "sudo bash -c '$E'"
expect 2 "nice zsh -c" "nice -n 5 zsh -c '$E'"
expect 2 "xargs sh -c" "xargs sh -c '$E'"
expect 2 "timeout ksh -c" "timeout 60 ksh -c '$E'"
expect 0 "a lone wrapped merge" "timeout 60 gh pr merge 5"
expect 0 "a lone sudo merge" "sudo -u x gh pr merge 5"
expect 0 "a lone nohup timeout merge" "nohup timeout 60 gh pr merge 5"
# a wrapper with nothing after its own words is itself the command
for w in "nice" "nice -n 5" "timeout 60" "sudo -u x" "xargs" "setsid" "caffeinate -t 5" "stdbuf -o L"; do
  expect 2 "merge && $w alone: a chain" "gh pr merge 5 && $w"
  expect 0 "$w alone" "$w"
done
expect 0 "timeout with a missing value: no crash" "timeout -s"
expect 0 "sudo with a missing value: no crash" "sudo -u"
# a word after the command is never read as a wrapper option
expect 0 "nice echo gh pr merge; ls" "nice echo gh pr merge 5; ls"
expect 0 "xargs -n 1 echo gh pr create" "xargs -n 1 echo gh pr create --title x"
expect 0 "timeout 60 echo gh pr create" "timeout 60 echo gh pr create --title x"
expect 2 "command -v gh pr merge chained: fail closed (accepted trade-off)" "command -v gh pr merge 5 && echo x"
# sudo -D DIR moves the call like env -C; sudo -i makes the cwd unknown
expect 2 "sudo -D DIR: relative body file in DIR" "sudo -D $T/sub gh issue edit 1 --body-file rel.md" /
expect 0 "sudo -D DIR: good relative body file" "sudo -D $T/sub gh issue edit 1 --body-file good.md" /
expect 2 "sudo --chdir=DIR" "sudo --chdir=$T/sub gh issue edit 1 --body-file rel.md" /
expect 2 "sudo -DDIR" "sudo -D$T/sub gh issue edit 1 --body-file rel.md" /
expect 2 "sudo -i: relative body file blocks" "sudo -i gh issue edit 1 --body-file plain.md"
expect 2 "sudo -iu x: relative body file blocks" "sudo -iu x gh issue edit 1 --body-file plain.md"
expect 2 "sudo --login: relative body file blocks" "sudo --login gh issue edit 1 --body-file plain.md"
expect 0 "sudo -i: absolute good body file" "sudo -i gh issue edit 1 --body-file $T/plain.md"
expect 2 "sudo -i: absolute empty body file" "sudo -i gh issue edit 1 --body-file $T/empty.md"
# command, exec and time run in the current shell: a cd behind them moves later commands; nice, sudo and timeout do not
expect 2 "command cd DIR moves the cwd" "command cd $T/sub; gh issue edit 1 --body-file rel.md" /
expect 0 "command cd DIR: good file there" "command cd $T/sub; gh issue edit 1 --body-file good.md" /
expect 2 "time cd DIR moves the cwd" "time cd $T/sub; gh issue edit 1 --body-file rel.md" /
expect 0 "nice cd DIR moves no cwd" "nice cd $T/sub; gh issue edit 1 --body-file rel.md" "$T"
expect 0 "sudo cd DIR moves no cwd" "sudo cd $T/sub; gh issue edit 1 --body-file rel.md" "$T"
expect 2 "nice cd DIR: rel.md still read in the session cwd" "nice cd $T; gh issue edit 1 --body-file rel.md" "$T/sub"
# GH_REPO after sudo targets another repo, as for env
expect 0 "sudo GH_REPO= another repo: project check skipped" "sudo GH_REPO=other/repo gh pr create --title x --body-file $T/no-e2e.md"
# review of #167: sudo --host takes a value (as --user does); a path-qualified time, command or exec is an external binary
for o in "--host h" "--host=h" "--ho h" "-hh"; do
  expect 2 "sudo $o gh issue edit" "sudo $o $E"
  expect 2 "sudo $o merge chain" "sudo $o gh pr merge 5 && echo x"
done
expect 0 "/usr/bin/time cd DIR moves no cwd" "/usr/bin/time cd $T/sub; gh issue edit 1 --body-file rel.md" "$T"
expect 0 "/usr/bin/command cd DIR moves no cwd" "/usr/bin/command cd $T/sub; gh issue edit 1 --body-file rel.md" "$T"
expect 0 "gtime cd DIR moves no cwd (GNU time is a binary)" "gtime cd $T/sub; gh issue edit 1 --body-file rel.md" "$T"
expect 2 "gtime -p" "gtime -p $E"
expect 2 "gtime -o f" "gtime -o f $E"

# #160: rbash (bash model), lksh and pwsh/powershell (fail-closed scan, case-insensitive -c) are shells
real yes rbash -c S; real yes rbash -c -O extglob S; real no rbash -c -O S
expect 2 "rbash -c" "rbash -c '$E'"
expect 2 "rbash -c -O extglob" "rbash -c -O extglob '$E'"
expect 2 "rbash --norc -c" "rbash --norc -c '$E'"
expect 0 "good body in rbash -c" "rbash -c '$G'"
expect 2 "merge in rbash -c, chained" "rbash -c 'gh pr merge 5; echo x'"
expect 2 "lksh -c" "lksh -c '$E'"
for o in "-c" "-Command" "-command" "-co" "-CommandWithArgs" "-cwa" "-NoProfile -c" "--command" "-NonInteractive -Command"; do
  expect 2 "pwsh $o" "pwsh $o '$E'"
done
expect 2 "powershell -c" "powershell -c '$E'"
expect 2 "/usr/local/bin/pwsh -c" "/usr/local/bin/pwsh -c '$E'"
expect 0 "good body in pwsh -c" "pwsh -c '$G'"
expect 2 "merge in pwsh -c, chained" "pwsh -c 'gh pr merge 5; echo x'"
expect 0 "pwsh -File runs a file" "pwsh -File x.ps1 '$E'"
expect 0 "pwsh without a command option runs a file" "pwsh script.ps1 '$E'"
expect 2 "busybox env bash -c" "busybox env bash -c '$E'"
# review of #167: pwsh joins every word after its command option into one script, so unquoted or split words are checked joined
expect 2 "pwsh -c unquoted words" "pwsh -c $E"
expect 2 "pwsh -Command unquoted words" "pwsh -Command $E"
expect 2 "pwsh -c split merge chain" "pwsh -c 'gh pr merge 5;' echo x"
expect 2 "pwsh -NoProfile -c split body" "pwsh -NoProfile -c gh issue edit 1 '--body-file' $T/empty.md"
expect 0 "pwsh -c unquoted good body" "pwsh -c $G"
expect 0 "pwsh -c a lone merge, unquoted" "pwsh -c gh pr merge 5"
# delta review of #167: an earlier option containing a c (-NonInteractive, -ExecutionPolicy) does not move the join start
expect 2 "pwsh -NonInteractive -c unquoted words" "pwsh -NonInteractive -c $E"
expect 2 "pwsh -ExecutionPolicy Bypass -c split merge chain" "pwsh -ExecutionPolicy Bypass -c 'gh pr merge 5;' echo x"
expect 2 "pwsh -NoProfile -NonInteractive -Command merge && echo" "pwsh -NoProfile -NonInteractive -Command gh pr merge 5 '&&' echo x"
expect 2 "pwsh -WorkingDirectory d -Command unquoted words" "pwsh -WorkingDirectory d -Command $E"

# #160: every \$(…) body, quoted or not, is checked as its own command placed just before the command it sits in; the word
# keeps a placeholder, so an unquoted \$(…) no longer splits its command
expect 2 "env -C \$(mktemp -d): cwd unknown, relative path blocks" "env -C \$(mktemp -d) gh issue edit 1 --body-file plain.md"
expect 0 "env -C \$(mktemp -d), absolute good body" "env -C \$(mktemp -d) gh issue edit 1 --body-file $T/plain.md"
expect 2 "sudo -D \$(mktemp -d): relative path blocks" "sudo -D \$(mktemp -d) gh issue edit 1 --body-file plain.md"
expect 2 "cd \$(…) && relative path blocks" "cd \$(mktemp -d) && gh issue edit 1 --body-file plain.md"
expect 2 "-R \$(…) then an empty body" "gh issue edit 1 -R \$(echo a/b) --body-file $T/empty.md"
expect 2 "echo \"\$(E)\"" "echo \"\$($E)\""
expect 2 "echo \$(E)" "echo \$($E)"
expect 2 "x=\$(unmarked issue comment)" "x=\$(gh issue comment 5 --body-file $T/plain.md)"
expect 2 "x=\"\$(unmarked issue comment)\"" "x=\"\$(gh issue comment 5 --body-file $T/plain.md)\""
expect 2 "nested \$(\$(E))" "echo \"\$(echo \$($E))\""
expect 0 "a title from \$(git log) with a good body" "gh pr create --title \"\$(git log -1 --pretty=%s)\" --body-file good.md"
expect 0 "an unquoted title substitution with a good body" "gh pr create --title \$(date) --body-file good.md"
expect 2 "an unquoted title substitution, no body" "gh pr create --title \$(date) --fill"
expect 2 "merge in an unquoted substitution, echo consumes it" "echo \$(gh pr merge 5)"
expect 2 "merge in a quoted substitution, echo consumes it" "echo \"\$(gh pr merge 5)\""
expect 2 "merge in a substitution in an if" "if true; then echo \$(gh pr merge 5); fi"
expect 0 "x=\$(merge) alone" "x=\$(gh pr merge 5)"
expect 0 "x=\"\$(merge)\" alone" "x=\"\$(gh pr merge 5)\""
expect 0 "merge of a number from a substitution" "gh pr merge \"\$(gh pr list --json number -q .[0].number)\""
expect 0 "merge of a number from an unquoted substitution" "gh pr merge \$(gh pr list --json number -q .[0].number)"
expect 0 "merge with a redirect and a substitution" "gh pr merge 5 2>&1 --subject \$(date)"
expect 2 "S=dir; x=\$(E with \$S)" "S=$T; x=\$(gh issue edit 1 --body-file \$S/empty.md)"
expect 2 "cd dir && echo \$(relative empty)" "cd $T && echo \$(gh issue edit 1 --body-file empty.md)" /
expect 0 "cd dir && echo \$(relative good)" "cd $T && echo \$(gh issue edit 1 --body-file plain.md)" /
expect 2 "substitution after a pipe" "true | echo \$($E)"
expect 2 "two substitutions in one command" "echo \$(true) \"\$($E)\""
expect 2 "substitution in a heredoc line, then the body" "cat <<EOF >\$(mktemp)
\$(gh pr create --fill)
EOF
$E"
expect 0 "substitution text in a quoted heredoc body is no command" "cat <<'EOF'
\$($E)
EOF"

# #97: an inline body that is one $(cat file) / $(<file) is checked like --body-file, failing closed
expect 2 "issue edit \$(cat empty)" "gh issue edit 1 --body \"\$(cat $T/empty.md)\""
expect 2 "issue edit \$(cat blank)" "gh issue edit 1 --body \"\$(cat $T/blank.md)\""
expect 0 "issue edit \$(cat good)" "gh issue edit 1 --body \"\$(cat $T/plain.md)\""
expect 2 "issue create -b \$(cat empty)" "gh issue create --title t -b \"\$(cat $T/empty.md)\""
expect 2 "--body=\$(cat empty)" "gh issue edit 1 --body=\"\$(cat $T/empty.md)\""
expect 2 "unquoted \$(cat empty)" "gh issue edit 1 --body \$(cat $T/empty.md)"
expect 2 "\$(<empty)" "gh issue edit 1 --body \"\$(<$T/empty.md)\""
expect 2 "\$(< empty) with spaces" "gh issue edit 1 --body \"\$( < $T/empty.md )\""
expect 2 "cat with a quoted path" "gh issue edit 1 --body \"\$(cat '$T/empty.md')\""
expect 2 "cat -- path" "gh issue edit 1 --body \"\$(cat -- $T/empty.md)\""
expect 2 "missing file blocks" "gh issue edit 1 --body \"\$(cat $T/later.md)\""
expect 2 "a directory blocks" "gh issue edit 1 --body \"\$(cat $T)\""
expect 2 "cat - (stdin) blocks" "gh issue edit 1 --body \"\$(cat -)\" <$T/plain.md"
expect 2 "pr create \$(cat no-closes)" "gh pr create --title x --body \"\$(cat $T/no-closes.md)\""
expect 2 "pr create \$(cat no-attr)" "gh pr create --title x --body \"\$(cat $T/no-attr.md)\""
expect 0 "pr create \$(cat good)" "gh pr create --title x --body \"\$(cat $T/good.md)\""
expect 2 "pr edit \$(cat fragment)" "gh pr edit 5 --body \"\$(cat $T/no-closes.md)\""
expect 2 "issue comment \$(cat unmarked)" "gh issue comment 5 --body \"\$(cat $T/plain.md)\""
expect 0 "issue comment \$(cat marked)" "gh issue comment 5 --body \"\$(cat $T/marked.md)\""
expect 2 "issue comment \$(cat long marked) fails decide.sh check" "gh issue comment 5 --body \"\$(cat $T/marked-long.md)\""
expect 2 "S=dir; \$(cat \$S/empty)" "S=$T; gh issue edit 1 --body \"\$(cat \$S/empty.md)\""
expect 2 "cd dir && \$(cat relative empty)" "cd $T && gh issue edit 1 --body \"\$(cat empty.md)\"" /
expect 0 "cd dir && \$(cat relative good)" "cd $T && gh issue edit 1 --body \"\$(cat plain.md)\"" /
HOME=$T expect 2 "\$(cat ~/empty)" "gh issue edit 1 --body \"\$(cat ~/empty.md)\""
expect 2 "unresolvable \$(cat \$(mktemp))" "gh issue edit 1 --body \"\$(cat \$(mktemp))\""
expect 2 "unresolvable \$(cat \$1)" "gh issue edit 1 --body \"\$(cat \$1)\""
expect 2 "unresolvable \$(cat unset var)" "gh issue edit 1 --body \"\$(cat \$GUARD_UNSET_VAR_X/a.md)\""
expect 0 "two files: not the one-file shape, unverifiable" "gh issue edit 1 --body \"\$(cat $T/empty.md $T/plain.md)\""
expect 0 "mixed text: unverifiable" "gh issue edit 1 --body \"intro \$(cat $T/empty.md)\""
expect 0 "another command: unverifiable" "gh issue edit 1 --body \"\$(head -5 $T/empty.md)\""
expect 0 "cat piped: unverifiable" "gh issue edit 1 --body \"\$(cat $T/empty.md | tr a b)\""
expect 0 "\$BODY: unverifiable" "gh issue edit 1 --body \"\$BODY\""
expect 2 "bash -c with \$(cat empty) (#96 + #97)" "bash -c 'gh issue edit 1 --body \"\$(cat $T/empty.md)\"'"
expect 2 "double-quoted bash -c with \$(cat empty)" "bash -c \"gh issue edit 1 --body \\\"\$(cat $T/empty.md)\\\"\""
expect 0 "bash -c with \$(cat good)" "bash -c 'gh issue edit 1 --body \"\$(cat $T/plain.md)\"'"
expect 0 "--title \$(cat empty) is no body" "gh issue edit 1 --title \"\$(cat $T/empty.md)\" --body-file $T/plain.md"

# #166: backticks, heredoc bodies and arithmetic hoist their substitutions like $(…); a group's redirect runs before the group
E="gh issue edit 1 --body-file $T/empty.md"; G="gh issue edit 1 --body-file $T/plain.md"
expect 2 "echo backtick E" "echo \`$E\`"
expect 2 "echo \"backtick E\"" "echo \"\`$E\`\""
expect 2 "x=backtick unmarked issue comment" "x=\`gh issue comment 5 --body-file $T/plain.md\`"
expect 2 "echo backtick merge: a chain" "echo \`gh pr merge 5\`"
expect 2 "echo \"backtick merge\": a chain" "echo \"\`gh pr merge 5\`\""
expect 0 "x=backtick merge alone" "x=\`gh pr merge 5\`"
expect 0 "a title from a backtick with a good body" "gh pr create --title \"\`git log -1 --format=%s\`\" --body-file $T/good.md"
expect 2 "backtick in \$( )" "echo \$(echo \`$E\`)"
expect 2 "\$( ) in a backtick" "echo \`echo \\\$($E)\`"
expect 2 "--body \"backtick cat empty\" (#97)" "gh issue edit 1 --body \"\`cat $T/empty.md\`\""
expect 0 "--body \"backtick cat good\" (#97)" "gh issue edit 1 --body \"\`cat $T/plain.md\`\""
expect 0 "backticks in single quotes are text" "echo '\`$E\`'"
expect 0 "an escaped backtick is text" "echo \\\`$E\\\`"
expect 0 "an unbalanced backtick: no crash" "echo \`$E"
expect 2 "\$(E) in an unquoted heredoc body" "cat <<EOF
\$($E)
EOF"
expect 2 "backtick E in an unquoted heredoc body" "cat <<EOF >/dev/null
text \`$E\` more
EOF"
expect 2 "merge in an unquoted heredoc body: the heredoc command follows" "cat <<EOF
\$(gh pr merge 5)
EOF"
expect 2 "<<-EOF body with a tab" "cat <<-EOF
	\$($E)
	EOF"
expect 2 "two heredocs on one line, the second expands" "cat <<'A'; cat <<B
\$($E)
A
\$($E)
B"
expect 0 "<<'EOF' body stays text" "cat <<'EOF'
\$($E)
EOF"
expect 0 "<<\"EOF\" body stays text" "cat <<\"EOF\"
\$($E)
EOF"
expect 0 "<<\\EOF body stays text" "cat <<\\EOF
\$($E)
EOF"
expect 0 "an escaped \$ in a heredoc body is text" "cat <<EOF
\\\$($E)
EOF"
expect 2 "a lone backtick in a heredoc body does not hide the next call" "cat <<EOF
a \`lone backtick
EOF
gh pr create --fill"
expect 0 "good body in a heredoc substitution" "cat <<EOF
\$($G)
EOF"
expect 2 "\$(( 1 + \$(merge) )) then another command" "echo \$(( 1 + \$(gh pr merge 5) ))"
expect 2 "\$(( 1 + \$(E) ))" "x=\$(( 1 + \$($E) ))"
expect 2 "(( \$(E) )) as a command" "(( \$($E) )) && true"
expect 2 "((merge) && echo): nested subshells, as on main" "((gh pr merge 5) && echo x)"
expect 2 "\$((merge) && echo): nested subshells, as on main" "echo \$((gh pr merge 5) && echo x)"
expect 0 "a shift in \$(( )) is no heredoc" "echo \$(( 1 << 2 )); gh issue edit 1 --body-file $T/plain.md"
expect 0 "{ merge; } 2>\"\$(mktemp)\": a lone merge" "{ gh pr merge 5; } 2>\"\$(mktemp)\""
expect 0 "{ merge; } 2>\$(mktemp) unquoted" "{ gh pr merge 5; } 2>\$(mktemp)"
expect 0 "if … fi >\"\$(mktemp)\": a lone merge" "if true; then gh pr merge 5; fi >\"\$(mktemp)\""
expect 0 "( merge ) 2>\"\$(mktemp)\": a lone merge" "( gh pr merge 5 ) 2>\"\$(mktemp)\""
expect 0 "for … done >\"\$(mktemp)\": a lone merge" "for i in 1; do gh pr merge 5; done >\"\$(mktemp)\""
expect 2 "{ merge; echo x; } 2>\"\$(mktemp)\" still chains" "{ gh pr merge 5; echo x; } 2>\"\$(mktemp)\""
expect 2 "{ merge; } 2>\"\$(mktemp)\"; echo x chains" "{ gh pr merge 5; } 2>\"\$(mktemp)\"; echo x"
expect 2 "a group redirect substitution is still checked" "{ true; } 2>\"\$($E)\""
# #166: wrappers without an option table before, and tools that hand a string to a shell
for w in "doas -u x" "doas -n" "ionice -c 3" "ionice -c3 -n7" "ionice --class idle" "chrt -o 0" "chrt --idle 0" "chrt --other" \
  "taskset 0x3" "taskset -c 0,1" "flock /tmp/l" "flock -w 5 /tmp/l" "flock -n /tmp/l" "unbuffer -p" "unbuffer" \
  "script -q /dev/null" "watch -n 5" "watch" "busybox flock /tmp/l" "busybox taskset 1"; do
  expect 2 "$w gh issue edit" "$w $E"
  expect 0 "$w good body" "$w $G"
  expect 2 "$w merge chain" "$w gh pr merge 5 && echo x"
done
for f in "flock /tmp/l -c" "flock -w 5 /tmp/l -c" "flock /tmp/l --command" "script -qc" "script -q -c" "script --command" \
  "script -c" "watch" "watch -n 5" "watch -x" "fish -C" "fish --init-command" "busybox watch"; do
  expect 2 "$f 'E'" "$f '$E' /dev/null"
  expect 0 "$f 'good'" "$f '$G' /dev/null"
  expect 2 "$f 'merge; echo'" "$f 'gh pr merge 5; echo x' /dev/null"
done
expect 2 "script --command='E'" "script --command='$E'"
expect 2 "fish --init-command='E'" "fish --init-command='$E'"
expect 0 "watch a lone merge" "watch 'gh pr merge 5'"
# #166: pwsh -EncodedCommand is decoded (base64 of UTF-16LE); -WorkingDirectory moves the script
enc() { printf '%s' "$1" | iconv -f UTF-8 -t UTF-16LE | base64 | tr -d '\n'; }
for o in -EncodedCommand -encodedcommand -e -ec -enc -EnCoDeD; do
  expect 2 "pwsh $o E" "pwsh $o $(enc "$E")"
  expect 0 "pwsh $o good" "pwsh $o $(enc "$G")"
done
expect 2 "pwsh -NoProfile -e merge chain" "pwsh -NoProfile -e $(enc 'gh pr merge 5; echo x')"
expect 2 "powershell -ec E" "powershell -ec $(enc "$E")"
expect 0 "pwsh -e that does not decode" "pwsh -e 'not base64!'"
expect 0 "pwsh -ExecutionPolicy Bypass -c good: -ex is no -e" "pwsh -ExecutionPolicy Bypass -c '$G'"
for o in -WorkingDirectory -wd -workingdir -wo; do
  expect 2 "pwsh $o DIR: relative body file in DIR" "pwsh $o $T/sub -c 'gh issue edit 1 --body-file rel.md'" /
  expect 0 "pwsh $o DIR: good relative body file" "pwsh $o $T/sub -c 'gh issue edit 1 --body-file good.md'" /
done
expect 2 "pwsh -wd unresolvable: relative path blocks" "pwsh -wd \"\$(mktemp -d)\" -c 'gh issue edit 1 --body-file good.md'"
expect 0 "pwsh -c … -wd inside the script is no option" "pwsh -c 'gh issue edit 1 --body-file good.md' -wd /nonexistent" "$T/sub"
# #166 lows: busybox time and an optioned time keyword run in a child; NAME=value behind a wrapper sets no shell variable
expect 0 "busybox time cd DIR moves no cwd" "busybox time cd $T/sub; gh issue edit 1 --body-file rel.md" "$T"
expect 0 "time -f x cd DIR moves no cwd" "time -f x cd $T/sub; gh issue edit 1 --body-file rel.md" "$T"
expect 2 "time -p cd DIR still moves the cwd" "time -p cd $T/sub; gh issue edit 1 --body-file rel.md" /
for w in nice "nice -n 5" nohup "timeout 60" sudo command "busybox time" xargs /usr/bin/time; do
  expect 2 "$w S=DIR sets no S: \$S/plain unresolved" "$w S=$T; gh issue edit 1 --body-file \$S/plain.md"
done
expect 0 "time S=DIR (keyword) sets S" "time S=$T; gh issue edit 1 --body-file \$S/plain.md"
expect 0 "S=DIR alone sets S" "S=$T; gh issue edit 1 --body-file \$S/plain.md"

# review of #170: a substitution in a heredoc body ends at the delimiter, a backslash-only body line does not hide the end,
# an unclosed backtick is text, pwsh -wd after other options, util-linux script -c in any position
for b in 'it`s' 'cost $(x' 'a `unclosed $(y' '\'; do
  expect 2 "heredoc body line $b, then a call after EOF" "cat <<EOF
$b
EOF
echo \`date\`; gh pr create --fill"
done
expect 2 "an unclosed backtick before a later line: the earlier call is checked" "gh pr create --fill
echo \`x"
expect 2 "an unclosed backtick after a call on the same line" "gh pr create --fill; echo \`x"
expect 2 "an unclosed backtick in double quotes after a call" "gh pr create --fill; echo \"\`x\""
for o in "-ExecutionPolicy Bypass" "-NonInteractive" "-ConfigurationName x" "-NoProfile -NonInteractive"; do
  expect 2 "pwsh $o -wd DIR: relative body file in DIR" "pwsh $o -wd $T/sub -c 'gh issue edit 1 --body-file rel.md'" /
  expect 0 "pwsh $o -wd DIR: good relative body file" "pwsh $o -wd $T/sub -c 'gh issue edit 1 --body-file good.md'" /
done
for f in "script --com=" "script --comm=" "script --comma="; do
  expect 2 "$f'E' (a unique prefix of --command)" "$f'$E' /dev/null"
done
expect 2 "script /dev/null --comm 'E'" "script /dev/null --comm '$E'"
expect 2 "script in bash -c in bash -c costs no level" "bash -c \"bash -c 'script -q /dev/null setsid -c gh pr create --fill'\""
expect 2 "watch in bash -c in bash -c costs no level" "bash -c \"bash -c 'watch gh pr merge 5; echo x'\""
expect 2 "BSD script FILE with a -c of the wrapped command" "script -q /dev/null setsid -c $E"
expect 2 "BSD script FILE bash -c merge chain" "script -q /dev/null bash -c 'gh pr merge 5; echo x'"
for f in "script -t -c" "script /dev/null -qc" "script /dev/null -q -c" "script /dev/null --quiet --command" "script -q /dev/null -c"; do
  expect 2 "$f 'E'" "$f '$E'"
  expect 2 "$f 'merge; echo'" "$f 'gh pr merge 5; echo x'"
  expect 0 "$f 'good'" "$f '$G'"
done

# pgrep -f wait loops (#200): a pattern that matches the command text also matches a forked copy of the shell (macOS: a
# background job or pipeline stage; Linux procps: the shell itself), so the loop never ends. Bash and Monitor alike.
for TOOL in Bash Monitor; do
  export TOOL
  expect 2 "$TOOL: while pgrep -f" 'while pgrep -f "node server" >/dev/null; do sleep 1; done'
  expect 2 "$TOOL: until ! pgrep -f" 'until ! pgrep -f vitest; do sleep 2; done; echo finished'
  expect 2 "$TOOL: pgrep -f in the loop body" 'while true; do pgrep -f x >/dev/null || break; sleep 1; done'
  expect 2 "$TOOL: pgrep -f in a substitution of the condition" 'while [ -n "$(pgrep -f vitest)" ]; do sleep 1; done'
  expect 2 "$TOOL: until with a backtick substitution" 'until [ -z "`pgrep -f vitest`" ]; do sleep 1; done'
  expect 2 "$TOOL: substitution in the loop body" 'while :; do n=$(pgrep -f vitest); [ -z "$n" ] && break; sleep 1; done'
  for o in -fl -af -lf -fi --full "-O 5 -f" "--older=5 -f" "-f -l" "-u me -f" "-f -d , --" "-U 501 -fl" "--uid=501 -f" "--uid 501 -f"; do
    expect 2 "$TOOL: options $o" "while pgrep $o vitest >/dev/null; do sleep 1; done"
  done
  expect 2 "$TOOL: path to pgrep" 'while /usr/bin/pgrep -f vitest; do sleep 1; done'
  expect 2 "$TOOL: behind timeout" 'while timeout 5 pgrep -f vitest; do sleep 1; done'
  expect 2 "$TOOL: inside bash -c" "bash -c 'while pgrep -f vitest; do sleep 1; done'"
  expect 2 "$TOOL: loop around bash -c" "while bash -c 'pgrep -f vitest'; do sleep 1; done"
  expect 2 "$TOOL: regex pattern that matches itself" 'while pgrep -f "node.*server"; do sleep 1; done'
  expect 2 "$TOOL: multi-line script" $'cd /tmp\nuntil ! pgrep -f "bash test.sh" >/dev/null\ndo\n  sleep 5\ndone\necho "suite done"'
  expect 2 "$TOOL: nested loop" 'for i in 1 2; do while pgrep -f vitest; do sleep 1; done; done'
  expect 2 "$TOOL: negated condition" 'while ! pgrep -f "vite" >/dev/null; do sleep 1; done'
  expect 0 "$TOOL: bracket pattern skips itself" "while pgrep -f '[n]ode server' >/dev/null; do sleep 1; done"
  expect 0 "$TOOL: -x anchors the pattern to the whole command line" "while pgrep -fx 'node server.js' >/dev/null; do sleep 1; done"
  expect 2 "$TOOL: -x on a multi-line loop (ERE dot matches a newline)" $'while pgrep -fx \'.*vitest.*\' >/dev/null\ndo sleep 1\ndone'
  expect 0 "$TOOL: --exact" "while pgrep --exact -f vitest; do sleep 1; done"
  expect 2 "$TOOL: -x with a pattern that matches any line" "while pgrep -fx '.*vitest.*'; do sleep 1; done"
  expect 0 "$TOOL: the value of -O is no pattern" "while pgrep -O 5 -f '[v]itest'; do sleep 1; done"
  expect 0 "$TOOL: a POSIX class reads as pgrep reads it" "while pgrep -f 'node[[:space:]]server' >/dev/null; do sleep 1; done"
  expect 2 "$TOOL: a POSIX class that matches the text" "while pgrep -f 'node[[:alpha:]]*' >/dev/null; do sleep 1; done"
  expect 0 "$TOOL: pgrep without -f" 'while pgrep -x node >/dev/null; do sleep 1; done'
  expect 0 "$TOOL: -f is the value of -d" 'while pgrep -d -f node; do sleep 1; done'
  expect 0 "$TOOL: pgrep -f outside a loop" 'pgrep -f vitest && echo up'
  expect 0 "$TOOL: pgrep -f after the loop ended" 'while read l; do echo "$l"; done <f; pgrep -f vitest'
  expect 0 "$TOOL: pgrep -f in a for loop" 'for i in 1 2 3; do pgrep -f vitest && break; sleep 1; done'
  expect 0 "$TOOL: pattern built at run time" 'while pgrep -f "$PAT"; do sleep 1; done'
  expect 0 "$TOOL: invalid regex fails open" 'while pgrep -f "a(b"; do sleep 1; done'
  expect 0 "$TOOL: pkill -f" 'while pkill -f vitest; do sleep 1; done'
  expect 0 "$TOOL: ps | grep" 'while ps ax | grep -q "[v]itest"; do sleep 1; done'
  expect 0 "$TOOL: help call" 'while pgrep -f --help; do sleep 1; done'
  expect 0 "$TOOL: loop in a comment" $'# while pgrep -f vitest; do sleep 1; done\necho ok'
  expect 0 "$TOOL: loop in an echo" "echo 'while pgrep -f vitest; do sleep 1; done'"
  expect 0 "$TOOL: loop in a commit message" 'git commit -m "never while pgrep -f x; do sleep 1; done"'
  expect 0 "$TOOL: loop in a heredoc body" $'cat > f <<EOF\nwhile pgrep -f vitest; do sleep 1; done\nEOF'
  expect 0 "$TOOL: an until loop on a log line" 'until grep -q "Ready in" dev.log; do sleep 0.5; done'
done
unset TOOL
# the message names the pattern and the fixes
out=$(jq -n '{tool_name:"Monitor",tool_input:{command:"until ! pgrep -f vitest; do sleep 2; done"}}' | bash "$DIR/guard.sh" 2>&1); n=$((n + 1))
case "$out" in *"pgrep -f"*vitest*"[n]ode server"*) ;; *) fail=$((fail + 1)); echo "FAIL [pgrep-loop message] $out" ;; esac
# a POSIX class gives no FutureWarning on stderr (review of #200)
out=$(jq -n '{tool_name:"Bash",tool_input:{command:"while pgrep -f \"x[[:space:]]y\"; do sleep 1; done"}}' | bash "$DIR/guard.sh" 2>&1); rc=$?; n=$((n + 1))
[ $rc = 0 ] && [ -z "$out" ] || { fail=$((fail + 1)); echo "FAIL [POSIX class quiet] got $rc: $out"; }
# Monitor in its ws form (no command), and the other checks apply to a Monitor command too (D2 on #200)
out=$(jq -n '{tool_name:"Monitor",tool_input:{ws:{url:"wss://x"},description:"d"}}' | bash "$DIR/guard.sh" 2>&1); rc=$?; n=$((n + 1))
[ $rc = 0 ] && [ -z "$out" ] || { fail=$((fail + 1)); echo "FAIL [Monitor ws] got $rc: $out"; }
TOOL=Monitor expect 2 "Monitor: merge chain" "gh pr merge 5 && echo x"
TOOL=Monitor expect 2 "Monitor: orca orchestration check --wait" "orca orchestration check --wait"
# every skill that runs guard.sh registers it for Bash and Monitor (#200)
for f in "$DIR"/../skills/*/SKILL.md; do
  fm=$(awk '/^---$/{c++; next} c==1' "$f")
  case "$fm" in *bin/guard.sh*) ;; *) continue ;; esac
  n=$((n + 1))
  m=$(printf '%s\n' "$fm" | awk '/^ *- matcher:/{m=$3} /bin\/guard.sh/{print m; exit}')
  [ "$m" = "Bash|Monitor" ] || [ "$m" = '"Bash|Monitor"' ] || { fail=$((fail + 1)); echo "FAIL [frontmatter matcher] $f: guard.sh registered for '$m', want Bash|Monitor"; }
done

# #233: a `gh pr merge` from a session outside the PR's repo (its project gate hook does not fire there) needs
# `merge-pr.sh gate` first: --match-head-commit <sha> and a gate record of that PR holding that SHA
SHA=1111111111111111111111111111111111111111; SHB=2222222222222222222222222222222222222222
mkdir -p "$T/home" "$T/gate/acme/tools"; echo "$SHA" >"$T/gate/acme/tools/5"
git init -q "$T/tools"; git -C "$T/tools" remote add origin https://github.com/acme/tools.git
export CLAUDE_PROJECT_DIR="$T/home" # a session started outside every checkout (a bot's home)
expect 2 "gate: outside session, merge without the gate flag" "gh pr merge 5 -R acme/tools --merge" "$T/home"
expect 0 "gate: outside session, gated head matches the record" "gh pr merge 5 -R acme/tools --merge --match-head-commit $SHA" "$T/home"
expect 0 "gate: --match-head-commit=<sha> form" "gh pr merge 5 --repo acme/tools --match-head-commit=$SHA" "$T/home"
expect 0 "gate: record slug is case-insensitive" "gh pr merge 5 -R Acme/Tools --match-head-commit $SHA" "$T/home"
expect 2 "gate: sha differs from the record" "gh pr merge 5 -R acme/tools --match-head-commit $SHB" "$T/home"
expect 2 "gate: no record for that PR" "gh pr merge 6 -R acme/tools --match-head-commit $SHA" "$T/home"
expect 2 "gate: a short sha" "gh pr merge 5 -R acme/tools --match-head-commit 1111111" "$T/home"
expect 2 "gate: a branch name instead of the PR number" "gh pr merge feat/5-x -R acme/tools --match-head-commit $SHA" "$T/home"
expect 2 "gate: no PR argument (the current branch)" "gh pr merge -R acme/tools --match-head-commit $SHA" "$T/home"
expect 0 "gate: GH_REPO= prefix with the gated head" "GH_REPO=acme/tools gh pr merge 5 --match-head-commit $SHA" "$T/home"
expect 2 "gate: GH_REPO= prefix without the flag" "GH_REPO=acme/tools gh pr merge 5" "$T/home"
expect 0 "gate: GH_REPO exported earlier in the command" "export GH_REPO=acme/tools; gh pr merge 5 --match-head-commit $SHA" "$T/home"
expect 2 "gate: GH_REPO exported earlier, no flag" "export GH_REPO=acme/tools; gh pr merge 5" "$T/home"
expect 0 "gate: a PR URL names repo and number" "gh pr merge https://github.com/acme/tools/pull/5 --match-head-commit $SHA" "$T/home"
expect 2 "gate: a PR URL, other number" "gh pr merge https://github.com/acme/tools/pull/6 --match-head-commit $SHA" "$T/home"
# #236: a PR URL on any host (GitHub Enterprise) names its repo and number as a github.com one does: gated passes,
# anything else blocks, also from a cwd that is no GitHub checkout (it used to pass unchecked there)
expect 0 "gate: a GHE PR URL, gated head" "gh pr merge https://ghe.example.com/acme/tools/pull/5 --match-head-commit $SHA" "$T/home"
expect 0 "gate: a GHE PR URL with -R, gated head" "gh pr merge https://ghe.example.com/acme/tools/pull/5 -R acme/tools --match-head-commit $SHA" "$T/home"
expect 2 "gate: a GHE PR URL, no flag, cwd no GitHub checkout" "gh pr merge https://ghe.example.com/acme/tools/pull/5" "$T/home"
expect 2 "gate: a GHE PR URL, other sha" "gh pr merge https://ghe.example.com/acme/tools/pull/5 --match-head-commit $SHB" "$T/home"
expect 2 "gate: a GHE PR URL, no record" "gh pr merge http://ghe.example.com/acme/tools/pull/6 --match-head-commit $SHA" "$T/home"
expect 2 "gate: inside bash -c" "bash -c 'gh pr merge 5 -R acme/tools'" "$T/home"
expect 2 "gate: behind a wrapper" "env FOO=1 gh pr merge 5 -R acme/tools" "$T/home"
expect 2 "gate: a repo built at run time" "gh pr merge 5 -R \"\$REPO\" --match-head-commit $SHA" "$T/home"
expect 2 "gate: cd into the repo, then merge (the hook still does not fire)" "cd $T/tools && gh pr merge 5" "$T/home"
expect 0 "gate: cd into the repo, gated head" "cd $T/tools && gh pr merge 5 --match-head-commit $SHA" "$T/home"
expect 2 "gate: the chain check still applies" "gh pr merge 5 -R acme/tools --match-head-commit $SHA && echo x" "$T/home"
expect 0 "gate: a help call" "gh pr merge --help" "$T/home"
expect 0 "gate: a merge in a commit message only" "git commit -m \"gh pr merge 5 -R acme/tools\"" "$T/home"
export GH_REPO=acme/tools
expect 2 "gate: GH_REPO the hook inherited, no flag" "gh pr merge 5" "$T/home"
unset GH_REPO
echo garbage >"$T/gate/acme/tools/7"
expect 2 "gate: an unreadable record counts as none" "gh pr merge 7 -R acme/tools --match-head-commit $SHA" "$T/home"
# the session is a checkout of the PR's repo: its own project hook fires, nothing is asked
export CLAUDE_PROJECT_DIR="$T/tools"
expect 0 "gate: session in the repo, plain merge" "gh pr merge 5" "$T/tools"
expect 0 "gate: session in the repo, -R it in other case" "gh pr merge 5 -R ACME/tools" "$T/tools"
mkdir -p "$T/tools/sub"
expect 0 "gate: session in the repo, cwd in a subdirectory" "gh pr merge 5" "$T/tools/sub"
expect 2 "gate: session in one repo, merge in another without a record" "gh pr merge 5 -R acme/widgets" "$T/tools"
# the reverse direction: a session in acme/widgets merging an acme/tools PR, gated
export CLAUDE_PROJECT_DIR="$T"
expect 2 "gate: session in another checkout, no flag" "gh pr merge 5 -R acme/tools" "$T"
expect 0 "gate: session in another checkout, gated head" "gh pr merge 5 -R acme/tools --match-head-commit $SHA" "$T"
unset CLAUDE_PROJECT_DIR
expect 0 "gate: no session dir (guard run outside Claude Code): not checked" "gh pr merge 5 -R acme/tools" "$T/home"
# the block message names the command to run
out=$(jq -n --arg c "gh pr merge 5 -R acme/tools" --arg d "$T/home" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' | (cd "$T/home" && CLAUDE_PROJECT_DIR="$T/home" bash "$DIR/guard.sh") 2>&1); n=$((n + 1))
case "$out" in *"merge-pr.sh gate 5 -R acme/tools"*"--match-head-commit"*) ;; *) fail=$((fail + 1)); echo "FAIL [gate: block message names the gate command] $out" ;; esac

# mentions only
expect 0 "commit message mentions pr create" "git commit -m \"gh pr create later\""
expect 0 "echo mentions ask &" "echo \"orca orchestration ask &\""
expect 0 "grep mentions issue comment" "grep -n 'gh issue comment' file.md"

# malformed input
out=$(printf '' | bash "$DIR/guard.sh" 2>&1); rc=$?; n=$((n + 1)); [ $rc = 0 ] || { fail=$((fail + 1)); echo "FAIL [empty input] got $rc: $out"; }
out=$(echo '{"tool_name":"Edit","tool_input":{}}' | bash "$DIR/guard.sh" 2>&1); rc=$?; n=$((n + 1)); [ $rc = 0 ] || { fail=$((fail + 1)); echo "FAIL [non-bash] got $rc: $out"; }

# lint: the python block sits in shell single quotes, so ANY apostrophe in it (even in a comment, even as a pair) can split the python3 -c argument and make the hook fail open; the lint flags every one, and fails when the block markers are not found
bad=$(awk '/^findings=\$\(CMD=/{on=1; seen=1; next} on && /^\047\)$/{on=0; closed=1} on{if (index($0, "\047")) print NR": "$0} END{if (!seen) print "start marker not found"; else if (!closed) print "end marker not found"}' "$DIR/guard.sh")
n=$((n + 1)); [ -z "$bad" ] || { fail=$((fail + 1)); echo "FAIL [guard.sh python block: apostrophe or marker missing] $bad"; }

echo "guard: $((n - fail))/$n passed"
[ $fail = 0 ]
