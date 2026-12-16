#!/usr/bin/env python3
"""Generated-option differential test for guard.sh (#168). Run through bin/test-guard-differential.sh.

For every wrapper and shell guard.sh unwraps, every option the real tool accepts (REF below, written from the man pages,
not copied from guard.sh) wraps a guarded gh call in every form and position. Whenever the form runs its command, the
guard must give it the same findings as the bare call. Whether a form runs is measured with the real tool where it is
installed and safe to run (a printf marker in place of the gh call, as `real` / `realw` in test-guard.sh); elsewhere the
reference says so. guard.sh's python block runs in-process (the block between the markers its apostrophe lint uses), so
the whole matrix takes seconds.

Usage: python3 -I guard-differential.py <guard.sh>   (GDIFF_SHOW=<n> prints up to n FAIL lines, default 60)
"""
import base64, concurrent.futures, contextlib, io, json, os, re, shlex, shutil, subprocess, sys, tempfile

GUARD = sys.argv[1]
src = open(GUARD, encoding="utf-8").read()
m = re.search(r"\nfindings=\$\(CMD=\"\$cmd\" \"\$\{GUARD_PYTHON:-python3\}\" -I -c '\n(.*?)\n'\)\n", src, re.S)
if not m:
    print("FAIL [harness] the python block markers of guard.sh were not found")
    print("guard-differential: 0/1 passed")
    sys.exit(1)
CODE = compile(m.group(1), "guard.sh python block", "exec")
pf = re.search(r"\| grep -Eq '([^']*)' \|\| exit 0\n", src)  # the hook's text prefilter: a command it does not match is never parsed
if not pf:
    print("FAIL [harness] the prefilter line of guard.sh was not found")
    print("guard-differential: 0/1 passed")
    sys.exit(1)
PREFILTER = re.compile(pf.group(1))

T = os.path.realpath(tempfile.mkdtemp(prefix="gdiff."))
SUB = os.path.join(T, "sub")
os.makedirs(SUB)
open(os.path.join(T, "empty.md"), "w").close()
open(os.path.join(T, "args.txt"), "w").write("a\n")
os.chdir(T)
for k in ("GDIFF_S", "BASH_ENV", "ENV"):
    os.environ.pop(k, None)


MEMO = {}


def guard(cmd):  # the findings guard.sh prints for a command, as a sorted list (one process, no hook round trip)
    if cmd not in MEMO: MEMO[cmd] = guard1(cmd)
    return MEMO[cmd]


def guard1(cmd):
    if not PREFILTER.search(cmd.replace("\n", " ")): return []
    os.environ["CMD"] = cmd
    g, buf = {"__name__": "guard"}, io.StringIO()
    with contextlib.redirect_stdout(buf):
        exec(CODE, g)
    return sorted(set(nocwd(f) for f in buf.getvalue().splitlines()))


def nocwd(f):  # a pr-merge finding (#233) carries the directory the call runs in, which a wrapper such as env -C moves on
    # purpose (the body-file probes below check that same directory): compared without it, its repo, PR and head stay
    k, _, rest = f.partition("\t")
    if k != "pr-merge": return f
    b, repo, v = rest.split("\t", 2)
    w = json.loads(base64.b64decode(v))
    return "\t".join((k, b, repo, json.dumps(w[1:])))


def tables():  # the wrapper and shell names guard.sh knows: run the block once and read its tables
    os.environ["CMD"] = "true"
    g = {"__name__": "guard"}
    with contextlib.redirect_stdout(io.StringIO()):
        exec(CODE, g)
    return g


q = shlex.quote
E = ["gh", "issue", "edit", "1", "--body-file", os.path.join(T, "empty.md")]
M = ["gh", "pr", "merge", "5"]
M_TAIL = " && echo x"
MARK = ["printf", "%s:%s", "RA", "N"]
ENVR = dict(os.environ, HOME=T, ZDOTDIR=T)
ENVR.pop("CMD", None)


class Ref:  # one tool as its man page describes it
    def __init__(self, name, sv="", glued="", flags="", lv=(), lopt=(), lflags=(), pos=(), norun=(), current=False,
                 real=True, names=(), vals=None, dashvals=None, dirs=(), assigns=False, dashdash=True):
        self.name, self.sv, self.glued, self.flags = name, sv, glued, flags  # short letters: with a value, glued-only value, flags
        self.lv, self.lopt, self.lflags = lv, lopt, lflags  # long options: with a value, with an optional =value, flags
        self.pos, self.norun, self.current, self.real = list(pos), set(norun), current, real
        self.names, self.vals, self.dashvals = names, vals or {}, dashvals or {}
        self.dirs, self.assigns, self.dashdash = dirs, assigns, dashdash  # options that move the call; NAME=value words; `--` ends options

    def longs(self): return list(self.lv) + list(self.lopt) + list(self.lflags)

    def val(self, o): return self.vals.get(o, "x")

    def prefix(self, o):  # the shortest unique prefix of a long option (getopt_long takes any), None when there is none shorter
        for k in range(3, len(o)):
            p = o[:k]
            if [x for x in self.longs() if x.startswith(p)] == [o]: return p
        return None


