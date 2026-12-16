# shellcheck shell=bash
# Shared fixture for the merge-pr/prep test suites (#107): source it first, `. "$DIR/testkit.sh"`. Not a suite itself
# (test.sh runs bin/test-*.sh only). Bash 3.2.
#
# Sourcing it:
#   - creates $T (a physical path, removed on exit) and $T/bin (first on PATH), exports T;
#   - isolates the workflow from the user's real state (WF_GLOBAL_SETTINGS, WF_PROTO_DIR, WF_ISSUE_LOG_DIR, WF_GATE_DIR in $T; WF_TEST_RUN=1 makes proto-serve.sh refuse the real registry;
#     GH_REPO, WF_REPO and a caller's GIT_DIR/GIT_WORK_TREE/GIT_INDEX_FILE unset);
#   - pins git for every process the suite starts, merge-pr.sh's own git calls included: no global or system config,
#     init.defaultBranch=main (a fresh `git init` or bare origin is on main whatever the machine says), no background
#     gc or maintenance (a detached repack after a commit races with the next local clone), a fixed identity;
#   - writes a gh stub (fx_gh_stub) and an ssh stub (`ssh -G <host>` only: $T/ssh-hosts "<alias> <hostname>" lines);
#   - defines eq, the counters n and fail, and fx_done <name>.
#
# fx_gh_stub: the suite's own `case "$*"` arms on stdin, tried first; then the shared arms (`repo view --json
# nameWithOwner` prints $FX_GH_REPO, default acme/widgets; the actions/runs lookup returns no runs); anything else fails
# with `gh stub: unhandled: <args>` on stderr. Every call is logged to $T/gh.log as `GH_REPO=<value> <args>`.

T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
export T PATH="$T/bin:$PATH"
export WF_GLOBAL_SETTINGS="$T/no-global-settings.sh" WF_PROTO_DIR="$T/proto-serve" WF_ISSUE_LOG_DIR="$T/issue-logs" WF_GATE_DIR="$T/merge-gate" WF_TEST_RUN=1 # WF_TEST_RUN: proto-serve.sh refuses the real registry (#184)
unset GH_REPO WF_REPO GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR CLAUDE_PROJECT_DIR # CLAUDE_PROJECT_DIR: a suite run from a session must not change what prep and guard.sh print (#236)
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_COUNT=4 \
  GIT_CONFIG_KEY_0=init.defaultBranch GIT_CONFIG_VALUE_0=main \
  GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 \
  GIT_CONFIG_KEY_2=maintenance.auto GIT_CONFIG_VALUE_2=false \
  GIT_CONFIG_KEY_3=advice.detachedHead GIT_CONFIG_VALUE_3=false
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

fail=0; n=0
eq() { n=$((n + 1)); [ "$2" = "$3" ] || { fail=$((fail + 1)); echo "FAIL [$1] want '$3' got '$2'"; }; }
fx_done() { echo "$1: $((n - fail))/$n passed"; [ "$fail" = 0 ]; }

fx_gh_stub() { # fx_gh_stub < arms: (re)write $T/bin/gh with the suite's case arms first
  {
    printf '%s\n' '#!/usr/bin/env bash' 'echo "GH_REPO=${GH_REPO:-} $*" >>"$T/gh.log"' 'case "$*" in'
    cat
    printf '%s\n' \
      '  "repo view --json nameWithOwner"*) echo "${FX_GH_REPO:-acme/widgets}" ;;' \
      '  "api repos/{owner}/{repo}/actions/runs?head_sha="*) echo '"'"'{"workflow_runs":[]}'"'"' ;;' \
      '  *) echo "gh stub: unhandled: $*" >&2; exit 1 ;;' \
      'esac'
  } >"$T/bin/gh"
  chmod +x "$T/bin/gh"
}

cat >"$T/bin/ssh" <<'EOF'
#!/usr/bin/env bash
# ssh stub: `ssh -G <host>` prints the hostname $T/ssh-hosts maps the alias to (else the host itself); nothing connects
[ "${1:-}" = -G ] && [ -n "${2:-}" ] || { echo "ssh stub: unhandled: $*" >&2; exit 255; }
h=$(awk -v a="$2" '$1 == a { print $2; exit }' "$T/ssh-hosts" 2>/dev/null)
printf 'host %s\nhostname %s\nuser git\n' "$2" "${h:-$2}"
EOF
chmod +x "$T/bin/ssh"
