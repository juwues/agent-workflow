#!/usr/bin/env bash
# Install agent-workflow into ~/.claude: check the requirements, link every skill under skills/ and this checkout as
# ~/.claude/agent-workflow (the skills read reference/ and run bin/ through it), record the global choices in
# ~/.claude/agent-workflow-settings.sh and print the next step. Idempotent: rerun after adding, renaming or removing a
# skill. In a terminal it asks; without one (or with --yes) it keeps every recorded choice and uses defaults otherwise.
#
#   --yes                    no questions: recorded choices, else defaults
#   --models <preset>        balanced (sonnet/opus/haiku/opus, the shipped defaults) | quality
#                            (opus/opus/sonnet/opus) | budget (sonnet/sonnet/haiku/opus). Order: default / strong / fast / heavy.
#   --model-default|--model-strong|--model-fast|--model-heavy <alias or model ID>
#                            one tier, over the preset. In a terminal it asks every tier no flag set (Enter keeps the
#                            value shown); a tier set before is never changed unless asked or flagged.
#   --global-rules           use the author's global rules (global/CLAUDE.md): a link when there is no ~/.claude/CLAUDE.md,
#                            else one import line appended to it. --no-global-rules removes either.
#   --dev / --no-dev         maintainer only: link /aw-orca-review (run by hand after an Orca update)
#   --check                  only check the requirements; exit 1 when a required tool is missing. Warnings (an Orca older
#                            than ORCA_MIN or a gh older than GH_MIN of bin/lib.sh, external skills not found) never fail it.
#   --update                 update this checkout and the install: refuses local changes to tracked files, runs
#                            `git pull --ff-only`, reruns the install (--yes) only when a skill was added, renamed or
#                            removed or install.sh changed, and prints the version jump or the new commits, the new
#                            "Breaking" entries of CHANGELOG.md and the reminder to restart open sessions.
#   --uninstall              remove the links and the global rules; keeps the settings file
#
# The login job older versions installed for prototype previews (--proto-agent: a LaunchAgent on macOS, a
# `systemd --user` unit on Linux) is gone: every install and --uninstall removes this config dir's one, and the old
# flags are ignored with a warning. After a reboot, restart a preview with `proto-serve.sh start` (`list` shows them).
# A real file or directory where a link belongs is left alone and reported: the script never overwrites.
# CLAUDE_CONFIG_DIR is not supported: the links follow it, but the hooks, permission patterns and skill paths name
# ~/.claude, so the script warns (also with --check) when it points elsewhere.
# compat/renames holds the skill rename map; the old script paths (compat/<old skill name>/) were removed after v1.0.0,
# and a rerun drops their leftover links.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) # physical: run through the ~/.claude/agent-workflow link, ROOT must not be the link itself
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
# shellcheck source=bin/lib.sh
. "$ROOT/bin/lib.sh"
SETTINGS_FILE=$(wf_global_settings)
JSON="$CLAUDE_DIR/settings.json"
CLAUDE_MD="$CLAUDE_DIR/CLAUDE.md"
case "$CLAUDE_DIR/" in "$HOME"/*) IMPORT="@~${CLAUDE_DIR#"$HOME"}/agent-workflow/global/CLAUDE.md" ;; *) IMPORT="@$CLAUDE_DIR/agent-workflow/global/CLAUDE.md" ;; esac

warn() { echo "agent-workflow: $*" >&2; }
# The hooks in the skills' frontmatter, the allowed-tools patterns and the paths in the skill text name ~/.claude: with
# another config dir the hook commands do not exist (a non-blocking hook error), so guard.sh is silently off.
config_dir_note() { # prints the warning when CLAUDE_CONFIG_DIR points somewhere other than ~/.claude; else nothing
  local d=${CLAUDE_CONFIG_DIR:-}
  while [ "${d%/}" != "$d" ]; do d=${d%/}; done
  [ -n "$d" ] && [ "$d" != "$HOME/.claude" ] || return 0
  echo "CLAUDE_CONFIG_DIR=$d is not supported: hooks and paths assume ~/.claude, so with this config dir the guard and Stop hooks do not run and the skills' script paths do not resolve. Supported setup: links in ~/.claude (run install.sh without CLAUDE_CONFIG_DIR)."
}
say() { echo "$*"; }
CHANGES=""
changed() { CHANGES="$CHANGES
  - $*"; }

MODEL_RE='^[][A-Za-z0-9._:@/-]+$' # a model alias or ID, e.g. opus, opus[1m], claude-fable-5-2
YES=0 MODELS="" RULES="" DEV="" MODE=install M_DEFAULT="" M_STRONG="" M_FAST="" M_HEAVY=""
while [ $# -gt 0 ]; do
  case $1 in
    --yes) YES=1 ;;
    --models) MODELS=${2:-}; shift
      case $MODELS in balanced | quality | budget) ;; *) warn "--models: balanced, quality or budget (got '$MODELS')"; exit 2 ;; esac ;;
    --model-default | --model-strong | --model-fast | --model-heavy)
      t=$(echo "${1#--model-}" | tr a-z A-Z); v=${2:-}; shift
      [[ $v =~ $MODEL_RE ]] || { warn "$1 needs a model alias or ID (got '$v')"; exit 2; }
      eval "M_$t=\$v" ;;
    --global-rules) RULES=on ;;
    --no-global-rules) RULES=off ;;
    --proto-agent | --no-proto-agent) warn "$1 was removed (prototype previews no longer restart at login); ignored" ;;
    --dev) DEV=1 ;;
    --no-dev) DEV=0 ;;
    --check) MODE=check ;;
    --update) MODE=update ;;
    --uninstall) MODE=uninstall ;;
    *) warn "unknown option: $1 (see the header of install.sh)"; exit 2 ;;
  esac
  shift
done
INTERACTIVE=0
if [ "$YES" = 0 ] && { [ "${AW_INSTALL_INTERACTIVE:-0}" = 1 ] || { [ -t 0 ] && [ -t 1 ]; }; }; then INTERACTIVE=1; fi

ask() { # ask <question> <default>: the answer (empty = default); the prompt goes to stderr
  local a
  printf '%s [%s] ' "$1" "$2" >&2
  IFS= read -r a || a=""
  echo "${a:-$2}"
}

# --- requirements ---
MISSING="" REQ_OK=1
need() { # need <tool> <required|optional> <hint>
  if command -v "$1" >/dev/null 2>&1; then
    say "  ok       $1"
  else
    say "  missing  $1 ($2): $3"; MISSING="$MISSING $1"
    [ "$2" = optional ] || REQ_OK=0
  fi
}
requirements() {
  say "Requirements"
  need bash required "bash 3.2 or newer"
  need git required "https://git-scm.com"
  need jq required "brew install jq or sudo apt install jq"
  need python3 required "brew install python or sudo apt install python3"
  need gh required "brew install gh, on Linux GitHub's packages (https://github.com/cli/cli/blob/trunk/docs/install_linux.md), then gh auth login"
  need claude required "https://claude.com/claude-code"
  need orca optional "only for /aw-coordinate: https://github.com/stablyai/orca"
  need lsof optional "prototype preview servers: brew install lsof or sudo apt install lsof"
  need shellcheck optional "lint for changed scripts: brew install shellcheck or sudo apt install shellcheck"
  if command -v gh >/dev/null 2>&1 && ! gh auth status >/dev/null 2>&1; then say "  warn     gh is not logged in: gh auth login"; fi
  local note
  note=$(wf_gh_note); [ -z "$note" ] || say "  warn     $note"
  note=$(wf_orca_note); [ -z "$note" ] || say "  warn     $note"
  note=$(config_dir_note); [ -z "$note" ] || say "  warn     $note"
  say "External skills (not shipped here; a step whose tool is missing is skipped or reported)"
  external code-review "the review step; built into current Claude Code (type /code-review to see it), else a plugin"
  external ui-canvas "canvas sketches in /aw-ui-design (optional)"
  external prototype "the coded prototype of design rounds in /aw-ui-design (optional; UI projects)"
  external impeccable "the design gate of UI projects (optional)"
}
external() { # external <name> <what for>: found / not found in the config dir's skills/ and plugins/; a note, never a failure
  local where=""
  if [ "$1" = code-review ] && command -v claude >/dev/null 2>&1; then where="built into Claude Code" # /code-review ships with it
  elif [ -e "$CLAUDE_DIR/skills/$1" ]; then where="skills/$1"
  elif grep -qs "\"$1@" "$CLAUDE_DIR/plugins/installed_plugins.json"; then where="plugin"
  fi
  if [ -n "$where" ]; then say "  found      $1 ($where)"; else say "  not found  $1: $2"; fi
}

# --- links ---
phys_target() { # phys_target <link>: the link's own target with its directory part resolved physically (cd -P; no realpath on macOS)
  local t d; t=$(readlink "$1" 2>/dev/null) || return 0
  case "$t" in /*) ;; *) t="$(dirname "$1")/$t" ;; esac
  d=$(cd -P "$(dirname "$t")" 2>/dev/null && pwd -P) || { printf '%s\n' "$t"; return 0; } # a dangling target keeps its spelling
  t="${d%/}/$(basename "$t")"
  # The target's last part is followed only when it is the checkout itself reached through a symlink (an older run
  # wrote the checkout's logical path). A user's own link that merely ends in the checkout (~/.claude/CLAUDE.md ->
  # ~/dotfiles/CLAUDE.md -> <checkout>/global/CLAUDE.md) stays theirs.
  if [ -L "$t" ] && d=$(cd -P "$t" 2>/dev/null && pwd -P) && [ "$d" = "$ROOT" ]; then t=$d; fi
  printf '%s\n' "$t"
}
link() { # link <target> <path>: create or repoint a symlink
  local target=$1 path=$2
  if [ -L "$path" ]; then
    [ "$(readlink "$path")" = "$target" ] || { ln -sfn "$target" "$path"; changed "relinked $path"; }
  elif [ -e "$path" ]; then
    warn "$path exists and is not a symlink; left as is"
  else
    ln -s "$target" "$path"; changed "linked $path"
  fi
}
unlink_ours() { # unlink_ours <path>: remove a symlink into this checkout
  case "$(phys_target "$1")" in "$ROOT" | "$ROOT"/*) rm "$1"; changed "removed $1" ;; esac
}

# --- recorded choices in the global settings file ---
recorded() { # the active value of KEY, without quotes or a trailing comment; empty when unset
  [ -f "$SETTINGS_FILE" ] || return 0
  sed -n "s/^$1=//p" "$SETTINGS_FILE" | tail -1 | sed 's/[[:space:]]*#.*$//' | tr -d "\"'"
}
rec_or() { local r; r=$(recorded "$1"); echo "${r:-$2}"; } # rec_or KEY DEFAULT
set_setting() { # set_setting KEY VALUE: replace the active line, else the commented default, else append
  [ -f "$SETTINGS_FILE" ] || { mkdir -p "$(dirname "$SETTINGS_FILE")"; cp "$ROOT/reference/global-settings.sh" "$SETTINGS_FILE"; changed "created $SETTINGS_FILE"; }
  [ "$(recorded "$1")" = "$2" ] && return 0
  python3 -I - "$SETTINGS_FILE" "$1" "$2" <<'PY'
import re, sys
path, key, val = sys.argv[1:]
lines = open(path, encoding="utf-8").read().split("\n")
active = [i for i, l in enumerate(lines) if l.startswith(key + "=")]
comment = [i for i, l in enumerate(lines) if re.match(r"#\s*" + re.escape(key) + "=", l)]
new = key + "=" + val
if active:
    lines[active[-1]] = new
elif comment:
    lines[comment[0]] = new
else:
    if lines and lines[-1] == "":
        lines.insert(len(lines) - 1, new)
    else:
        lines.append(new)
open(path, "w", encoding="utf-8").write("\n".join(lines))
PY
}

# --- skill renames (compat/renames: "<old> <new>" per line) ---
renames() { grep -v -e '^#' -e '^[[:space:]]*$' "$ROOT/compat/renames" 2>/dev/null; }
old_name() { renames | awk -v n="$1" '$2 == n { print $1 }'; } # old_name <new name>
is_old_name() { renames | awk -v n="$1" '$1 == n { f = 1 } END { exit !f }'; }
RENAMED=0 # 1 once this run removed or repointed a link under an old skill name: the rename map is printed

# --- the retired Orca update check hook: older installs registered it in settings.json (under the skill's old name);
# every run takes it out ---
OLD_REVIEW=$(old_name aw-orca-review); OLD_HOOK="$OLD_REVIEW/check.sh"
has_hook() { # the retired check as a SessionStart hook command; the path anywhere else in settings.json is not ours
  { [ -n "$OLD_REVIEW" ] && [ -f "$JSON" ] && grep -qF "$OLD_HOOK" "$JSON"; } || return 1 # no old name known: never match a bare check.sh
  command -v jq >/dev/null 2>&1 || return 0 # cannot look closer; remove_hook says that jq is missing
  jq -e --arg hook "$OLD_HOOK" '[.hooks.SessionStart[]?.hooks[]? | (.command? // "") | select(contains($hook))] | length > 0' "$JSON" >/dev/null 2>&1
}
json_edit() { # json_edit <jq filter> [args]: rewrite settings.json, backup first
  local tmp; tmp=$(mktemp)
  if jq "$@" "$JSON" >"$tmp" && [ -s "$tmp" ]; then
    cp "$JSON" "$JSON.bak" && cat "$tmp" >"$JSON"; rm -f "$tmp"
  else
    rm -f "$tmp"; warn "could not update $JSON"; return 1
  fi
}
remove_hook() {
  has_hook || return 0
  command -v jq >/dev/null 2>&1 || { warn "jq missing: Orca update check left in $JSON"; return 0; }
  # Only the retired command goes: a group that also holds a hook of the user keeps that hook, a group left empty is dropped.
  json_edit --arg hook "$OLD_HOOK" 'def old: (.command? // "") | contains($hook);
             .hooks.SessionStart |= map(if any(.hooks[]?; old) then (.hooks |= map(select(old | not))) | select((.hooks | length) > 0) else . end)
             | if (.hooks.SessionStart | length) == 0 then del(.hooks.SessionStart) else . end' \
    && changed "removed the Orca update check"
}

# --- global rules ---
rules_state() { # link | import | off, from what is on disk
  case "$(phys_target "$CLAUDE_MD")" in "$ROOT"/*) echo link; return ;; esac
  if [ -f "$CLAUDE_MD" ] && grep -qxF "$IMPORT" "$CLAUDE_MD"; then echo import; else echo off; fi
}
backup_md() { cp "$CLAUDE_MD" "$CLAUDE_MD.bak.$(date +%Y%m%d-%H%M%S)"; }
rules_list() { # one line per rule (`## ` heading) of global/CLAUDE.md: its summary and `needs:` from global/rules.txt, else the heading
  local h line rest sum needs
  while IFS= read -r h; do
    h=${h#"## "}; sum=$h; needs=""
    if [ -f "$ROOT/global/rules.txt" ]; then
      while IFS= read -r line; do
        case "$line" in "$h :: "*)
          rest=${line#"$h :: "}; sum=${rest%% ::*}; needs=${rest#*::}
          [ "$needs" != "$rest" ] || needs=""
          needs=${needs# }; break ;;
        esac
      done <"$ROOT/global/rules.txt"
    fi
    say "  - $sum${needs:+; needs: $needs}"
  done < <(grep '^## ' "$ROOT/global/CLAUDE.md")
}
rules_on() {
  case "$(rules_state)" in link | import) return 0 ;; esac
  if [ ! -e "$CLAUDE_MD" ] && [ ! -L "$CLAUDE_MD" ]; then
    ln -s "$ROOT/global/CLAUDE.md" "$CLAUDE_MD"; changed "linked $CLAUDE_MD to the global rules"
  elif [ -L "$CLAUDE_MD" ] && [ "$CLAUDE_MD" -ef "$ROOT/global/CLAUDE.md" ]; then # -ef follows the whole chain
    warn "$CLAUDE_MD is a link elsewhere that ends in this checkout's global/CLAUDE.md: the rules are already loaded through it; left as is"
  elif [ -L "$CLAUDE_MD" ]; then
    warn "$CLAUDE_MD is a link elsewhere; add this line to the file it points to: $IMPORT"
  else
    backup_md; printf '\n%s\n' "$IMPORT" >>"$CLAUDE_MD"; changed "added the global rules import to $CLAUDE_MD"
  fi
}
rules_off() {
  case "$(rules_state)" in
    link) rm "$CLAUDE_MD"; changed "removed the $CLAUDE_MD link" ;;
    import) backup_md; grep -vxF "$IMPORT" "$CLAUDE_MD" >"$CLAUDE_MD.tmp"; mv "$CLAUDE_MD.tmp" "$CLAUDE_MD"; changed "removed the global rules import from $CLAUDE_MD" ;;
  esac
}

# Legacy: the login job older versions installed to run `proto-serve.sh ensure` (removed). Every run removes this
# config dir's one, so no login job calls the removed subcommand. macOS: a LaunchAgent; launchctl is skipped when
# AW_LAUNCHAGENTS_DIR redirects the plist (tests).
AGENT_LABEL=com.agent-workflow.proto-serve
AGENT_DIR=${AW_LAUNCHAGENTS_DIR:-$HOME/Library/LaunchAgents}
AGENT_PLIST=$AGENT_DIR/$AGENT_LABEL.plist
agent_launchctl() { [ -n "${AW_LAUNCHAGENTS_DIR:-}" ] || launchctl "$@" 2>/dev/null || :; }
agent_off() {
  [ -e "$AGENT_PLIST" ] || return 0
  agent_launchctl bootout "gui/$(id -u)/$AGENT_LABEL"; rm -f "$AGENT_PLIST"; changed "removed the login LaunchAgent $AGENT_PLIST"
}


# Linux: a `systemd --user` unit. AW_SYSTEMD_USER_DIR redirects the unit file (tests); systemctl is always the one on PATH.
UNIT_NAME=agent-workflow-proto-serve.service
UNIT_DIR=${AW_SYSTEMD_USER_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user}
UNIT_FILE=$UNIT_DIR/$UNIT_NAME
unit_systemctl() { systemctl --user "$@" >/dev/null 2>&1 || { warn "systemctl --user $* failed (no user session?)"; return 1; }; }
unit_off() {
  [ -e "$UNIT_FILE" ] || return 0
  if command -v systemctl >/dev/null 2>&1; then unit_systemctl disable --now "$UNIT_NAME"; fi
  rm -f "$UNIT_FILE"
  if command -v systemctl >/dev/null 2>&1; then unit_systemctl daemon-reload; fi
  changed "removed the systemd user unit $UNIT_FILE"
}
# Which of the two this machine used: launchd (macOS), systemd (Linux), none.
case "$(uname)" in
  Darwin) PROTO_KIND=launchd PROTO_FILE=$AGENT_PLIST ;;
  Linux) PROTO_KIND=systemd PROTO_FILE=$UNIT_FILE ;;
  *) PROTO_KIND=none PROTO_FILE="" ;;
esac
# The login job belongs to the config dir whose log path it names: a run with another config dir (a scratch
# CLAUDE_CONFIG_DIR or HOME, or a real XDG_CONFIG_HOME on Linux) never removes it.
proto_log_line() { # the line of the agent file that names this config dir
  case $PROTO_KIND in
    launchd) echo "<key>StandardOutPath</key><string>$CLAUDE_DIR/proto-serve-agent.log</string>" ;;
    systemd) echo "StandardOutput=append:${CLAUDE_DIR//%/%%}/proto-serve-agent.log" ;;
  esac
}
proto_ours() { # absent, or written for this config dir (repeated slashes do not count: ~/.claude/ is ~/.claude)
  [ -n "$PROTO_FILE" ] || return 1
  [ -e "$PROTO_FILE" ] || return 0
  sed 's#//*#/#g' "$PROTO_FILE" | grep -qxF -- "$(proto_log_line | sed 's#//*#/#g')"
}
proto_off() { proto_ours || return 0; case $PROTO_KIND in launchd) agent_off ;; systemd) unit_off ;; esac; }

# --- the installed revision and --update ---
checkout_rev() { [ -e "$ROOT/.git" ] && git -C "$ROOT" rev-parse HEAD 2>/dev/null; } # nothing outside a git checkout
record_rev() { local r; r=$(checkout_rev) || return 0; [ -z "$r" ] || set_setting WF_INSTALLED_REV "$r"; }
tag_of() { git -C "$ROOT" describe --tags --match 'v[0-9]*' --abbrev=0 "$1" 2>/dev/null; } # the nearest release tag at or before a commit
breaking_since() { # breaking_since <old rev> <new rev>: the items under a "Breaking" heading of CHANGELOG.md that <old> did not have
  python3 -I - "$ROOT" "$1" "$2" <<'PY'
import re, subprocess, sys
root, old, new = sys.argv[1:]
def items(rev):
    r = subprocess.run(["git", "-C", root, "show", rev + ":CHANGELOG.md"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if r.returncode != 0:
        return []
    out, ver, on = [], "", False
    for line in r.stdout.decode("utf-8", "replace").split("\n"):
        if line.startswith("## "):
            ver, on = line[3:].strip(), False
        elif line.startswith("### "):
            on = line[4:].strip().lower().startswith("breaking")
        elif on and re.match(r"[-*] ", line):
            out.append([ver, line[2:].strip()])
        elif on and out and line.startswith("  ") and line.strip():
            out[-1][1] += " " + line.strip()
    return out
# Known when an old entry has nearly the same words (a rewording keeps most of them) and every `code` span of the new
# one: entries in one sentence pattern ("`A` is gone: use `B`.") differ in what they name, so they stay new.
from difflib import SequenceMatcher
def words(t):
    return re.findall(r"\w[\w/-]*", t.lower())
def code(t):
    return set(re.findall(r"`([^`]+)`", t))
had = [(words(t), code(t)) for _, t in items(old)]
for ver, text in items(new):
    w, c = words(text), code(text)
    if not any(c <= hc and SequenceMatcher(None, w, h).ratio() >= 0.6 for h, hc in had):
        print("  ! %s: %s" % (re.sub(r"\s+-\s+.*$", "", ver), text))
PY
}
update() { # see --update in the header. One function, parsed before the pull replaces this file; the rerun is a new process.
  local old new from n t_old t_new extra brk
  { command -v git >/dev/null 2>&1 && [ -e "$ROOT/.git" ]; } || { warn "--update: $ROOT is not a git checkout; update it the way you got it, then run install.sh"; return 1; }
  if [ -n "$(git -C "$ROOT" status --porcelain --untracked-files=no 2>/dev/null)" ]; then
    warn "--update: $ROOT has local changes to tracked files. Commit, stash or discard them first (git -C \"$ROOT\" status). Nothing was pulled."
    return 1
  fi
  old=$(git -C "$ROOT" rev-parse HEAD) || { warn "--update: cannot read HEAD of $ROOT"; return 1; }
  # Since the last recorded install or update, so a `git pull` done by hand is reported (and relinked) too.
  from=$(recorded WF_INSTALLED_REV)
  { [ -n "$from" ] && git -C "$ROOT" merge-base --is-ancestor "$from" "$old" 2>/dev/null; } || from=$old
  say "agent-workflow update ($ROOT)"
  git -C "$ROOT" pull --ff-only -q || { warn "--update: git pull --ff-only failed (no upstream, no network, or local commits that diverge). Nothing else was changed."; return 1; }
  new=$(git -C "$ROOT" rev-parse HEAD)
  if [ "$from" = "$new" ]; then
    [ ! -f "$SETTINGS_FILE" ] || set_setting WF_INSTALLED_REV "$new"
    t_new=$(tag_of "$new"); say "Already up to date${t_new:+ ($t_new)}. Nothing was changed."
    return 0
  fi
  if [ "$(git -C "$ROOT" ls-tree --name-only "$from" skills/ compat/)" != "$(git -C "$ROOT" ls-tree --name-only "$new" skills/ compat/)" ] ||
    ! git -C "$ROOT" diff --quiet "$from" "$new" -- install.sh; then
    say "A skill was added, renamed or removed, or install.sh changed: rerunning the install."; say ""
    bash "$ROOT/install.sh" --yes || { warn "--update: the install rerun failed (see above); the checkout is at $new"; return 1; }
  else
    [ ! -f "$SETTINGS_FILE" ] || set_setting WF_INSTALLED_REV "$new"
    say "No skill was added, renamed or removed and install.sh is unchanged: the links stay as they are."
  fi
  say ""
  t_old=$(tag_of "$from"); t_new=$(tag_of "$new"); n=$(git -C "$ROOT" rev-list --count "$from..$new")
  if [ -n "$t_new" ] && [ "$t_old" != "$t_new" ]; then
    extra=$(git -C "$ROOT" rev-list --count "$t_new..$new")
    say "Version: ${t_old:-no release} → $t_new$([ "$extra" = 0 ] || echo " (+$extra commits after it)")"
  else
    say "$n commit(s) since the last update${t_new:+ (after $t_new)}:"
    git -C "$ROOT" log --oneline --no-decorate -20 "$from..$new" | sed 's/^/  /'
    [ "$n" -le 20 ] || say "  … and $((n - 20)) more"
  fi
  brk=$(breaking_since "$from" "$new") || brk=""
  if [ -n "$brk" ]; then
    say ""
    if [ -t 1 ]; then printf '\033[1;31m%s\033[0m\n' "BREAKING CHANGES since your last update (CHANGELOG.md has the details):"
    else say "BREAKING CHANGES since your last update (CHANGELOG.md has the details):"; fi
    say "$brk"
  fi
  say ""
  say "Restart open Claude sessions and coordinators to load the new skills."
}

# --- run ---
if [ "$MODE" = check ]; then requirements; [ "$REQ_OK" = 1 ]; exit; fi
if [ "$MODE" = update ]; then update; exit $?; fi

if [ "$MODE" = uninstall ]; then
  rules_off; remove_hook; proto_off
  for path in "$CLAUDE_DIR"/skills/*; do [ -L "$path" ] && unlink_ours "$path"; done
  unlink_ours "$CLAUDE_DIR/agent-workflow"
  say "agent-workflow uninstalled:${CHANGES:- nothing to remove}"
  [ -f "$SETTINGS_FILE" ] && say "kept $SETTINGS_FILE (your settings; delete it by hand if you want)"
  exit 0
fi

say "agent-workflow setup ($ROOT -> $CLAUDE_DIR)"; say ""
requirements; say ""

# Choices: flag, else the recorded one, else what is on disk (machines installed before choices were recorded), else default.
[ -n "$DEV" ] || DEV=$(recorded WF_INSTALL_DEV)
[ -n "$DEV" ] || { has_hook && DEV=1 || DEV=0; } # a leftover hook marks the maintainer
if [ -z "$RULES" ]; then
  r=$(recorded WF_INSTALL_GLOBAL_RULES); [ -n "$r" ] || r=$(rules_state)
  [ "$r" = off ] && RULES=off || RULES=on
fi

# Model tiers in the order of the presets and the questions; shipped defaults come from lib.sh.
TIERS="DEFAULT STRONG FAST HEAVY"
tier_default() { (wf_defaults; eval "echo \$WF_MODEL_$1"); }
tier_use() {
  case $1 in
    DEFAULT) echo "normal lead, design and fix workers" ;;
    STRONG) echo "coordinators, reviewers" ;;
    FAST) echo "mechanical subagents" ;;
    HEAVY) echo "new features, bigger UI changes, complex technical work" ;;
  esac
}
tier_get() { eval "echo \$M_$1"; }
case $MODELS in
  balanced) p="sonnet opus haiku opus" ;;
  quality) p="opus opus sonnet opus" ;;
  budget) p="sonnet sonnet haiku opus" ;;
  *) p="" ;;
esac
if [ -n "$p" ]; then
  # shellcheck disable=SC2086
  set -- $p
  for t in $TIERS; do [ -n "$(tier_get "$t")" ] || eval "M_$t=\$1"; shift; done
fi

if [ "$INTERACTIVE" = 1 ]; then
  say "Models per tier (a Claude Code alias; heavy also takes a full model ID; Enter keeps the value in brackets):"
  for t in $TIERS; do
    [ -z "$(tier_get "$t")" ] || continue
    a=$(ask "  $(echo "$t" | tr A-Z a-z) ($(tier_use "$t"))" "$(rec_or "WF_MODEL_$t" "$(tier_default "$t")")")
    [[ $a =~ $MODEL_RE ]] || { warn "not a model alias or ID: '$a' (nothing changed; run install.sh again)"; exit 2; }
    eval "M_$t=\$a"
  done
  say ""
  say "Global rules (global/CLAUDE.md, the author's habits, loaded into every Claude session of every project):"
  rules_list
  d=n; [ "$RULES" = on ] && d=y
  case "$(ask "Use them? (y/n)" "$d")" in y* | Y*) RULES=on ;; *) RULES=off ;; esac
  say ""
fi

for t in $TIERS; do # a flag, preset or answer; else the recorded value stays; else the shipped default
  v=$(tier_get "$t"); [ -n "$v" ] || [ -n "$(recorded "WF_MODEL_$t")" ] || v=$(tier_default "$t")
  [ -z "$v" ] || set_setting "WF_MODEL_$t" "$v"
  # default, strong and fast are also passed to the Agent tool's `model:`, which takes an alias, not a model ID
  case "$t:$(recorded "WF_MODEL_$t")" in
    HEAVY:*) ;;
    *:claude-* | *:*.anthropic.claude-* | *:anthropic.claude-*) warn "WF_MODEL_$t=$(recorded "WF_MODEL_$t") is a full model ID: workers start with it, but subagents of this tier (the Agent tool's model:) need an alias such as sonnet, opus or haiku" ;;
  esac
done

mkdir -p "$CLAUDE_DIR/skills"
for skill in "$ROOT"/skills/*/; do
  skill=${skill%/}; name=$(basename "$skill")
  if [ "$name" = aw-orca-review ] && [ "$DEV" != 1 ]; then unlink_ours "$CLAUDE_DIR/skills/$name"; continue; fi
  link "$skill" "$CLAUDE_DIR/skills/$name"