HV = ("--help", "--version")
# Sources: GNU coreutils 9 (nice, timeout, stdbuf, env, nohup), GNU findutils 4.9 (xargs), util-linux (setsid), sudo 1.9,
# macOS / BSD man pages (caffeinate, xargs, env, nice, time), bash 3.2/5 (exec, command, time keyword), GNU time 1.9.
REF = {
    "nohup": Ref("nohup", lflags=HV, norun=HV, names=("/usr/bin/nohup", "gnohup", "busybox nohup")),
    "nice": Ref("nice", sv="n", lv=("--adjustment",), lflags=HV, norun=HV, vals={"-n": "5", "--adjustment": "5"},
                dashvals={"-n": "-5"}, names=("/usr/bin/nice", "gnice", "busybox nice")),
    "timeout": Ref("timeout", sv="ks", flags="fpv", lv=("--kill-after", "--signal"),
                   lflags=("--foreground", "--preserve-status", "--verbose") + HV, pos=("60",), norun=HV,
                   vals={"-k": "5", "--kill-after": "5", "-s": "TERM", "--signal": "TERM"},
                   names=("/usr/bin/timeout", "gtimeout", "busybox timeout")),
    "sudo": Ref("sudo", sv="aCcDgpRrTtUu", glued="h", flags="AbBEeHiKklnNPSsVv",
                lv=("--auth-type", "--close-from", "--chdir", "--group", "--prompt", "--chroot", "--role", "--type",
                    "--command-timeout", "--other-user", "--user", "--login-class", "--host"),
                lopt=("--preserve-env",),
                lflags=("--askpass", "--background", "--bell", "--edit", "--set-home", "--login", "--remove-timestamp",
                        "--reset-timestamp", "--list", "--no-update", "--non-interactive", "--preserve-groups", "--shell",
                        "--stdin", "--validate") + HV,
                norun=("-e", "-K", "-l", "-V", "-v", "-h", "--edit", "--remove-timestamp", "--list", "--validate") + HV,
                real=False, vals={"-u": "root", "--user": "root", "-g": "staff", "--group": "staff", "-C": "3",
                                  "--close-from": "3", "-T": "10", "--command-timeout": "10", "-D": "/tmp", "--chdir": "/tmp",
                                  "-R": "/", "--chroot": "/", "-p": "pw", "--prompt": "pw", "--preserve-env": "PATH"},
                names=("/usr/bin/sudo",), dirs=("-D", "--chdir"), assigns=True),
    "xargs": Ref("xargs", sv="adEILnPsJRS", glued="eil", flags="0oprtx",
                 lv=("--arg-file", "--delimiter", "--max-args", "--max-procs", "--max-chars", "--process-slot-var"),
                 lopt=("--eof", "--replace", "--max-lines"),
                 lflags=("--null", "--interactive", "--no-run-if-empty", "--verbose", "--exit", "--open-tty",
                         "--show-limits") + HV,
                 norun=HV, vals={"-a": os.path.join(T, "args.txt"), "--arg-file": os.path.join(T, "args.txt"),
                                 "-d": ",", "--delimiter": ",", "-E": "EOF", "--eof": "EOF", "-e": "EOF", "-I": "{}",
                                 "-i": "{}", "--replace": "{}", "-L": "1", "-l": "1", "--max-lines": "1", "-n": "1",
                                 "--max-args": "1", "-P": "2", "--max-procs": "2", "-s": "1000", "--max-chars": "1000",
                                 "-J": "%", "-R": "5", "-S": "255", "--process-slot-var": "SLOT"},
                 dashvals={"-d": "-", "-E": "-"}, names=("/usr/bin/xargs", "gxargs", "busybox xargs")),
    "stdbuf": Ref("stdbuf", sv="ioe", lv=("--input", "--output", "--error"), lflags=HV, norun=HV,
                  vals={"-i": "0", "--input": "0", "-o": "L", "--output": "L", "-e": "L", "--error": "L"},
                  names=("/usr/bin/stdbuf", "gstdbuf")),
    "setsid": Ref("setsid", flags="cfw", lflags=("--ctty", "--fork", "--wait") + HV, norun=HV,
                  names=("/usr/bin/setsid", "busybox setsid")),
    "caffeinate": Ref("caffeinate", sv="tw", flags="dimsu", vals={"-t": "5", "-w": "999999"},
                      names=("/usr/bin/caffeinate",), dashdash=False),
    "exec": Ref("exec", sv="a", flags="cl", current=True, vals={"-a": "name"}),
    "command": Ref("command", flags="pvV", norun=("-v", "-V"), current=True),
    "time": Ref("time", sv="fo", flags="apvqV", lv=("--format", "--output"),
                lflags=("--append", "--portability", "--verbose", "--quiet") + HV, norun=HV + ("-V",), current=True,
                vals={"-f": "%e", "--format": "%e", "-o": os.path.join(T, "time.out"), "--output": os.path.join(T, "time.out")},
                names=("/usr/bin/time", "gtime", "busybox time")),
    "env": Ref("env", sv="uCSPa", flags="0iv", lv=("--unset", "--chdir", "--split-string", "--argv0"),
               lopt=("--default-signal", "--ignore-signal", "--block-signal"),
               lflags=("--ignore-environment", "--null", "--debug", "--list-signal-handling") + HV, norun=HV,
               vals={"-u": "NAME", "--unset": "NAME", "-C": "/tmp", "--chdir": "/tmp", "-S": "-i", "--split-string": "-i",
                     "-P": "/bin:/usr/bin", "-a": "name", "--argv0": "name", "--default-signal": "INT",
                     "--ignore-signal": "INT", "--block-signal": "INT"},
               names=("/usr/bin/env", "genv", "busybox env"), dirs=("-C", "--chdir"), assigns=True),
    # #166: OpenBSD doas, util-linux 2.39 (ionice, chrt, taskset, flock, script), expect unbuffer, procps watch, BSD script
    "doas": Ref("doas", sv="Cu", flags="Lns", norun=("-C", "-L"), real=False, vals={"-u": "root", "-C": "/etc/doas.conf"},
                names=("/usr/bin/doas",)),
    "ionice": Ref("ionice", sv="cnpPu", flags="t", lv=("--class", "--classdata", "--pid", "--pgid", "--uid"),
                  lflags=("--ignore",) + HV, norun=("-p", "-P", "-u", "--pid", "--pgid", "--uid") + HV,
                  vals={"-c": "3", "--class": "idle", "-n": "7", "--classdata": "7", "-p": "1", "-P": "1", "-u": "0",
                        "--pid": "1", "--pgid": "1", "--uid": "0"}, names=("/usr/bin/ionice", "busybox ionice")),
    "chrt": Ref("chrt", sv="TPD", flags="abdefiorRmpv", lv=("--sched-runtime", "--sched-period", "--sched-deadline"),
                lflags=("--all-tasks", "--batch", "--deadline", "--ext", "--fifo", "--idle", "--other", "--rr",
                        "--reset-on-fork", "--max", "--pid", "--verbose") + HV, pos=("0",),
                norun=("-m", "-p", "--max", "--pid") + HV, vals={"-T": "1000000", "-P": "1000000", "-D": "1000000",
                "--sched-runtime": "1000000", "--sched-period": "1000000", "--sched-deadline": "1000000"},
                names=("/usr/bin/chrt", "busybox chrt")),
    "taskset": Ref("taskset", flags="acp", lflags=("--all-tasks", "--cpu-list", "--pid") + HV, pos=("1",),
                   norun=("-p", "--pid") + HV, names=("/usr/bin/taskset", "busybox taskset")),
    "unbuffer": Ref("unbuffer", flags="p", names=("/usr/bin/unbuffer",), dashdash=False),
    "flock": Ref("flock", sv="wE", flags="sxenouF", lv=("--wait", "--timeout", "--conflict-exit-code"),
                 lflags=("--shared", "--exclusive", "--unlock", "--nonblock", "--nb", "--close", "--no-fork", "--verbose") + HV,
                 pos=(os.path.join(T, "lock"),), norun=HV, vals={"-w": "5", "--wait": "5", "--timeout": "5", "-E": "9",
                 "--conflict-exit-code": "9"}, names=("/usr/bin/flock", "busybox flock")),
    "script": Ref("script", sv="EIOBTmotc", flags="adeFfkqr", lv=("--echo", "--log-in", "--log-out", "--log-io", "--log-timing",
                  "--logging-format", "--output-limit", "--command"), lopt=("--timing",),
                  lflags=("--append", "--return", "--flush", "--force", "--quiet") + HV, pos=("/dev/null",),
                  norun=("-c", "--command") + HV, vals={"-E": "never", "--echo": "never", "-I": os.path.join(T, "i.log"),
                  "-O": os.path.join(T, "o.log"), "-B": os.path.join(T, "b.log"), "-T": os.path.join(T, "t.log"),
                  "--log-in": os.path.join(T, "i.log"), "--log-out": os.path.join(T, "o.log"), "--log-io": os.path.join(T, "b.log"),
                  "--log-timing": os.path.join(T, "t.log"), "-m": "classic", "--logging-format": "classic", "-o": "100000",
                  "--output-limit": "100000", "-t": "0", "--timing": os.path.join(T, "t.log")},
                  names=("/usr/bin/script", "busybox script")),
    "watch": Ref("watch", sv="nq", glued="d", flags="bcCegprtwx", lv=("--interval", "--equexit"), lopt=("--differences",),
                 lflags=("--beep", "--color", "--no-color", "--errexit", "--chgexit", "--precise", "--no-rerun", "--no-title",
                         "--no-wrap", "--exec") + HV, norun=HV, real=False, vals={"-n": "5", "--interval": "5", "-q": "3",
                 "--equexit": "3", "-d": "permanent", "--differences": "permanent"}, names=("/usr/bin/watch", "busybox watch")),
}
# a name runs the tool of its base name, except the bash keyword and builtins: a path or a g name is the external binary
CHILD_ALIAS = lambda n: "/" in n or n.startswith(("g", "busybox "))


