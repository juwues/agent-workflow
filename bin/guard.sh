#!/usr/bin/env bash
# PreToolUse hook (Bash and Monitor: both run a shell script), registered in the workflow skills' frontmatter. Turns prose rules into checks:
#   1. `gh pr create`: body has `Closes #<n>`, `Part of #<n>` (partial PR) or `No-issue: <reason>` (all line-leading, the one
#      rule of lib.sh wf_pr_links_issue that merge-pr.sh prep applies too) and the Claude Code attribution (WF_PR_ATTRIBUTION=off in the global
#      settings file or the repo config drops the attribution check), and passes the project's wf_pr_body_check
#      (<repo>/.claude/issue-workflow.sh), e.g. a required `Test plan:` line. The project check belongs to the
#      session's repo: a PR for another repo (`-R`, `--repo`, a `GH_REPO=` prefix) skips it.
#   2. `gh issue comment`: body carries a `<!-- decision-` marker, so `decide.sh status` never reads an agent
#      comment as the user's (use `decide.sh note`; with --attach, put `<!-- decision-note -->` in the file),
#      and stays scannable (`decide.sh check`: visible length cap, no wall-of-text line).
#   3. `gh issue edit|create` and `gh pr edit` with a body: the body is not empty; a `gh pr edit` body also has
#      the issue link of 1. and the attribution (not a fragment) and passes the project check as in 1. (a truncated or
#      empty --body-file once wiped an issue spec).
#   4. Orca V3 (1.4.246+): no `orca orchestration check --wait` at all (coordinators end their turn and Orca wakes
#      them; a waiter takes the mail Orca would wake them with), and `ask` never ends in a trailing `&`.
#   5. `gh pr merge` is its own call: a real invocation followed by another command in the same call (`&&`, `;`,
#      `||`, `|`, `&`, a newline; also inside `bash -c '…'`) is blocked, so the project gate hook sees the merge
#      before `merge-pr.sh after` runs (aw-coordinate section 2). Preceding commands (`cd x && gh pr merge`)
#      and a lone merge stay allowed; heredoc bodies and quoted text never count.
#   6. No `pgrep -f <pattern>` in a while/until loop (condition, body, a $(..) of the condition, a nested bash -c) when the
#      pattern matches the command text: a forked copy of the shell (macOS: a background job or pipeline stage; Linux procps:
#      the shell itself) carries that text, so the wait may never end (#200). A pattern built at run time, one Python re cannot
#      compile, `pgrep` without -f and a for loop pass; -x needs the pattern to match the whole text, -i ignores case.
#   7. A `gh pr merge` from a session outside the PR's repo (#233): Claude Code loads project hooks from the session's project
#      dir (CLAUDE_PROJECT_DIR) only, so the repo's own pre-merge gate hook does not fire there. The repo is a PR URL's, else
#      -R/--repo, a GH_REPO prefix, one set earlier in the command or the hook's own, else the checkout the call runs in
#      (cwd plus a literal cd); when it is not the session's checkout (lib.sh wf_checkout_slug), the merge needs a literal PR
#      number or URL, `--match-head-commit <40-hex sha>` and the record `merge-pr.sh gate` wrote for that PR holding that
#      SHA (lib.sh wf_gate_record). A repo built at run time or an unknown cwd blocks; no CLAUDE_PROJECT_DIR: not checked.
# One lexing path for every check: prep() (one quote-aware scan: `#` comments, heredoc bodies and line continuations
# dropped, `$'..'` and `"$(..)"` normalised, `<<` in `$((..))` is a shift) feeds shlex; newlines separate commands. So text
# quoted in a comment or heredoc body is never read as a command (#37), and an apostrophe there cannot unbalance the
# quotes (#29). Input that is still unparsable fails open with a visible warning (stderr plus a systemMessage); a crash of
# the python block exits 1 with a stderr warning, never silently (#38).
# Only real invocations count (shell-parsed), not text inside a commit message or an echo.
# A gh call is matched by its command group and subcommand with flags skipped (gh -R x pr create, gh pr -R x create)
# and the aliases pr new / issue new (#45).
# A help call (`-h`, `--help`, `--help=true`) runs nothing and is never checked; a help word gh reads as a flag's value
# (`--title --help`, `-dt --help`, after a flag not known as bool) or a positional (after `--`) does not make one (#71).
# Fail closed (#90): the help word counts only after plain words; a redirect, variable, glob or other shell syntax before it
# voids the exemption, so no redirect form (`>!`, `{fd}>`, `2>`) can reopen it. Redirect operators and their targets are
# dropped before flags are read (a target is never a flag); zsh `>!` reads as `>|`.
# A --body-file path is resolved as the shell would (#88): $NAME / ${NAME} from assignments earlier in the same command
# (`S=x;`, `export S=x`; not a prefix of the gh call itself), else the hook environment; a leading ~; a relative path after a
# literal cd. A path it cannot resolve ($(..), ${S:-x}, $1, an unset variable) blocks. A resolved file that does not exist yet
# (written in the same command) is allowed. An inline body that is exactly one `$(cat f)` / `$(< f)` (#97) is resolved the
# same way and must exist and be readable now (cat on a missing file gives an empty body); any other body the shell builds at
# run time ("$VAR", mixed text, an ANSI-C $'…' word, a heredoc) cannot be checked here and is allowed.
# A call wrapped in `bash|sh|dash|zsh -c` (also -lc; options read per shell, #116) is checked like a direct one, two levels
# deep (#96); the script sees the assignments and the cwd of the command around it. Other shells (ksh, mksh, ash, yash,
# `busybox sh`, csh, tcsh, fish, lksh, pwsh, …; LOOSE) have no measured model and are scanned fail closed: with a -c, every
# non-option word may be the script (#155, #160); rbash is bash. `env` (its options and NAME=value words; -C moves the call, -S
# is split), `nohup` and the wrappers in WRAP (nice, timeout, sudo, xargs, stdbuf, setsid, caffeinate, exec, command, time, each
# read by its own option grammar; sudo -D moves the call, sudo -i makes its cwd unknown; also behind `busybox` and as gtimeout & co)
# before a command are skipped like a NAME=value prefix; a wrapper with nothing after its own words stays a command (#155, #160).
# WRAP also holds doas, ionice, chrt, taskset, flock, unbuffer and script (#166). A NAME=value behind a wrapper sets no shell
# variable (only the bash `time` keyword runs it in this shell), and `busybox time` or `time` with an option but -p is a child.
# Tools that hand a string to a shell are scanned like a loose shell: `watch` (its words joined), `flock FILE -c`, `script -c`,
# `fish -C`; `pwsh -EncodedCommand` is decoded (base64 of UTF-16LE) and `pwsh -WorkingDirectory` moves the script (#166).
# A $(..) or backtick body, quoted or not, also inside an unquoted heredoc body or an arithmetic $((..)), is checked as its own
# command placed just before the command it sits in (a redirect of a group or compound: before the compound); its word keeps a
# placeholder, so `env -C $(mktemp -d) gh ..` stays one call with an unknown cwd, and a merge in it is followed by that command
# (#160, #166). The generated-option differential test (test-guard-differential.sh, #168) checks every wrapper and shell option
# against the bare call: a new wrapper or shell needs a reference entry there. Exit 2 blocks.
set -uo pipefail
DIR=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)

input=$(cat)
[ -n "$input" ] || exit 0
cmd=$(printf '%s' "$input" | jq -r 'select(.tool_name == "Bash" or .tool_name == "Monitor") | .tool_input.command // ""' 2>/dev/null) # Monitor runs a shell script too (#200)
[ -n "$cmd" ] || exit 0
cwd=$(printf '%s' "$input" | jq -r '.cwd // ""')
[ -n "$cwd" ] && cd "$cwd" 2>/dev/null

# Cheap prefilter before parsing; loose on purpose: flags may sit before or after the command group (gh -R x pr create,
# gh pr -R x create; #45) and across a backslash-newline continuation (newlines become spaces), the parse below decides.
# pwsh / powershell always pass: -EncodedCommand hides the gh call in base64 (#166).
printf '%s' "$cmd" | tr '\n' ' ' | grep -Eq 'gh +.*(pr|issue) +.*(create|new|edit|comment|merge)|orca +orchestration|pwsh|powershell|pgrep' || exit 0