done
# Drop links to skills that were removed or renamed here, and to the removed old script paths (compat/<old name>/).
# Only links: a real folder is never touched.
for path in "$CLAUDE_DIR"/skills/*; do
  [ -L "$path" ] || continue
  case "$(phys_target "$path")" in "$ROOT"/skills/* | "$ROOT"/compat/*)
    [ -e "$path" ] || { rm "$path"; changed "removed stale $path"; ! is_old_name "$(basename "$path")" || RENAMED=1; } ;;
  esac
done
# A skill the user kept by hand under an old name (a real folder, or a link that does not point into this checkout):
# never touched, one note per run that the shipped skill replaces it.
while read -r old new; do
  path="$CLAUDE_DIR/skills/$old"
  [ -d "$path" ] || continue
  case "$(phys_target "$path")" in "$ROOT" | "$ROOT"/*) continue ;; esac
  warn "$path is your own copy, not from agent-workflow (its name is the old name of /$new, which ships here); it was left as is. If it is an old copy of that skill, remove it: rm -r \"$path\""
done < <(renames)
link "$ROOT" "$CLAUDE_DIR/agent-workflow"

remove_hook
if [ "$RULES" = on ]; then rules_on; else rules_off; fi
proto_off
set_setting WF_INSTALL_DEV "$DEV"
set_setting WF_INSTALL_GLOBAL_RULES "$(rules_state)"
record_rev

say "agent-workflow installed.${CHANGES:- Nothing changed.}"
[ -z "$MISSING" ] || say "Missing tools:$MISSING (see Requirements above)"
say "Settings: $SETTINGS_FILE (bash $CLAUDE_DIR/agent-workflow/bin/settings.sh show)"
if [ "$RENAMED" = 1 ]; then
  say ""
  say "The skills were renamed (type /aw- to list them); the old names are gone:"
  renames | while read -r old new; do
    [ ! -e "$CLAUDE_DIR/skills/$old" ] || continue # the user's own copy, noted above
    say "  /$old -> /$new"
  done
  say "The shared scripts live in $CLAUDE_DIR/agent-workflow/bin/; the old script paths under skills/<old name>/ are gone."
fi
note=$(config_dir_note); [ -z "$note" ] || { say ""; warn "WARNING: $note"; }
say ""
say "Next: cd <your repo> && claude, then run /aw-setup to set the repo up."