def word_forms(r, o):  # every spelling of option o of tool r: [(label, words)]
    out = []
    if o.startswith("--"):
        p = r.prefix(o)
        spell = [o] + ([p] if p else [])
        for s in spell:
            if o in r.lv:
                out += [(s, [s, r.val(o)]), (s + "=", [s + "=" + r.val(o)])]
            elif o in r.lopt:
                out += [(s, [s]), (s + "=", [s + "=" + r.val(o)])]
            else:
                out.append((s, [s]))
        return out
    c = o[1]
    other = [f for f in r.flags if f != c and "-" + f not in r.norun]
    if c in r.sv:
        v = r.val(o)
        out += [("-c v", [o, v]), ("-cv", [o + v])]
        if other: out += [("-bc v", ["-" + other[0] + c, v]), ("-bcv", ["-" + other[0] + c + v])]
        if o in r.dashvals: out.append(("-c -v", [o, r.dashvals[o]]))
    elif c in r.glued:
        out += [("-c", [o]), ("-cV", [o + r.val(o)])]
    else:
        out.append(("-c", [o]))
        if other: out.append(("-cb", ["-" + c + other[0]]))
    return out


def options(r):
    return ["-" + c for c in r.sv + r.glued + r.flags] + r.longs()


def base(r):  # a plain option form of the tool for "after another option" (a flag that runs, else a value option)
    for o in options(r):
        if o not in r.norun and o not in r.dirs:
            return word_forms(r, o)[0][1]
    return []