# Parse with shlex: one TSV line per finding: kind \t body-kind (file|inline|none) \t target repo (`-`: none given)
# \t value (inline: base64). The value comes last: `read` merges empty tab fields.
findings=$(CMD="$cmd" "${GUARD_PYTHON:-python3}" -I -c '
import os, re, shlex, base64, json
cmd = os.environ["CMD"]
SEP_CHARS = set(";&|()\n")
OPS = re.compile(r"&&|\|\||;;&|;;|;&|\|&|&|;|\||\(|\)|\n")
def split(toks):
    segs, cur, seps = [], [], []
    for t in toks:
        if t and set(t) <= SEP_CHARS and not (t == "&" and cur and cur[-1] and cur[-1][-1] in "<>"):
            for op in OPS.findall(t):  # shlex glues adjacent operator chars (`&` + newline + `)`): one separator per operator (#39)
                segs.append(cur); seps.append(op); cur = []
        else:
            cur.append(t)
    segs.append(cur); seps.append("")
    return segs, seps
KW = ("if", "while", "until", "then", "do", "else", "elif", "{", "!")
def assign(t): return "=" in t and not t.startswith("-") and t.split("=")[0].isidentifier()
ENV_VAL, ENV_LONG = set("uCPSaLU"), ("--unset", "--chdir", "--split-string", "--argv0")  # env options that take a value (BSD and GNU env)
ENV_ALL = ENV_LONG + ("--ignore-environment", "--null", "--block-signal", "--default-signal", "--ignore-signal",
                      "--list-signal-handling", "--debug", "--help", "--version")  # every GNU env long option (BSD env has none)
def long_opt(n, names):  # the long option a word names: getopt_long takes an exact name or any unique prefix (--spl, review of #163)
    if n in names: return n
    m = sorted({o for o in names if o.startswith(n)})  # a name listed twice is one option (script --com, review of #170)
    return m[0] if len(m) == 1 else None  # ambiguous or unknown: the tool errors out; read as a flag, so the words after it stay scanned
def env_long(n): return long_opt(n, ENV_ALL)
HV = ("--help", "--version")
SUDO_VAL = ("--auth-type", "--close-from", "--chdir", "--group", "--prompt", "--chroot", "--role", "--type", "--command-timeout",
            "--other-user", "--user", "--login-class", "--host")  # --host takes a value (required_argument), -h only a glued one (review of #167)
SCRIPT_VAL = ("--command", "--echo", "--log-in", "--log-out", "--log-io", "--log-timing", "--logging-format", "--output-limit")
XARGS_VAL = ("--arg-file", "--delimiter", "--max-args", "--max-procs", "--max-chars", "--process-slot-var")
WRAP = {  # wrappers before a command and their option grammar (#160; sudo 1.9, GNU coreutils and findutils, BSD and macOS man pages):
    # (short letters that take a value, short letters whose value is glued only, long options that take a value, every long option,
    # positional words before the command, runs in the current shell so a cd behind it moves later commands)
    "nohup": ("", "", (), HV, 0, False),
    "nice": ("n", "", ("--adjustment",), ("--adjustment",) + HV, 0, False),
    "timeout": ("ks", "", ("--kill-after", "--signal"), ("--kill-after", "--signal", "--foreground", "--preserve-status", "--verbose") + HV, 1, False),
    "sudo": ("aCcDgpRrTtUu", "h", SUDO_VAL, SUDO_VAL + ("--askpass", "--background", "--bell", "--preserve-env", "--edit", "--set-home",
             "--login", "--remove-timestamp", "--reset-timestamp", "--list", "--non-interactive", "--preserve-groups", "--shell",
             "--stdin", "--validate") + HV, 0, False),
    "xargs": ("adEILnPsJRS", "eil", XARGS_VAL, XARGS_VAL + ("--eof", "--replace", "--max-lines", "--null", "--interactive",
              "--no-run-if-empty", "--verbose", "--exit", "--open-tty", "--show-limits") + HV, 0, False),
    "stdbuf": ("ioe", "", ("--input", "--output", "--error"), ("--input", "--output", "--error") + HV, 0, False),
    "setsid": ("", "", (), ("--ctty", "--fork", "--wait") + HV, 0, False),
    "caffeinate": ("tw", "", (), (), 0, False),
    "exec": ("a", "", (), (), 0, True),
    "command": ("", "", (), (), 0, True),
    "time": ("fo", "", ("--format", "--output"), ("--format", "--output", "--append", "--portability", "--verbose", "--quiet") + HV, 0, True),
    # #166 (OpenBSD doas, util-linux 2.39, expect unbuffer, BSD and util-linux script); -1: an optional numeric positional (chrt priority)
    "doas": ("Cu", "", (), (), 0, False),
    "ionice": ("cnpPu", "", ("--class", "--classdata", "--pid", "--pgid", "--uid"),
               ("--class", "--classdata", "--pid", "--pgid", "--uid", "--ignore") + HV, 0, False),
    "chrt": ("TPD", "", ("--sched-runtime", "--sched-period", "--sched-deadline"), ("--sched-runtime", "--sched-period",
             "--sched-deadline", "--all-tasks", "--batch", "--deadline", "--ext", "--fifo", "--idle", "--other", "--rr",
             "--reset-on-fork", "--max", "--pid", "--verbose") + HV, -1, False),
    "taskset": ("", "", (), ("--all-tasks", "--cpu-list", "--pid") + HV, 1, False),
    "unbuffer": ("", "", (), (), 0, False),
    "flock": ("wE", "", ("--wait", "--timeout", "--conflict-exit-code"), ("--wait", "--timeout", "--conflict-exit-code",
              "--shared", "--exclusive", "--unlock", "--nonblock", "--nb", "--close", "--no-fork", "--verbose") + HV, 1, False),
    "script": ("cEIOBTmot", "", SCRIPT_VAL, SCRIPT_VAL + ("--append", "--return", "--flush", "--force", "--quiet", "--timing") + HV, 1, False),
}
STRING = {"watch": ("nq", "d", ("--interval", "--equexit"), ("--interval", "--equexit", "--beep", "--color", "--no-color",
          "--differences", "--errexit", "--chgexit", "--precise", "--no-rerun", "--no-title", "--no-wrap", "--exec") + HV, 0, False)}
# watch joins the words after its options into one string for sh -c; flock FILE -c and script -c take one; both are scanned as scripts (#166)
GNU = {"gtimeout": "timeout", "gstdbuf": "stdbuf", "gnice": "nice", "gnohup": "nohup", "genv": "env", "gxargs": "xargs", "gtime": "time"}  # Homebrew coreutils and findutils names
def wname(t): w = os.path.basename(t); return GNU.get(w, w)
def wrap_opts(spec, a):  # the own words of a wrapper skipped: (index of its command in a, [(option, value)]); None: a value is missing, nothing runs
    val, glued, lval, lall, npos = spec[:5]
    i, got = 0, []
    while i < len(a):
        t = a[i]
        if t == "--": i += 1; break
        if t == "-" or not t.startswith("-"): break
        i += 1
        if t.startswith("--"):
            n, eq, v = t.partition("=")
            n = long_opt(n, lall) or n
            if n in lval and not eq:
                if i >= len(a): return None
                v = a[i]; i += 1
            got.append((n, v)); continue
        for k in range(1, len(t)):  # a short bundle (-nu x, -oL, -iu x): a letter that takes a value takes the rest or the next word
            c, rest = t[k], t[k + 1:]
            if c in val:
                if not rest:
                    if i >= len(a): return None
                    rest = a[i]; i += 1
                got.append(("-" + c, rest)); break
            got.append(("-" + c, rest if c in glued else ""))
            if c in glued: break
    if npos < 0: return i + (i < len(a) and a[i].isdigit()), got  # an optional priority (chrt): skipped only when it is a number
    return i + npos, got
class Call:  # the command words of a segment with the keywords, NAME=value prefixes and wrappers (env, nohup, WRAP) stripped (#155, #160)
    def __init__(self, s):
        self.pre, self.dirs, self.bad, self.wrapped = [], [], False, False  # assignments, env -C / sudo -D dirs (in order, None: unknown), a -S string that did not split, a wrapper that runs the command in a child seen
        self.sets = True  # a NAME=value with no command sets a shell variable: not behind a wrapper (nice S=x runs S=x as a program), except the time keyword (#166)
        i, busy = 0, False
        while True:
            while i < len(s) and (s[i] in KW or assign(s[i])):
                if assign(s[i]): self.pre.append(s[i])
                i += 1
            w = wname(s[i]) if i < len(s) else ""
            if w == "busybox" and i + 1 < len(s) and (wname(s[i + 1]) in WRAP or wname(s[i + 1]) == "env"):
                i += 1; busy = True; continue  # busybox env, busybox nohup, …: the applet is the wrapper, a child
            if w == "env":
                rest = self.env(s[i + 1:])
                if not rest: break  # a bare env (or one -S could not split): env itself is the command
                s, i, self.wrapped, self.sets = rest, 0, True, False
            elif w in WRAP:
                spec, r = WRAP[w], wrap_opts(WRAP[w], s[i + 1:])
                if r is None or i + 1 + r[0] >= len(s): break  # nothing to run after its own words: the wrapper itself is the command
                if w in ("flock", "script") and any(cflag(t, w) for t in s[i + 1:]):
                    break  # flock FILE -c CMD, script -c CMD, script FILE -qc CMD: a string for the shell, scanned by scripts()
                # /usr/bin/time, gtime, busybox time: the external binary, never the shell keyword or builtin (review of #167); the
                # time keyword takes only -p (time -f x runs -f, #166)
                child = not spec[5] or s[i] != w or busy or w == "time" and any(n != "-p" for n, v in r[1])
                self.sets = self.sets and w == "time" and not child
                for n, v in r[1]:
                    if w == "sudo" and n in ("-D", "--chdir"): self.dirs.append(v)
                    elif w == "sudo" and n in ("-i", "--login"): self.dirs.append(None)  # the login shell starts in the home of the target user
                s, i = s[i + 1 + r[0]:], 0
                if child: self.wrapped = True
            else: break
        self.words = s[i:]
    def env(self, a):  # the own words of env (options, then NAME=value) skipped: the command words after them ([] when none)
        i = 0
        while i < len(a):
            t = a[i]
            if t == "--": i += 1; break
            if t == "-" or not t.startswith("-"):
                if t != "-": break
                i += 1; continue
            name, val = None, None
            if t.startswith("--"):
                n, eq, v = t.partition("=")
                n = env_long(n)
                if n in ENV_LONG: name, val = n, (v if eq else None)
            else:
                for k in range(1, len(t)):  # a short bundle (-iu X, -uNAME): the first letter that takes a value takes the rest or the next word
                    if t[k] in ENV_VAL: name, val = "-" + t[k], t[k + 1:] or None; break
            i += 1
            if name is None: continue
            if val is None:
                if i >= len(a): return []  # a missing value: env errors out, nothing runs
                val = a[i]; i += 1
            if name in ("-C", "--chdir"): self.dirs.append(val)
            elif name in ("-S", "--split-string"):  # the string is split into words that env reads again, options included
                try: a, i = shlex.split(val) + a[i:], 0
                except ValueError: self.bad = True; return []
        while i < len(a) and assign(a[i]): self.pre.append(a[i]); i += 1
        return a[i:]
def cflag(t, w):  # a word that gives flock or script its command string: -c, --command (any prefix, =value), a script bundle -qc
    return t == "-c" or t.startswith("--") and long_opt(t.partition("=")[0], WRAP[w][3] + ("--command",)) == "--command" \
        or w == "script" and re.fullmatch(r"-[A-Za-z]*c", t)
def strip_env(s): return Call(s).words
SQ, DQ, BS, NL = chr(39), chr(34), chr(92), chr(10)  # no literal quotes here: this whole block sits inside shell single quotes
HEREDOC = re.compile(r"<<(-?)[ \t]*(?:" + SQ + "([^" + SQ + r"]*)" + SQ + r"|\"([^\"]*)\"|\\?([^\s;&|()<>`" + DQ + SQ + BS + BS + "]+))")
WORD_START = " \t\n;&|()"  # a `#` after one of these starts a comment
FD = re.compile(r"(?:\d+|\{[A-Za-z_]\w*\})(?=[<>])")  # an fd word glued to its redirect (`2>x`, `{fd}>x`)
CAT_MARK = re.compile(r"\$\(cat:([A-Za-z0-9+/=]*)\)")
def cat_sub(raw):  # the text of a $( .. ) that only reads one file (cat f, cat -- f, < f): a marker word carrying the path (#97), else None
    if re.fullmatch(r"cat:[A-Za-z0-9+/=]*", raw): return "$(" + raw + ")"  # already marked (a script quoted inside bash -c, #96)
    m = re.fullmatch(r"\s*<\s*(.*?)\s*", raw, re.S) or re.fullmatch(r"\s*cat\s+(?:--\s+)?(.*?)\s*", raw, re.S)
    if not m or re.search(r"[\n;&|<>`]", m.group(1)): return None  # a pipe, a list, a heredoc or another redirect: not one file
    try: w = shlex.split(m.group(1))
    except ValueError: return None
    return "$(cat:" + base64.b64encode(w[0].encode()).decode() + ")" if len(w) == 1 else None
def prep(text):  # one quote-aware scan: comments, line continuations and heredoc bodies go, ANSI-C strings and quoted substitutions are normalised so shlex can lex the rest
    n, pending = len(text), []  # pending: heredocs whose body starts after the next newline: (delimiter, dash, quoted, put)
    def bodies(i):  # i: just after a newline; skip the bodies (and delimiter lines) of the pending heredocs. The shell expands
        # every substitution of an unquoted body before the command runs: each is hoisted before that command (#166)
        nonlocal n
        while pending and i < n:
            d, dash, quoted, put = pending.pop(0)
            k = i  # the delimiter line is found first, line by line (a backslash-newline joins nothing here, fail closed)
            while k < n:
                j = text.find(NL, k)
                j = n if j < 0 else j
                if (text[k:j].lstrip("\t") if dash else text[k:j]) == d: break
                k = j + 1
            end, after = min(k, n), min(j + 1, n) if k < n else n
            if not quoted:  # every substitution ends inside the body: the scan sees no text past the delimiter line (review of #170)
                rest, full = pending[:], n
                del pending[:]  # a substitution that spans lines must not take the next heredoc
                n = end
                try:
                    while i < n:
                        if text[i] == BS: i += 2
                        elif text[i] == "`" or text.startswith("$(", i):
                            try: i = subst(i, put)[1]
                            except ValueError: i += 1  # unclosed in the body (a lone backtick in Markdown): text
                        else: i += 1
                finally:
                    n = full
                pending[:] = rest
            i = after
        pending.clear()  # an unterminated heredoc runs to the end of the text, as in the shell
        return i
    def arith(i, put):  # i at the first paren of `((`: index after the matching `))`; a substitution inside is hoisted through put (#166)
        depth = 0
        while i < n:
            if text.startswith("$(", i) and not text.startswith("$((", i) or text[i] == "`":
                i = subst(i, put)[1]; continue
            if text[i] == "(": depth += 1
            elif text[i] == ")":
                depth -= 1
                if depth == 0: return i + 1
            i += 1
        raise ValueError("unbalanced arithmetic")
    def tick(i):  # i at an opening backtick: (body, index after the closing one); a backslash before $, a backtick or itself is dropped
        body, j = [], i + 1
        while j < n and text[j] != "`":
            if text[j] == BS and j + 1 < n and text[j + 1] in "$`" + BS: body.append(text[j + 1]); j += 2
            else: body.append(text[j]); j += 1
        if j >= n: raise ValueError("unbalanced backtick")
        return "".join(body), j + 1
    def subst(i, put):  # i at `$((`, `$(` or a backtick: (the word that stays, index after it). A command substitution body is
        # checked as its own command (put, #160; backticks #166) unless it only reads one file (#97). Arithmetic stays as written:
        # unquoted, shlex still lexes `$((gh pr merge 5) && x)`, which bash runs as nested subshells when it is no arithmetic
        if text.startswith("$((", i):
            j = arith(i + 1, put); return text[i:j], j
        if text[i] == "`":
            try: raw, j = tick(i)
            except ValueError: return "`", i + 1  # an unclosed backtick: text, as before #166 (bash runs the lines before it)
            s = prep(raw)
        else:
            s, j = scan(i + 2, True); raw = text[i + 2:j - 1]
        c = cat_sub(raw)
        if not c: put(s)
        return c or "$()", j  # never lexed as a command in a word, so its quotes must not reach shlex
    def dq(i, hoist):  # after an opening double quote: (body with substitutions collapsed to $(), index after the closing quote); hoist takes each substitution body
        out = []
        while i < n:
            ch = text[i]
            if ch == DQ: return "".join(out), i + 1
            if ch == BS and i + 1 < n:
                if text[i + 1] != NL: out.append(text[i:i + 2])  # backslash-newline: the shell deletes both
                i += 2
            elif ch == "`" or text.startswith("$(", i):
                w, i = subst(i, hoist); out.append(w)
            else:
                out.append(ch); i += 1
        raise ValueError("unbalanced double quote")
    def scan(i, closer):  # command text from i: (cleaned text, index after it); closer: stop after the `)` that ends a $( .. )
        out, depth, esc, at = [], 0, -2, [0]  # esc: index of the last backslash-escaped character; at: where the current command starts in out
        marks, stack = [at], []  # marks: positions in out kept valid across inserts; stack: (opener, position) of the open compound commands
        def put_at(cell, s):  # place s as a command of its own at a marked position
            if not s.strip(): return
            p = cell[0]; out.insert(p, s + NL)
            for c in marks:
                if c is cell or c[0] > p: c[0] += 1
        def hoist(s): put_at(at, s)  # a substitution body runs before the command it sits in (#160)
        def mark():
            c = [at[0]]; marks.append(c); return c
        def head():  # nothing but reserved words since the current command started: a word here is in command position
            return all(w in HEAD for w in "".join(out[at[0]:]).split())
        def close(w):  # a closer ends the compound on top of the stack: its redirects run before that compound starts (#166)
            if stack and stack[-1][0] in CLOSES[w]: at[0] = stack.pop()[1][0]
        while i < n:
            ch = text[i]
            if ch == BS and i + 1 < n:
                if text[i + 1] != NL: out.append(text[i:i + 2]); esc = i + 1
                i += 2
            elif ch == SQ:
                j = text.find(SQ, i + 1)
                j = n - 1 if j < 0 else j  # unterminated: the rest stays, shlex reports it
                out.append(text[i:j + 1]); i = j + 1
            elif ch == "$" and text.startswith(SQ, i + 1):  # ANSI-C string: backslash escapes, so an escaped quote does not close it
                j = i + 2
                while j < n and text[j] != SQ: j += 2 if text[j] == BS else 1
                if j >= n: raise ValueError("unbalanced ANSI-C quote")
                out.append("$" + SQ + text[i + 2:j].replace(SQ, "_") + SQ); i = j + 1  # keep the `$`: the word is built at run time (escapes undecoded here), so dyn() leaves it unchecked like "$VAR"
            elif ch == DQ:
                s, i = dq(i + 1, hoist); out.append(DQ + s + DQ)
            elif text.startswith("$((", i) or text.startswith("((", i):  # `<<` in here is a shift; kept as written (see subst)
                j = arith(i + (ch == "$"), hoist); out.append(text[i:j]); i = j
            elif ch == "`" or text.startswith("$(", i):  # a substitution is one word for shlex (the marker or the placeholder), so the command around it stays whole
                w, i = subst(i, hoist); out.append(DQ + w + DQ)
            elif text.startswith("$[", i):  # legacy arithmetic: `<<` in here is a shift
                j = text.find("]", i)
                j = n if j < 0 else j + 1
                out.append(text[i:j]); i = j
            elif ch == ")" and closer and depth == 0:
                return "".join(out), i + 1
            elif ch == "#" and esc != i - 1 and (i == 0 or text[i - 1] in WORD_START):
                while i < n and text[i] != NL: i += 1
            elif text.startswith("<<<", i):  # here-string
                out.append("<<<"); i += 3
            elif text.startswith("<<", i):
                m = HEREDOC.match(text, i)
                if m:
                    quoted = m.group(4) is None or text[m.start(4) - 1] == BS  # <<EOF expands its body, <<"EOF" <<\EOF do not
                    put = lambda s, c=mark(): put_at(c, s)
                    pending.append(([g for g in m.group(2, 3, 4) if g is not None][0], m.group(1) == "-", quoted, put))
                    out.append(m.group(0)); i = m.end()
                else:
                    out.append("<<"); i += 2
            elif (ch.isdigit() or ch == "{") and (i == 0 or text[i - 1] in WORD_START) and FD.match(text, i):
                i = FD.match(text, i).end()  # the fd is part of the redirect, never an argument: shlex alone cannot tell `2>x` from `2 >x` (#90)
            elif text.startswith(">!", i):  # zsh clobber (also `>>!`, `&>!`): the same redirect as `>|`, its target is the next word (#90)
                out.append(">|"); i += 2
            elif ch == NL:
                out.append(NL); i = bodies(i + 1); at[0] = len(out)
            elif (i == 0 or text[i - 1] in WORD_START) and RESERVED.match(text, i) and head():
                w = RESERVED.match(text, i).group(1)
                if w in CLOSES: close(w)
                else: stack.append((w, mark()))
                out.append(w); i += len(w)
            else:
                if ch == "(": depth += 1; stack.append(("(", mark()))
                elif ch == ")": depth -= 1
                out.append(ch); i += 1
                if ch in ";&|()" and not (ch in "&|" and i > 1 and text[i - 2] in "<>" or ch == "&" and text.startswith(">", i)): at[0] = len(out)  # a separator, not a redirect (>&, >|, &>)
                if ch == ")": close(")")
        if closer: raise ValueError("unbalanced command substitution")
        return "".join(out), i
    return scan(0, False)[0]
RESERVED = re.compile(r"(\{|\}|if|while|until|for|select|case|fi|done|esac)(?=[\s;&|()<>]|\Z)")  # compound openers and closers
CLOSES = {"}": ("{",), ")": ("(",), "fi": ("if",), "done": ("while", "until", "for", "select"), "esac": ("case",)}
HEAD = ("then", "else", "elif", "do", "!", "{", "time", "-p")  # reserved words a compound may follow in command position
def clean_split(text):  # the one lexing path: heredoc bodies and comments gone, newlines separate commands
    lex = shlex.shlex(prep(text), posix=True, punctuation_chars=";&|()<>\n")
    lex.whitespace_split = True
    lex.commenters = ""
    lex.whitespace = " \t\r"
    return split(list(lex))
ALIAS = {("pr", "new"): ("pr", "create"), ("issue", "new"): ("issue", "create")}  # gh help pr create: ALIASES
def gh_cmd(s):  # (group, subcommand) of a gh call, flags before and after the group skipped: gh -R x pr --repo=y create
    words, i = [], 1
    while i < len(s) and len(words) < 2:
        if s[i] in ("-R", "--repo"): i += 2
        elif s[i].startswith("-"): i += 1
        else: words.append(s[i]); i += 1
    return ALIAS.get(tuple(words), tuple(words))
BOOL = {  # flags without a value per guarded command (gh <cmd> --help, gh 2.x); any other flag takes the next word (#71)
    ("pr", "create"): {"-d", "--draft", "--dry-run", "-e", "--editor", "-f", "--fill", "--fill-first", "--fill-verbose", "--no-maintainer-edit", "-w", "--web"},
    ("pr", "edit"): {"--remove-milestone"},
    ("pr", "merge"): {"--admin", "--auto", "-d", "--delete-branch", "--disable-auto", "-m", "--merge", "-r", "--rebase", "-s", "--squash"},
    ("issue", "create"): {"-e", "--editor", "-w", "--web"},
    ("issue", "edit"): {"--remove-milestone", "--remove-parent", "--remove-type"},
    ("issue", "comment"): {"--create-if-none", "--delete-last", "--edit-last", "-e", "--editor", "-w", "--web", "--yes"},
}
TRUE = ("1", "t", "T", "true", "TRUE", "True")  # pflag ParseBool
def redirect(t):  # a redirect operator as shlex splits it (`>`, `2` `>&` `1`, `&>`, `>|`, `<<<`): it and its target are not arguments
    return bool(t) and set(t) <= set("<>&|") and ("<" in t or ">" in t)
def argv(s):  # the words gh gets: redirect operators and their targets dropped, so a redirect target is never read as a flag (#90)
    out, skip = [], False
    for t in s:
        if skip: skip = False
        elif redirect(t): skip = True
        else: out.append(t)
    return out
META = re.compile(r"[$`*?\[\]{}~<>|&;()!]")  # shell syntax in a word (tokens come unquoted, so a quoted one counts too: fail closed)
def gh_help(s, g):  # gh prints help and runs nothing: a real -h/--help, not a flag value (--title --help, -dt --help) nor after `--`
    bools, need = BOOL.get(g, set()), False  # need: the flag before still takes the next argument as its value
    for t in s[1:]:
        if META.search(t): return False  # fail closed (#90): the help word counts only after plain words; any redirect, variable, glob or fd before it voids the exemption
        if need:
            need = False
            continue
        if t == "--": return False
        if t in ("-h", "--help") or t.startswith("--help=") and t[7:] in TRUE: return True
        if t.startswith("--"):
            need = "=" not in t and t not in bools  # a flag that takes a value, or one not known as bool (fail closed)
        elif t.startswith("-") and len(t) > 1:  # a short bundle (-dt): the first char that is not a known bool takes the rest, else the next word
            for k in range(1, len(t)):
                if "-" + t[k] not in bools:
                    need = k == len(t) - 1
                    break
    return False
def pr_merge(s):  # gh [-R repo] pr [-R repo] merge …, not a help call
    return gh_cmd(argv(s)) == ("pr", "merge") and not gh_help(s, ("pr", "merge"))
END = ("fi", "done", "esac", "}", "end")
SHELLS = {"bash": "oO", "rbash": "oO", "sh": "oO", "dash": "o", "zsh": "o"}  # the scanned shells and their option letters that take a value (#116; rbash is bash, #160)
def script(a, sh):  # the script of a `<shell> -c` call, else None. Mirrors the option parsing of each shell, measured in test-guard.sh (#96, #114, #116):
    # bash, sh (bash 3.2 posix; dash on Linux, which refuses every form where the two differ): every o / O takes its own next word.
    # dash: o takes the next word; -O and long options are illegal (nothing runs). zsh: O is a plain flag, o takes the rest of its
    # word when there is one (-oerrexit), else the next word; b ends the options after its word; long options take no value;
    # digits are option letters (-1c), a trailing - ends the options after its word (-c-), trailing whitespace is ignored ("-c ").
    # A bare + is a no-op word in bash and dash and ends the options in zsh, like a bare -.
    vals, zsh = SHELLS[sh], sh == "zsh"
    j, c = 1, False  # c: a -c / +c was seen among the options
    while j < len(a):
        t = a[j]
        if t in ("--", "-") or t == "+" and zsh: j += 1; break  # end of options: the next word is the script (with -c), else a script file
        if t == "+": j += 1; continue
        if re.fullmatch(r"[-+][A-Za-z0-9]*-?\s*" if zsh else r"[-+][A-Za-z]+", t):  # a short bundle (-oe, -eo, -ooe x y, +Oo), c may sit anywhere in it (-co, -oc)
            j, end = j + 1, False
            for k in range(1, len(t)):
                if t[k] == "c": c = True
                elif zsh and t[k] in "b-": end = True
                elif zsh and t[k].isspace(): break
                elif t[k] in vals:
                    if zsh and k < len(t) - 1: break  # zsh: the rest of the word is the option name
                    j += 1
            if end: break
        elif t.startswith("--"): j += 2 if sh in ("bash", "rbash", "sh") and t in ("--rcfile", "--init-file") else 1  # long options before -c (--norc, --login, --rcfile FILE)
        else: break
    return a[j] if c and j < len(a) else None  # a missing value or script: the shell errors out, nothing runs
LOOSE = {"ksh", "ksh93", "rksh", "mksh", "lksh", "oksh", "pdksh", "ash", "yash", "posh", "hush", "csh", "tcsh", "fish", "pwsh", "powershell"}  # shells without a measured model (#155, #160)
PWSH = ("pwsh", "powershell")
def isc(t, sh):  # an option word that may start the script of a loose shell: a c in a short bundle, --c…; case-insensitive for
    # PowerShell (-Command, -co, -cwa; #160) and fish (-C runs its value like -c), and fish --init-command (#166)
    ci = re.I if sh in PWSH or sh == "fish" else 0
    return re.fullmatch(r"[-+][A-Za-z0-9]*c[A-Za-z0-9]*", t, ci) or re.match(r"--c", t, ci) or sh == "fish" and t.startswith("--i")
def ps_opt(t, name, least):  # a PowerShell parameter word naming `name`: any case, any prefix of at least `least` letters
    k = re.sub(r"^--?", "", t).lower() if t.startswith("-") else ""
    return len(k) >= least and name.startswith(k)
def ps_enc(t): return ps_opt(t, "encodedcommand", 1) or t.lstrip("-").lower() == "ec"  # -e, -ec, -enc, -EncodedCommand
def decode(v):  # the script of pwsh -EncodedCommand: base64 of UTF-16LE; None when it does not decode (pwsh refuses it, nothing runs)
    try: return base64.b64decode(v, validate=True).decode("utf-16-le")
    except (ValueError, UnicodeDecodeError): return None
def ps_dir(a):  # the -WorkingDirectory (-wd) value of a pwsh call, before its command option; None: none given
    for k in range(1, len(a) - 1):
        if a[k].lstrip("-").lower() == "wd" or ps_opt(a[k], "workingdirectory", 2): return a[k + 1]
        t = a[k].lstrip("-").lower()
        if ps_opt(a[k], "command", 1) or t == "cwa" or ps_opt(a[k], "commandwithargs", 8) or ps_enc(a[k]) or ps_opt(a[k], "file", 1):
            break  # the script or file starts here: a -wd after it belongs to the script (review of #170)
    return None
def scripts(a):  # the words a shell call may run as its script, the likeliest first ([]: not a shell, or nothing runs). bash, sh, dash
    # and zsh follow their measured models (script()); the shells in LOOSE (also busybox sh|ash|hush) are scanned fail closed: with
    # a -c in an option word (isc), every non-option word after the shell name and the value of every --name=value word may be the
    # script, so no option grammar of theirs can hide it (#155, D1). Tools that hand a string to a shell are scanned the same way (#166)
    if not a: return []
    sh = os.path.basename(a[0])
    if sh in SHELLS:
        s = script(a, sh)
        return [] if s is None else [s]
    if sh == "busybox" and len(a) > 1 and a[1] in ("sh", "ash", "hush"): sh, a = "ash", a[1:]  # busybox sh is ash, not bash
    if sh == "busybox" and len(a) > 1 and a[1] in STRING: sh, a = a[1], a[1:]
    if sh in STRING:  # watch: the words after its options, joined, go to sh -c
        r = wrap_opts(STRING[sh], a[1:])
        return [] if r is None or 1 + r[0] >= len(a) else [" ".join(a[1 + r[0]:])]
    if sh in ("flock", "script"):  # flock FILE -c CMD, script -c CMD (also FILE -qc CMD, --command=CMD): every -c value may be the script
        # BSD script FILE CMD…: the words after the file run as a command, whose own -c (setsid -c) may be the one seen: checked too
        r = wrap_opts(WRAP[sh], a[1:])
        cmd = [" ".join(shlex.quote(w) for w in a[1 + r[0]:])] if r and 1 + r[0] < len(a) else []
        return [t.partition("=")[2] if t.startswith("--") and "=" in t else a[k + 1]
                for k, t in enumerate(a) if k and cflag(t, sh) and ("=" in t or k + 1 < len(a))] + cmd
    enc = [d for d in (decode(a[k + 1]) for k in range(1, len(a) - 1) if ps_enc(a[k])) if d is not None] if sh in PWSH else []
    if sh not in LOOSE or not any(isc(t, sh) for t in a[1:]): return enc
    words = [t.partition("=")[2] if t.startswith("--") else t for t in a[1:] if not t.startswith(("-", "+")) or t.startswith("--") and "=" in t]
    if sh in PWSH:  # pwsh joins every word after its command option into one script (pwsh -c gh pr merge 5; split words): checked joined, first; any
        # option with a c may be the command option (-NonInteractive -c), so the words after each are joined, the last first (review of #167)
        words = [" ".join(a[k + 1:]) for k in range(len(a) - 1, 0, -1) if isc(a[k], sh)] + words
    return enc + words
def strtool(a):  # watch, flock, script (also behind busybox): a string handed on, which costs no shell level (review of #170)
    w = os.path.basename(a[0]) if a else ""
    return w in STRING or w in ("flock", "script") or w == "busybox" and a[1:2] and a[1] in STRING
def merge_scan(text, depth=0):  # (has a real `gh pr merge`, another command follows one in the same call)
    try:
        ms, _ = clean_split(text)
    except ValueError:
        return False, False
    has = False
    for i, s in enumerate(ms):
        s = strip_env(s)
        if not s: continue
        exe = os.path.basename(s[0])
        found = False
        if exe == "gh" and pr_merge(s):
            found = True
        elif depth < 2 or strtool(s):  # bash -c, bash -lc, bash -c --, ksh -c with a script argument
            for sc in scripts(argv(s)):
                h, chained = merge_scan(sc, depth + (not strtool(s)))
                if chained: return True, True
                found = found or h
        if found:
            has = True
            for later in ms[i + 1:]:
                later = argv(strip_env(later))  # a redirect alone (`( gh pr merge 5 ) 2>x`) is part of the command before it (#166)
                if later and not later[0].startswith("#") and later[0] not in END: return True, True
    return has, False
if merge_scan(cmd)[1]: print("merge-chain\tnone\t-\t")
def dyn(v):  # built by the shell at run time (command substitution, variable, heredoc): cannot be checked here
    return "$" in v or "`" in v or "<<" in v
def inline(v):  # an inline body: checked as is, or a body file when it is exactly one $(cat f) (#97), else built at run time
    m = CAT_MARK.fullmatch(v)
    if m: return "catfile", base64.b64decode(m.group(1)).decode()
    return ("unverifiable", "") if dyn(v) else ("inline", base64.b64encode(v.encode()).decode())
def body(s):
    for i, t in enumerate(s):
        if t in ("--body-file", "-F") and i + 1 < len(s): return "file", s[i + 1]
        if t.startswith("--body-file="): return "file", t.split("=", 1)[1]
        if t in ("--body", "-b") and i + 1 < len(s): return inline(s[i + 1])
        if t.startswith("--body="): return inline(t.split("=", 1)[1])
    return "none", ""
def target(s, env):  # the repo a gh call names: -R / --repo, else a GH_REPO= prefix; "-" when it names none
    for i, t in enumerate(s):
        if t in ("-R", "--repo") and i + 1 < len(s): return s[i + 1] or "-"
        if t.startswith("--repo="): return t.split("=", 1)[1] or "-"
        if t.startswith("-R") and not t.startswith("-R=") and len(t) > 2: return t[2:]
    for t in env:
        if t.startswith("GH_REPO="): return t.split("=", 1)[1] or "-"
    return "-"
MERGE_VALS = ("-R", "--repo", "-b", "--body", "-F", "--body-file", "-t", "--subject", "-A", "--author-email")
def merge_args(a):  # (PR argument, --match-head-commit value) of a gh pr merge call; "" when it gives none (#233)
    i, words, pr, sha = 1, 0, "", ""
    while i < len(a):
        t = a[i]
        if t == "--":
            if not pr and i + 1 < len(a): pr = a[i + 1]
            break
        if t.startswith("--match-head-commit="): sha = t.split("=", 1)[1]
        elif t == "--match-head-commit": sha = a[i + 1] if i + 1 < len(a) else ""; i += 1
        elif t in MERGE_VALS: i += 1
        elif t.startswith("-"): pass
        elif words < 2: words += 1  # the words pr and merge
        elif not pr: pr = t
        i += 1
    return pr, sha
def merge_target(a, call, env):  # the repo a gh pr merge names: -R / --repo / a GH_REPO= prefix, else a GH_REPO set earlier in
    # the command (None there: built at run time), else the one the hook inherited; "-": none, gh reads the checkout
    t = target(a, call.pre)
    if t != "-": return t
    if "GH_REPO" in env: return "$" if env["GH_REPO"] is None else (env["GH_REPO"] or "-")
    return os.environ.get("GH_REPO") or "-"
VAR = re.compile(r"\$(?:\{([A-Za-z_]\w*)\}|([A-Za-z_]\w*))")
ASSIGN = re.compile(r"([A-Za-z_]\w*)=(.*)", re.S)
def expand(w, env):  # a word as the shell expands it, for $NAME, ${NAME} and a leading ~ only; None: built at run time (#88)
    if w == "~" or w.startswith("~/"):
        home = env["HOME"] if "HOME" in env else os.environ.get("HOME")
        if home is None: return None
        w = home + w[1:]
    out, i = [], 0
    for m in VAR.finditer(w):
        name = m.group(1) or m.group(2)
        v = env[name] if name in env else os.environ.get(name)  # assigned in this command (None: at run time), else the hook environment
        if v is None: return None
        out += [w[i:m.start()], v]; i = m.end()
    out.append(w[i:])
    lits = [p for k, p in enumerate(out) if k % 2 == 0]  # the parts no variable filled in
    return None if any("$" in p or "`" in p for p in lits) else "".join(out)
def track(s, env, cwd):  # apply what a segment sets for later ones: NAME=value alone or after export & co, a cd. Returns cwd (None: unknown)
    if not strip_env(s) or s[0] in ("export", "declare", "typeset", "local", "readonly"):
        for t in s:
            m = ASSIGN.fullmatch(t)
            if m: env[m.group(1)] = expand(m.group(2), env)
    elif s[0] == "cd":
        a = [t for t in argv(s)[1:] if t not in ("-L", "-P", "-e", "-@")]
        d = expand(a[0], env) if a and a[0] != "-" else (None if a else expand("~", env))
        if d is None: return None
        cwd = d if os.path.isabs(d) else (os.path.join(cwd, d) if cwd is not None else None)
        return os.path.normpath(cwd) if cwd is not None else None
    return cwd
def resolve(kv, env, cwd):  # a body file path the shell would open, or ("unresolved", path) when the guard cannot know it (#88)
    k, v = kv
    if k not in ("file", "catfile") or k == "file" and v == "-": return kv  # `cat -` reads stdin: unresolved below
    p = expand(v, env)
    if p is not None and not os.path.isabs(p): p = os.path.join(cwd, p) if cwd is not None else None
    return (k, p) if p is not None and v != "-" else ("unresolved", v)
PG_VAL = set("FGMNOPUdgrstu")  # pgrep short options that take a value (macOS and procps); -c counts on procps, so it stays a flag
PG_LVAL = ("--delimiter", "--pgroup", "--group", "--parent", "--session", "--terminal", "--euid", "--uid", "--pidfile",
           "--runstates", "--signal", "--ns", "--nslist", "--cgroup", "--env", "--older")
def pgrep_full(a):  # (patterns, -i, -x) of a `pgrep -f` call; None: no -f, or a help/version call that runs no match
    full, icase, exact, pats, i = False, False, False, [], 1
    while i < len(a):
        t = a[i]; i += 1
        if t == "--": pats += a[i:]; break
        if t.startswith("--"):
            n, eq, _ = t.partition("=")
            if n in ("--help", "--version"): return None
            if n == "--full": full = True
            elif n == "--ignore-case": icase = True
            elif n == "--exact": exact = True
            elif n in PG_LVAL and not eq: i += 1
        elif t.startswith("-") and len(t) > 1:
            for k in range(1, len(t)):
                c = t[k]
                if c == "V": return None
                if c == "f": full = True
                elif c == "i": icase = True
                elif c == "x": exact = True
                elif c in PG_VAL:
                    if k == len(t) - 1: i += 1  # the value is the next word, else the rest of this one
                    break
        else: pats.append(t)  # GNU getopt permutes: options may follow the pattern (procps)
    return (pats, icase, exact) if full else None
POSIX = {"alpha": "a-zA-Z", "digit": "0-9", "alnum": "a-zA-Z0-9", "upper": "A-Z", "lower": "a-z", "space": r"\s",
         "blank": r" \t", "xdigit": "0-9A-Fa-f", "punct": r"!-/:-@\[-`{-~", "word": r"\w"}  # ERE bracket classes in Python re terms
def self_match(p, icase, exact):  # the pattern finds the command text a forked copy of the shell carries in its argv (#200)
    if dyn(p): return False  # built at run time: cannot be told here
    p = re.sub(r"\[:(\w+):\]", lambda m: POSIX.get(m.group(1), m.group(0)), p)
    import warnings
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("ignore")  # a nested-set FutureWarning would reach stderr
            # -x: the pattern must match the whole argv of the forked shell, which holds more than the command text alone
            # re.S: pgrep compiles its ERE without REG_NEWLINE, so `.` also matches a newline of a multi-line script
            return (re.fullmatch if exact else re.search)(p, cmd, re.S | (re.I if icase else 0)) is not None
    except re.error: return False  # not a Python regex: fail open (pgrep reads ERE)
def lead(raw):  # the reserved words a segment starts with: `do while`, `! until`, `for`
    out = []
    for t in raw:
        if t in KW or t in ("for", "select"): out.append(t)
        if t not in KW: break
    return out
def findings(segs, seps, env=None, cwd="", depth=0, loop=False):
    env = {} if env is None else env
    if cwd == "":
        try: cwd = os.getcwd()
        except OSError: cwd = None  # the session cwd is gone: a relative body-file path is unresolvable
    loops = []  # the open loops of this script: w (while/until) or f (for/select), closed by `done`
    opens = [[w for w in lead(r) if w in ("while", "until", "for", "select")] for r in segs]

    for idx, (raw, sep) in enumerate(zip(segs, seps)):
        loops += ["w" if w in ("while", "until") else "f" for w in opens[idx]]
        # a $(..) in a while/until condition is hoisted before the loop as its own line (prep), with $() left in its place
        hoisted = sep == NL and idx + 1 < len(segs) and any(w in ("while", "until") for w in opens[idx + 1]) \
            and any("$()" in t for t in segs[idx + 1])
        in_loop = loop or "w" in loops or hoisted
        if raw[:1] == ["done"] and loops: loops.pop()
        call = Call(raw)
        s = call.words
        if call.bad: yield "unparsable\tnone\t-\t"  # an env -S string that does not split
        if not s:
            if call.sets: track(raw, env, cwd)
            continue
        here = cwd  # where this call runs: env -C DIR moves it alone, never the commands after it (#155)
        for d in call.dirs:
            d = None if d is None else expand(d, env)
            here = None if d is None or here is None and not os.path.isabs(d) else os.path.normpath(os.path.join(here or "", d))
        a = argv(s)
        exe = os.path.basename(s[0])
        g = gh_cmd(a) if exe == "gh" else ()
        if g and gh_help(s, g): continue  # a help call runs nothing (#71)
        bd = lambda: resolve(body(a), env, here)
        if g == ("pr", "merge"):  # the merge-gate check (#233): where it runs, which repo and PR, the gated head
            pr, sha = merge_args(a)
            v = json.dumps([here or "", pr, sha])
            yield "pr-merge\tnone\t%s\t%s" % (merge_target(a, call, env), base64.b64encode(v.encode()).decode())
        elif g == ("pr", "create"):
            k, v = bd(); yield "pr-create\t%s\t%s\t%s" % (k, target(a, call.pre), v)
        elif g == ("issue", "comment"):
            yield "issue-comment\t%s\t-\t%s" % bd()
        elif g == ("pr", "edit"):
            k, v = bd(); yield "pr-edit\t%s\t%s\t%s" % (k, target(a, call.pre), v)
        elif g in (("issue", "edit"), ("issue", "create")):
            yield "body-write\t%s\t-\t%s" % bd()
        elif exe == "orca" and s[1:2] == ["orchestration"] and s[2:3] == ["check"] and "--wait" in s:
            yield "check-wait\tnone\t-\t"
        elif exe == "orca" and s[1:2] == ["orchestration"] and sep == "&" and s[2:3] == ["ask"]:
            yield "trailing-amp\tnone\t-\t"
        elif exe == "pgrep":
            r = pgrep_full(a) if in_loop else None
            for p in (r[0] if r else []):
                if self_match(p, r[1], r[2]): yield "pgrep-loop\tnone\t-\t" + base64.b64encode(p.encode()).decode()
        elif depth < 2 or strtool(a):  # bash -c, ksh -c with a script argument: the wrapped calls are checked as if written here (#96, #155)
            d = ps_dir(a) if exe in PWSH else None  # pwsh -WorkingDirectory DIR runs the script in DIR (#166)
            if d is not None:
                d = expand(d, env)
                here = None if d is None or here is None and not os.path.isabs(d) else os.path.normpath(os.path.join(here or "", d))
            for k, sc in enumerate(scripts(a)):
                try: inner = clean_split(sc)
                except ValueError:
                    if k == 0: yield "unparsable\tnone\t-\t"  # only the likeliest script warns: the other words of a loose shell may be plain arguments (an apostrophe in one)
                    continue
                for f in findings(*inner, env=dict(env), cwd=here, depth=depth + (not strtool(a)), loop=in_loop): yield f  # a copy: the script sees the outer assignments and cwd
        if not call.wrapped: cwd = track(s, env, cwd)  # env cd / nohup cd change no cwd of this shell
# One view: prep() (comments, heredoc bodies and line continuations gone, quotes normalised) lexed by shlex. A command it
# still cannot lex is reported as `unparsable` (the shell part warns; D2 on #36), never dropped silently.
try:
    segs, seps = clean_split(cmd)
except ValueError:
    print("unparsable\tnone\t-\t")
else:
    seen = set()
    for f in findings(segs, seps):
        if f not in seen: seen.add(f); print(f)
')
py_rc=$?

# A non-zero python exit (crash, SyntaxError) must never pass silently (#38): warn on stderr and exit 1, which Claude Code
# shows as a non-blocking error (exit 2 would let a guard bug block every guarded call; D3 on #36).
warn() { echo "guard.sh (agent-workflow) WARNING: $1" >&2; }
if [ "$py_rc" != 0 ]; then
  warn "the parse block failed (exit $py_rc); the guarded-command checks were skipped for this call. Fix guard.sh."
  exit 1
fi

[ -n "$findings" ] || exit 0

TMPS=""; trap 'rm -f $TMPS' EXIT
block() { echo "guard.sh (agent-workflow): $*" >&2; exit 2; }

body_file() { # body_file <kind> <value>: print a readable path, or nothing when the file does not exist yet
  case "$1" in
    file) [ -f "$2" ] && echo "$2" ;;
    inline) local t; t=$(mktemp); TMPS="$TMPS $t"; printf '%s' "$2" | base64 -d >"$t"; echo "$t" ;;
  esac
}