def wrapper_cases(r, g):  # (label, prefix words before the command, runs-by-reference, the prefix whose real run decides)
    # A real run measures each option spelling once, in first position; the other positions of that spelling inherit its
    # verdict (the CI runners spawn processes slowly; review of #170)
    first = [r.name] + r.pos
    cases = [("bare", first, True, first)]
    b = base(r)
    for o in options(r):
        for lab, f in word_forms(r, o):
            ok, key = o not in r.norun, [r.name] + f + r.pos
            cases.append((lab, key, ok, key))
            if b and b != f: cases.append((lab + " after another", [r.name] + b + f + r.pos, ok, key))
            if r.dashdash: cases.append((lab + " --", [r.name] + f + ["--"] + r.pos, ok, key))
            cases.append((lab + " twice", [r.name] + f + f + r.pos, ok, key))
            if r.name != "nohup":
                # under nohup the bash keyword or builtin is a binary: its own prefix decides (review of #170)
                nk = ["nohup"] + key if r.name in BUILTIN else key
                cases.append((lab + " in nohup", ["nohup", r.name] + f + r.pos, ok, nk))
                cases.append((lab + " around nohup", [r.name] + f + r.pos + ["nohup"], ok, key))
    if r.assigns: cases.append(("NAME=value", [r.name] + b + ["FOO=1", "BAR=2"] + r.pos, True, None))
    for n in r.names:
        cases.append(("name " + n, n.split() + r.pos, True, n.split() + r.pos))
        if b: cases.append(("name " + n + " opt", n.split() + b + r.pos, True, n.split() + b + r.pos))
    return cases


def run(cmd, sh=None):  # output of a real run: through bash -c, or the argv of a shell; stdin a line, no tty, 5 s
    argv = ["bash", "-c", "cd " + q(T) + " && " + cmd] if sh is None else sh
    try:
        p = subprocess.run(argv, input="a\n", capture_output=True, text=True, timeout=5, cwd=T, env=ENVR,
                           start_new_session=True)
        return p.stdout + p.stderr
    except subprocess.TimeoutExpired as e:
        return (e.stdout or b"").decode(errors="replace") if isinstance(e.stdout, bytes) else (e.stdout or "")
    except OSError as e:
        return str(e)


def have(n): return shutil.which(n.split()[0]) is not None


BUILTIN = {"exec", "command", "time"}  # bash builtins and keywords: real through bash -c
SAFE = {"ionice", "chrt", "taskset", "flock", "unbuffer", "script", "/usr/bin/script",  # never watch (it loops), sudo, doas
        "nohup", "nice", "timeout", "gtimeout", "xargs", "gxargs", "stdbuf", "gstdbuf", "setsid", "caffeinate", "env",
        "genv", "gnice", "gnohup", "gtime", "/usr/bin/time", "/usr/bin/env", "/usr/bin/nice", "/usr/bin/nohup",
        "/usr/bin/xargs", "/usr/bin/stdbuf", "/usr/bin/timeout", "/usr/bin/setsid", "/usr/bin/caffeinate"}  # never sudo, doas


TOOLS = set(REF) | {w for r in REF.values() for n in r.names for w in n.split()} | {"busybox"}


def realable(words):  # every tool name in the prefix is safe to run (nohup sudo …, nice watch …: never; review of #170)
    tools = [w for w in words if w in TOOLS]
    return tools[0] == words[0] and all(w in BUILTIN or (w in SAFE and have(w)) for w in tools)


results, fails, oracles = [], [], {"real": 0, "reference": 0}


def check(label, oracle, wrapped, want_cmd):
    got, want = guard(wrapped), guard(want_cmd)
    oracles[oracle] += 1
    results.append(got == want)
    if got != want:
        fails.append("FAIL [%s, %s] %s\n      bare: %s\n      got:  %s\n      want: %s" % (label, oracle, wrapped, want_cmd, got, want))


jobs = []  # (label, oracle words or None, ref-runs, wrapped command, bare command) for one pool of real runs


def add_wrapped(label, prefix, ok, key=None):  # key: the prefix whose real run decides (None: the reference)
    pre = " ".join(q(w) for w in prefix)
    real = None
    if key and realable(key) and realable(prefix):
        real = ("bash", " ".join(q(w) for w in key + MARK)) if key[0] in BUILTIN else ("argv", tuple(key + MARK))
    jobs.append((label + " E", real, ok, pre + " " + " ".join(map(q, E)), " ".join(map(q, E))))
    jobs.append((label + " M", real, ok, pre + " " + " ".join(map(q, M)) + M_TAIL, " ".join(map(q, M)) + M_TAIL))


G = tables()
known = set(G["WRAP"]) | set(G.get("STRING", ())) | {"env", "nohup"} | set(G["GNU"].values())
missing = sorted(n for n in known | set(G["GNU"]) if n not in REF and G["GNU"].get(n) not in REF)
for n in missing:
    results.append(False); fails.append("FAIL [coverage] no reference for %s: add a Ref to bin/guard-differential.py" % n)

for name, r in sorted(REF.items()):
    for lab, prefix, ok, key in wrapper_cases(r, G):
        add_wrapped("%s %s" % (name, lab), prefix, ok, key)
    # cwd and assignment probes: what real bash does with `W cd SUB` / `W GDIFF_S=DIR`, the guard must follow
    for lab, prefix in [("cd", [r.name] + r.pos), ("cd opt", [r.name] + base(r) + r.pos)] + \
            [("cd name " + n, n.split() + r.pos) for n in r.names]:
        pre = " ".join(map(q, prefix))
        jobs.append(("%s %s probe" % (name, lab), ("cd-probe", pre, prefix), True, None, None))
    # options that move the call (env -C, sudo -D): a relative body file resolves in DIR
    for o in r.dirs:
        for lab, f in word_forms(r, o):
            f = [w.replace("/tmp", SUB) for w in f]
            wrapped = " ".join(map(q, [r.name] + f + ["gh", "issue", "edit", "1", "--body-file", "rel.md"]))
            jobs.append(("%s %s dir" % (name, lab), None, True, wrapped, "cd %s; gh issue edit 1 --body-file rel.md" % q(SUB)))