CFG=""
load_cfg() { # the settings and the project's functions, once: defaults, the global file, the repo config
  [ -z "$CFG" ] || return 0
  # shellcheck source=lib.sh
  . "$DIR/lib.sh"; wf_load; CFG=1
}
attribution_on() { load_cfg; [ "${WF_PR_ATTRIBUTION:-on}" != off ]; }
has_closes() { . "$DIR/lib.sh"; wf_pr_links_issue "$1"; } # the one PR-issue link rule, shared with merge-pr.sh prep (lib.sh)
has_attribution() { grep -Fq 'Generated with [Claude Code]' "$1"; }
slug() { # slug <owner/repo | HOST/owner/repo | URL>: owner/repo in lower case
  local s=${1%/}
  s=${s%.git}
  case "$s" in *://*) s=${s#*://}; s=${s#*/} ;; *@*:*) s=${s#*:} ;; */*/*) s=${s#*/} ;; esac
  printf '%s' "$s" | tr '[:upper:]' '[:lower:]'
}
same_repo() { # same_repo <target>: 1 only when the PR names a repo that no GitHub remote of this checkout points to
  local t r u known=0
  case "$1" in - | "" | *'$'* | *'`'*) return 0 ;; esac # none named, or built at run time: this repo, as far as we can tell
  t=$(slug "$1")
  for r in $(git remote 2>/dev/null); do
    u=$(git remote get-url "$r" 2>/dev/null) || continue
    case "$u" in *github.com[:/]*/*) ;; *) continue ;; esac
    known=1
    [ "$(slug "$u")" != "$t" ] || return 0
  done
  [ "$known" = 0 ] # no GitHub remote to compare with: apply the check
}
project_check() { # project_check <body file> <target repo>: the session repo's wf_pr_body_check, for its own PRs only
  local msg
  same_repo "$2" || return 0
  load_cfg
  if wf_has wf_pr_body_check; then
    msg=$(wf_pr_body_check "$1" 2>&1) || block "project check (.claude/issue-workflow.sh wf_pr_body_check): $msg"
  fi
}

merge_gate() { # merge_gate <target> <value>: a `gh pr merge` from a session outside the PR's repo (#233). Claude Code loads
  # project hooks from the session's project dir only, so the repo's own gate hook does not fire here: the merge needs
  # `merge-pr.sh gate` first, its head pinned with --match-head-commit, and the gate record holding that head
  local target=$1 v mcwd mpr msha t="" n="" rec how
  [ -n "${CLAUDE_PROJECT_DIR:-}" ] || return 0 # no session (guard run by hand): nothing to compare with
  v=$(printf '%s' "$2" | base64 -d 2>/dev/null) || v='["","",""]'
  mcwd=$(jq -r '.[0]' <<<"$v"); mpr=$(jq -r '.[1]' <<<"$v"); msha=$(jq -r '.[2]' <<<"$v" | tr '[:upper:]' '[:lower:]')
  . "$DIR/lib.sh"
  # the repo gh merges in: a PR URL names its own (on any host: GitHub Enterprise too, #236), else -R / GH_REPO, else the
  # checkout the call runs in
  case "$mpr" in
    *github.com/*/*/pull/*) t=${mpr#*github.com/} ;;
    *://*/*/*/pull/*) t=${mpr#*://}; t=${t#*/} ;;
  esac
  if [ -n "$t" ]; then n=${t#*/*/pull/}; n=${n%%[/?#]*}; t=$(slug "${t%%/pull/*}"); fi
  if [ -z "$t" ]; then
    case "$target" in
      *'$'* | *'`'*) block "cannot tell which repo this 'gh pr merge' targets (built at run time), so the merge-gate check cannot run. Name it literally: gh pr merge <n> -R <owner/repo> ..." ;;
      -) [ -n "$mcwd" ] || block "cannot tell where this 'gh pr merge' runs (a cd the guard cannot follow), so the merge-gate check cannot run. Run it from a literal directory, or with -R <owner/repo>."
         t=$(wf_checkout_slug "$mcwd" 2>/dev/null) || return 0 # not a GitHub checkout: gh finds no PR to merge there
         t=$(slug "$t") ;;
      *) t=$(slug "$target") ;;
    esac
    n=$mpr
  fi
  wf_session_in_repo "$t" && return 0 # a session in the PR's repo: its project gate hook fires on this call
  how="Run 'merge-pr.sh gate ${n:-<pr>} -R $t [-C <checkout of $t>]' (an awaited background command: it runs $t's own pre-merge hooks), then merge with the line it prints (--match-head-commit <sha>)."
  case "$n" in '' | *[!0-9]*) block "'gh pr merge' of $t from a session outside that repo needs a literal PR number or URL (not a branch or the current one): its project gate hook does not fire here. $how" ;; esac
  case "$msha" in *[!0-9a-f]*) msha="" ;; esac
  [ ${#msha} = 40 ] || block "gh pr merge of $t #$n from a session outside that repo: its project gate hook does not fire here, and the call names no gated head (--match-head-commit <40-hex sha>). $how"
  rec=$(wf_gate_record "$t" "$n")
  [ -f "$rec" ] && [ "$(cat "$rec" 2>/dev/null)" = "$msha" ] ||
    block "gh pr merge of $t #$n from a session outside that repo: no passed merge gate for head $msha (record $rec). $how"
}

while IFS=$'\t' read -r kind bkind repo value; do
  # A body file the guard cannot locate would skip every check below (an empty $S/body.md once wiped a spec, #88): fail closed.
  [ "$bkind" = unresolved ] && block "cannot tell which file '$value' names (in --body-file or --body \"\$(cat …)\") (a variable or substitution built at run time, or a relative path after a cd it cannot follow), so the body checks would be skipped. Use a literal path, or set the variable in the same command (S=/dir; gh … --body-file \$S/body.md)."
  # `--body "$(cat f)"` (#97): cat on a missing or unreadable file yields an empty body, so the file must be there now.
  if [ "$bkind" = catfile ]; then
    { [ -f "$value" ] && [ -r "$value" ]; } || block "the body reads '$value' with \$(cat …), but that file does not exist or cannot be read yet: the body would be empty. Write the file in an earlier call, then pass it with --body-file."
    bkind=file
  fi
  case "$kind" in
    unparsable)
      # Valid bash this lexer cannot read, or a command the shell rejects too: fail open, but say so (D2 on #36).
      msg="could not parse this command (unbalanced quotes?); the guarded-command checks were skipped for this call."
      warn "$msg"; jq -nc --arg m "guard.sh: $msg" '{systemMessage: $m}'
      continue ;;
    check-wait)
      block "no 'orca orchestration check --wait' (Orca V3): end your turn instead; Orca wakes you when a worker reports, asks or stops, and then you run the plain 'check' the wake names. A waiter takes that mail and leaves Orca nothing to wake you with." ;;
    pgrep-loop)
      pat=$(printf '%s' "$value" | base64 -d 2>/dev/null)
      block "'pgrep -f $pat' sits in a while/until loop, and its pattern matches this command's own text: a forked copy of the shell (a background job or pipeline stage on macOS, the shell itself on Linux) carries that text, so pgrep can find that copy instead of the process you wait for, and the loop never ends. Wait on a log line, a file or a port (lsof -ti :PORT) instead, or give pgrep a pattern that skips itself: pgrep -f '[n]ode server'." ;;
    trailing-amp)
      block "no trailing '&' on 'orca orchestration ask': a detached call is lost. Run it in the foreground; it returns at once from a Dispatch." ;;
    pr-merge) merge_gate "$repo" "$value" ;;
    merge-chain)
      block "'gh pr merge' must be its own call, after you have read the 'merge-pr.sh prep' output: no '&&', ';', '||', '|' or newline chain with another command (e.g. 'merge-pr.sh after'). Run the merge alone, read its result, then run 'merge-pr.sh after' as a second call." ;;
    pr-create)
      [ "$bkind" = unverifiable ] && continue
      need="'Closes #<n>' (or 'Part of #<n>' / 'No-issue: <reason>')"; attribution_on && need="$need and the PR attribution line"
      [ "$bkind" = none ] && block "gh pr create needs --body-file (or --body) with $need; --fill is not enough."
      f=$(body_file "$bkind" "$value"); [ -n "$f" ] || continue
      has_closes "$f" || block "PR body lacks a line-leading 'Closes #<n>' (the issue it closes), 'Part of #<n>' (a partial PR) or 'No-issue: <reason>' (ad-hoc PR)."
      if attribution_on; then
        has_attribution "$f" || block "PR body lacks the attribution line from the session's attribution instructions ('🤖 Generated with [Claude Code](...)'). A setup without that line sets WF_PR_ATTRIBUTION=off (global settings file or repo config)."
      fi
      project_check "$f" "$repo" ;;
    pr-edit)
      # A PR body written whole must still be a whole body: a fragment (one review line) once replaced a PR's body.
      case "$bkind" in unverifiable|none) continue ;; esac
      f=$(body_file "$bkind" "$value"); [ -n "$f" ] || continue
      grep -q '[^[:space:]]' "$f" || block "refusing an empty issue/PR body ($value): it would wipe the current body."
      whole=1; need="'Closes #<n>' (or 'Part of #<n>' / 'No-issue: <reason>')"
      has_closes "$f" || whole=0
      if attribution_on; then need="$need or the attribution line"; has_attribution "$f" || whole=0; fi
      [ "$whole" = 1 ] || block "gh pr edit --body replaces the WHOLE body, and this one lacks $need (a fragment?). Fetch it ('gh pr view <n> --json body -q .body > file'), change the section, write the whole file back with --body-file."
      # The edited body must pass the project's body check too (a line it requires, broken by an edit, would show only at merge).
      project_check "$f" "$repo" ;;
    body-write)
      case "$bkind" in unverifiable|none) continue ;; esac
      f=$(body_file "$bkind" "$value"); [ -n "$f" ] || continue
      grep -q '[^[:space:]]' "$f" || block "refusing an empty issue/PR body ($value): it would wipe the current body. Check the file first (test -s <file>), and keep the user's original text at the top." ;;
    issue-comment)
      [ "$bkind" = unverifiable ] && continue
      f=$(body_file "$bkind" "$value"); [ -n "$f" ] || continue
      grep -Fq '<!-- decision-' "$f" || block "agent issue comments go through '~/.claude/agent-workflow/bin/decide.sh note <n> \"<text>\"' (an unmarked comment reads as the user's). With --attach, start the body file with '<!-- decision-note -->'."
      msg=$(bash "$DIR/decide.sh" check "$f" 2>&1) || block "$msg" ;;
  esac
done <<<"$findings"
exit 0