# wrapper pairs: every wrapper inside every other one, base forms
for a in sorted(REF.values(), key=lambda r: r.name):
    for b in sorted(REF.values(), key=lambda r: r.name):
        add_wrapped("pair %s %s" % (a.name, b.name), [a.name] + base(a) + a.pos + [b.name] + base(b) + b.pos, True)


# Shells. letters: the option letters of the man page; vals: letters that take the next word (sample value); cmd: the
# options whose value (or the words after which) is the script; real: run the shell itself where installed.
class Sh:
    def __init__(self, name, letters, vals=None, longs=(), cmd=("-c",), real=True, join=False, ci=False, extra=()):
        self.name, self.letters, self.vals, self.longs, self.cmd = name, letters, vals or {}, longs, cmd
        self.real, self.join, self.ci, self.extra = real, join, ci, extra  # join: the words after the command option are one script (pwsh)


BASHL = "abefhkmnptuvxBCEHPTilrsD"
BASH_LONG = ("--norc", "--noprofile", "--login", "--posix", "--verbose", "--restricted", "--noediting", "--debugger",
             "--rcfile " + os.path.join(T, "rc"), "--init-file " + os.path.join(T, "rc"))
SH = {
    "bash": Sh("bash", BASHL, {"o": "errexit", "O": "extglob"}, BASH_LONG),
    "rbash": Sh("rbash", BASHL, {"o": "errexit", "O": "extglob"}, BASH_LONG),
    "sh": Sh("sh", BASHL, {"o": "errexit", "O": "extglob"}, BASH_LONG),
    "dash": Sh("dash", "aCefnuvxIimqVEbpls", {"o": "errexit"}),
    "zsh": Sh("zsh", "0123456789abcdefghiklmnprstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ", {"o": "errexit"},
              ("--emacs", "--vi", "--errexit", "--no-rcs", "--xtrace")),
    "ksh": Sh("ksh", "abefhkmnprsuvxBCEGHilT", {"o": "errexit"}),
    "csh": Sh("csh", "efimnstvVxXbdDFlq"),
    "tcsh": Sh("tcsh", "efimnstvVxXbdDFlq"),
    "fish": Sh("fish", "ilnNP", {"d": "all", "o": os.path.join(T, "dbg"), "p": os.path.join(T, "prof"), "f": "all"},
               ("--no-config", "--private", "--login", "--interactive"), cmd=("-c", "--command", "-C", "--init-command"),
               real=False),
}
PWSH_FLAGS = ("-Interactive", "-MTA", "-NoExit", "-NoLogo", "-NonInteractive", "-NoProfile", "-NoProfileLoadTime",
              "-STA", "-i", "-noe", "-nol", "-noni", "-nop", "-sshs", "-SSHServerMode")
PWSH_VALS = (("-ConfigurationName", "x"), ("-config", "x"), ("-ConfigurationFile", "x.pssc"), ("-CustomPipeName", "p"),
             ("-ExecutionPolicy", "Bypass"), ("-ex", "Bypass"), ("-ep", "Bypass"), ("-InputFormat", "Text"),
             ("-inp", "Text"), ("-if", "Text"), ("-OutputFormat", "Text"), ("-o", "Text"), ("-of", "Text"),
             ("-SettingsFile", "s.json"), ("-settings", "s.json"), ("-WindowStyle", "Hidden"), ("-w", "Hidden"),
             ("-WorkingDirectory", "/tmp"), ("-wd", "/tmp"))
PWSH_CMD = ("-c", "-Command", "-command", "-COMMAND", "-co", "-com", "-Comm", "-CommandWithArgs", "-cwa",
            "-EncodedCommand", "-e", "-ec", "-enc", "-encodedcommand")


def b64(s): return base64.b64encode(s.encode("utf-16-le")).decode()


def script_word(sh, opt, script):  # the word a command option takes: pwsh -EncodedCommand takes base64 of UTF-16LE
    pw = sh in ("pwsh", "powershell") and re.fullmatch(r"-e(c|nc|ncodedcommand)?", opt, re.I)
    return b64(script) if pw else script


def add_shell(label, words, ok, sh_real):  # words: the shell call with S where the script goes
    def build(script):
        return [script_word(words[0], words[k - 1], script) if w == "S" else w[:-1] + script if w.endswith("=S") else w
                for k, w in enumerate(words)]
    real = ("argv", tuple(build(" ".join(MARK)))) if sh_real else None
    jobs.append((label + " E", real, ok, " ".join(map(q, build(" ".join(map(q, E))))),
                 " ".join(map(q, E))))
    jobs.append((label + " M", real, ok,
                 " ".join(map(q, build(" ".join(map(q, M)) + M_TAIL))), " ".join(map(q, M)) + M_TAIL))


missing_sh = sorted(n for n in set(G["SHELLS"]) | set(G["LOOSE"]) if n not in SH and n not in ("pwsh", "powershell"))
loose_generic = [n for n in missing_sh if n in G["LOOSE"]]  # other loose shells: the ksh letters, reference only
for n in sorted(set(missing_sh) - set(loose_generic)):
    results.append(False); fails.append("FAIL [coverage] no reference for shell %s: add an Sh to bin/guard-differential.py" % n)
for n in loose_generic:
    SH[n] = Sh(n, SH["ksh"].letters, SH["ksh"].vals, real=False)

for name, s in sorted(SH.items()):
    real = s.real and have(name)
    for c in s.cmd:
        add_shell("%s %s" % (name, c), [name, c, "S"], True, real)
        if c == "-c":
            for w in ("--", "-"): add_shell("%s -c %s" % (name, w), [name, "-c", w, "S"], True, real)
    for L in s.longs:
        add_shell("%s %s -c" % (name, L), [name] + L.split() + ["-c", "S"], True, real)
    for x in s.letters + "".join(k for k in s.vals if k not in s.letters):
        v = [s.vals[x]] if x in s.vals else []
        for sign in "-+":
            # a letter documented for this shell runs the script by reference; the real shell decides where installed.
            # zsh: -b ends the options after its word, -o takes the rest of its bundle as the option name (zsh 5.9)
            ends, eats = name == "zsh" and x == "b", name == "zsh" and x in s.vals
            add_shell("%s %s%s before -c" % (name, sign, x), [name, sign + x] + v + ["-c", "S"], not ends, real)
            add_shell("%s -c %s%s" % (name, sign, x), [name, "-c", sign + x] + v + ["S"], True, real)
            # -bc: the c in the same word still counts (zsh 5.9 runs `zsh -bc S`; review of #170)
            add_shell("%s %s%sc" % (name, sign, x), [name, sign + x + "c"] + v + ["S"], not eats, real)
            add_shell("%s %sc%s" % (name, sign, x), [name, sign + "c" + x] + v + ["S"], True, real)

for name in ("pwsh", "powershell"):
    real = have(name)
    for c in PWSH_CMD:
        add_shell("%s %s" % (name, c), [name, c, "S"], True, real)
        for f in PWSH_FLAGS:
            add_shell("%s %s %s" % (name, f, c), [name, f, c, "S"], True, real)
        for o, v in PWSH_VALS:
            add_shell("%s %s %s %s" % (name, o, v, c), [name, o, v, c, "S"], True, real)
            add_shell("%s -NoProfile %s %s %s" % (name, o, v, c), [name, "-NoProfile", o, v, c, "S"], True, real)
    # the words after -Command / -c are joined into one script: split, unquoted words
    for c in ("-c", "-Command", "-NonInteractive -c", "-ExecutionPolicy Bypass -Command"):
        jobs.append(("%s %s split E" % (name, c), None, True, " ".join([name, c] + list(map(q, E))), " ".join(map(q, E))))
        jobs.append(("%s %s split M" % (name, c), None, True, " ".join([name, c] + list(map(q, M))) + " '&&' echo x",
                     " ".join(map(q, M)) + M_TAIL))
    # -WorkingDirectory moves the script: a relative body file resolves in DIR, after any other parameter too (review of #170)
    for o in ("-WorkingDirectory", "-wd", "-workingdir"):
        for before in [[]] + [[f] for f in PWSH_FLAGS] + [[v, x] for v, x in PWSH_VALS if not v.startswith(("-wd", "-Working"))]:
            for c in ("-c", "-Command", "-EncodedCommand"):
                sc = "gh issue edit 1 --body-file rel.md"
                jobs.append(("%s %s %s dir %s" % (name, " ".join(before), o, c), None, True,
                             " ".join([name] + list(map(q, before)) + [o, q(SUB), c, q(script_word(name, c, sc))]),
                             "cd %s; %s" % (q(SUB), sc)))


# tools that hand a string to a shell (#166): flock FILE -c, script -c, watch; the real tool decides where installed and safe
L = os.path.join(T, "lock")
for words in (["flock", L, "-c", "S"], ["flock", "-w", "5", L, "-c", "S"], ["flock", L, "--command", "S"], ["flock", "-c", "S", L],
              ["busybox", "flock", L, "-c", "S"], ["script", "-c", "S", "/dev/null"], ["script", "-qc", "S", "/dev/null"],
              ["script", "-q", "-c", "S"], ["script", "--command", "S", "/dev/null"], ["script", "--command=S", "/dev/null"],
              ["script", "--com=S"], ["script", "-t", "-c", "S", "/dev/null"], ["watch", "S"], ["watch", "-n", "5", "S"],
              ["watch", "-x", "S"], ["watch", "-d", "-n", "1", "S"], ["watch", "--differences=permanent", "S"],
              ["busybox", "watch", "S"]):
    add_shell(" ".join(words), words, True, words[0] in SAFE and have(words[0]))
# util-linux script forms that BSD script refuses: judged by the reference on every machine (review of #170)
for words in (["script", "-t", "-c", "S", "/dev/null"], ["script", "/dev/null", "-qc", "S"], ["script", "/dev/null", "-q", "-c", "S"],
              ["script", "/dev/null", "--quiet", "--command", "S"], ["script", "-q", "/dev/null", "-c", "S"],
              ["script", "-a", "-f", "/dev/null", "--command=S"]):
    add_shell(" ".join(words) + " (util-linux)", words, True, False)


def real_run(oracle):  # does the real tool run the marker
    kind, x = oracle
    if kind == "bash": return "RA:N" in run(x)
    return "RA:N" in run(None, list(x))  # a shell or a wrapper run directly, no bash in between


def cd_probe(job):  # (moved, assigned) as real bash shows them; None where the tool is not run for real
    _, (_, pre, prefix), _, _, _ = job
    if not realable(prefix): return None
    out = run(pre + " cd sub 2>/dev/null; echo P=$PWD")
    m = re.search(r"^P=(.*)$", out, re.M)
    moved = m and m.group(1) == SUB
    out = run(pre + " GDIFF_S=/x 2>/dev/null; echo S=${GDIFF_S-unset}")
    m2 = re.search(r"^S=(.*)$", out, re.M)
    assigned = m2 and m2.group(1) != "unset"
    return moved, assigned


probes = [j for j in jobs if j[1] and j[1][0] == "cd-probe"]
unique = sorted({j[1] for j in jobs if j[1] and j[1][0] != "cd-probe"}, key=repr)  # E and M share a real run
with concurrent.futures.ThreadPoolExecutor(8) as pool:
    real = dict(zip(unique, pool.map(real_run, unique)))
    probed = dict(zip(map(id, probes), pool.map(cd_probe, probes)))
verdicts = [probed[id(j)] if j[1] and j[1][0] == "cd-probe" else (real[j[1]] if j[1] else j[2]) for j in jobs]

for job, v in zip(jobs, verdicts):
    label, oracle, ok, wrapped, bare = job
    if oracle and oracle[0] == "cd-probe":
        pre, prefix = oracle[1], oracle[2]
        r = REF[prefix[0]] if prefix[0] in REF else None
        child = not (prefix[0] in BUILTIN or (r and r.current and not CHILD_ALIAS(prefix[0])))
        moved, assigned = v if v else (not child, False)  # reference: a child moves no cwd and sets no variable
        rel = "gh issue edit 1 --body-file rel.md"
        if moved is not None:
            check(label + " cd", "real" if v else "reference", "%s cd %s; %s" % (pre, q(SUB), rel),
                  ("cd %s; " % q(SUB) if moved else "true; ") + rel)
        sv = "gh issue edit 1 --body-file $GDIFF_S/empty.md"
        if assigned is not None:
            check(label + " assign", "real" if v else "reference", "%s GDIFF_S=%s; %s" % (pre, q(T), sv),
                  ("GDIFF_S=%s; " % q(T) if assigned else "true; ") + sv)
        continue
    if v: check(label, "real" if oracle else "reference", wrapped, bare)

shutil.rmtree(T, ignore_errors=True)
show = int(os.environ.get("GDIFF_SHOW", "60"))
for f in fails[:show]: print(f)
if len(fails) > show: print("... and %d more FAIL lines (GDIFF_SHOW=<n> shows more)" % (len(fails) - show))
print("guard-differential: %d/%d passed (%d judged by a real run, %d by the reference)" % (
    sum(results), len(results), oracles["real"], oracles["reference"]))
sys.exit(1 if fails else 0)
