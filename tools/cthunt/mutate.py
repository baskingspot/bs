#!/usr/bin/env python3
"""Mutation hunter for Sema (see README.md).

Changes a few tokens of a program that compiles (upstream's test/behavior,
the cases of test/programs/corpus) or that is refused on purpose (upstream's
test/cases/compile_errors), and compares what upstream zig 0.17.1 and bs
make of the result: the place and text of every compile error, or, with
--run, which tests of the program fail and what it prints. Each difference
is reduced to the mutations it needs.

    python3 tools/cthunt/mutate.py --hours 1
    python3 tools/cthunt/mutate.py --run --only behavior/union
    python3 tools/cthunt/mutate.py --one 1234  # one seed, with its outcomes
"""

import argparse
import concurrent.futures as cf
import difflib
import glob
import os
import random
import re
import shutil
import subprocess
import sys
import tempfile
import time

TOOL_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_DIR = os.path.dirname(os.path.dirname(TOOL_DIR))
FOUND = os.path.join(TOOL_DIR, ".work", "mutants")
UPSTREAM_TEST = os.path.join(REPO_DIR, "upstream", "test")

TOKEN = re.compile(
    r"""(?P<skip>\s+|//[^\n]*|\\\\[^\n]*)
      |(?P<str>"(?:\\.|[^"\\\n])*")
      |(?P<char>'(?:\\.[^']*|[^'\\\n]+)')
      |(?P<builtin>@[A-Za-z_][A-Za-z0-9_]*)
      |(?P<quoted>@"(?:\\.|[^"\\\n])*")
      |(?P<num>[0-9](?:[eEpP][+-]|\.(?=[0-9])|[A-Za-z0-9_])*)
      |(?P<id>[A-Za-z_][A-Za-z0-9_]*)
      |(?P<op><<\|=|<<=|<<\||>>=|\+%=|-%=|\*%=|\+\|=|-\|=|\*\|=|\.\.\.|\.\*|\.\?|\.\.|\+%|-%|\*%|\+\||-\||\*\||\+\+|\*\*
          |\|\||<<|>>|==|!=|<=|>=|=>|\+=|-=|\*=|/=|%=|&=|\|=|\^=|.)
    """,
    re.VERBOSE | re.DOTALL,
)

TYPES = [
    *("u8", "i8", "u16", "i16", "u32", "i32", "u64", "i64", "usize", "isize", "u1", "u0", "i0", "u7", "u128", "i128"),
    *("f16", "f32", "f64", "f80", "f128", "bool", "void", "type", "anyerror", "noreturn", "comptime_int"),
    *("comptime_float", "anyopaque", "c_int", "?u8", "?*u8", "*u8", "*const u8", "[]u8", "[]const u8", "[*]u8"),
    *("[:0]const u8", "[*c]u8", "[2]u8", "[2:0]u8", "@Vector(4, u8)", "anyerror!u8", "enum { a, b }", "struct { u8 }"),
    *("union(enum) { a: u8, b }", "packed struct { a: u4, b: u4 }", "extern struct { a: u8 }", "@TypeOf(.a)"),
    *("@TypeOf(null)", "@TypeOf(undefined)", "fn () void", "*const fn () void", "struct {}", "error{A}"),
]
TYPE_ID = re.compile(r"^([ui][0-9]+|f(16|32|64|80|128)|usize|isize|bool|void|type|anyerror|comptime_int|c_u?int)$")
VALUES = [
    *("0", "1", "2", "-1", "255", "256", "65536", "0xffff_ffff", "1 << 64", "1.5", "0.0", "1e40", "'a'", '"ab"'),
    *("true", "false", "null", "undefined", "{}", ".{}", ".{1}", ".a", ".{ .a = 1 }", "error.A", "u8", "&.{}"),
    *("&[_]u8{1, 2}", "@as(u8, 3)", "@as(i8, -3)", "@as(?u8, 3)", "@as(anyerror!u8, 3)", "@as(f32, 2)"),
    *("@as([]const u8, &.{ 1, 2 })", "[2]u8{ 1, 2 }", "@as(@Vector(2, u8), .{ 1, 2 })", "unreachable", "opaque {}"),
]
OPS = [
    ["+", "-", "*", "/", "%", "+%", "-%", "*%", "+|", "-|", "*|", "++", "**", "&", "|", "^", "<<", ">>", "<<|"],
    ["==", "!=", "<", ">", "<=", ">="],
    ["and", "or", "orelse", "catch"],
    ["+=", "-=", "*=", "/=", "%=", "+%=", "-%=", "*%=", "+|=", "-|=", "*|=", "&=", "|=", "^=", "<<=", ">>=", "="],
    [".*", ".?", ".ptr", ".len", "[0]", "[0..]", "[0..1]", "[1..2 :0]", ".*.*", ".a", '.@"0"', "()", ""],
    ["..", "..."],
    ["const", "var", ""],
    ["extern", "packed", ""],
    ["comptime", "inline", "noinline", ""],
    ["try", "&", "*", "-", "!", "~", "-%", ""],
    ["struct", "union", "enum", "union(enum)", "opaque"],
    ["volatile", "const", "allowzero", ""],
    ["break", "continue", "return"],
    ["defer", "errdefer", ""],
]
CLASS_OF = {}
for _c in OPS:
    for _o in _c:
        if _o:
            CLASS_OF.setdefault(_o, []).append(_c)
# Builtins that take as many operands of the same sort.
BUILTINS = [
    ["@intCast", "@truncate", "@ptrCast", "@alignCast", "@constCast", "@volatileCast", "@bitCast", "@floatCast"]
    + ["@enumFromInt", "@floatFromInt", "@intFromFloat", "@errorCast", "@ptrFromInt", "@splat", "@addrSpaceCast"],
    ["@intFromEnum", "@intFromBool", "@intFromPtr", "@intFromError", "@tagName", "@errorName", "@abs", "@sqrt", "@clz"]
    + ["@ctz", "@popCount", "@byteSwap", "@bitReverse", "@floor", "@ceil", "@round", "@trunc", "@exp", "@log2"],
    ["@sizeOf", "@alignOf", "@bitSizeOf", "@typeName", "@typeInfo", "@TypeOf"],
    ["@divExact", "@divFloor", "@divTrunc", "@rem", "@mod", "@min", "@max", "@shlExact", "@shrExact"],
    ["@addWithOverflow", "@subWithOverflow", "@mulWithOverflow", "@shlWithOverflow"],
    ["@field", "@hasDecl", "@hasField", "@offsetOf", "@bitOffsetOf"],
    ["@memcpy", "@memmove", "@memset"],
]


def tokens(src):
    """(kind, start, end) of every token that is not space or a comment."""
    return [(m.lastgroup, m.start(), m.end()) for m in TOKEN.finditer(src) if m.lastgroup != "skip"]


class Mutator:
    def __init__(self, r, src):
        self.r, self.src = r, src
        self.toks = tokens(src)
        self.ids = [src[a:b] for k, a, b in self.toks if k == "id"]

    def text(self, i):
        return self.src[self.toks[i][1] : self.toks[i][2]]

    def group_end(self, i):
        """The index of the token that closes the bracket token i opens."""
        pairs = {"(": ")", "[": "]", "{": "}"}
        depth = 0
        for j in range(i, min(len(self.toks), i + 200)):
            t = self.text(j)
            if t in pairs:
                depth += 1
            elif t in ")]}":
                depth -= 1
                if depth == 0:
                    return j
        return None

    def one(self):
        """One edit, as (start, end, new text), or None."""
        r = self.r
        i = r.randrange(len(self.toks))
        kind, a, b = self.toks[i]
        t = self.text(i)
        prev = self.text(i - 1) if i else ""
        nxt = self.text(i + 1) if i + 1 < len(self.toks) else ""
        if kind == "num":
            if r.random() < 0.6 and t.isdigit() and len(t) < 30:
                return a, b, str(max(0, int(t) + r.choice([-1, 1, 1, 2, 7])))
            return a, b, r.choice(VALUES)
        if kind == "char":
            return a, b, r.choice(VALUES)
        if kind == "str":
            if r.random() < 0.5 and len(t) > 3:
                return a, b, t[:-2] + '"'
            return a, b, r.choice(VALUES)
        if kind == "builtin":
            for c in BUILTINS:
                if t in c:
                    return a, b, r.choice(c)
            return None
        if kind == "id":
            if t in ("test", "expect", "std", "import", "builtin", "fn", "pub", "skip", "error"):
                return None
            if TYPE_ID.match(t):
                near = r.random()
                if near < 0.3:
                    return a, b, r.choice(["?", "*", "*const ", "[]const ", "[2]", "anyerror!", "[*]", "[*c]"]) + t
                return a, b, r.choice(TYPES)
            if t in CLASS_OF:
                new = r.choice(r.choice(CLASS_OF[t]))
                return a, b, new
            if t in ("true", "false", "null", "undefined"):
                return a, b, r.choice(VALUES)
            p = r.random()
            if p < 0.25:
                # Another name, from close by.
                near = [
                    self.text(j) for j in range(max(0, i - 60), min(len(self.toks), i + 60)) if self.toks[j][0] == "id"
                ]
                return a, b, r.choice(near)
            if p < 0.4 and prev not in (".", "const", "var", "|") and nxt not in (":",):
                return a, b, r.choice(["&", "-", "!", "comptime ", "try ", "inline "]) + t
            if p < 0.6 and nxt not in (":",):
                return (
                    a,
                    b,
                    t + r.choice([".*", ".?", ".len", "[0]", "[0..1]", " + 1", " orelse 0", " catch 0", ".ptr"]),
                )
            if p < 0.7 and prev not in ("const", "var", ".", "|"):
                return a, b, r.choice(VALUES)
            return None
        # Operators and punctuation.
        if t in CLASS_OF and r.random() < 0.7:
            return a, b, r.choice(r.choice(CLASS_OF[t]))
        if t in "([" and prev != "import":
            j = self.group_end(i)
            if j is not None and j > i + 1:
                # Swap or drop two operands of the list.
                parts, depth, start = [], 0, self.toks[i][2]
                for k in range(i + 1, j):
                    u = self.text(k)
                    depth += (u in "([{") - (u in ")]}")
                    if u == "," and depth == 0:
                        parts.append((start, self.toks[k][1]))
                        start = self.toks[k][2]
                parts.append((start, self.toks[j][1]))
                p = r.random()
                k = r.randrange(len(parts))
                if p < 0.4 and len(parts) > 1:
                    k = r.randrange(len(parts) - 1)
                    (s0, e0), (s1, e1) = parts[k], parts[k + 1]
                    return s0, e1, self.src[s1:e1] + ", " + self.src[s0:e0]
                if p < 0.6:
                    return parts[k][0], parts[k][1], r.choice(VALUES)
                if p < 0.75 and len(parts) > 1:
                    end = parts[k + 1][0] if k + 1 < len(parts) else parts[k][1]
                    return parts[k][0], end, ""
                return None
        if t == ";" and r.random() < 0.5:
            # Drop or repeat the statement that ends here.
            j = i - 1
            while j > 0 and self.text(j) not in ";{}":
                j -= 1
            s = self.toks[j][2]
            return (s, b, "") if r.random() < 0.5 else (b, b, self.src[s:b])
        return None


def apply(src, edits):
    for a, b, new in sorted(edits, reverse=True):
        src = src[:a] + new + src[b:]
    return src


class Tools:
    def __init__(self, bs, run):
        self.bs = os.path.abspath(bs or os.path.join(REPO_DIR, "zig-out", "bin", "bs"))
        self.zig = shutil.which("zig")
        self.run = run


def limited(argv, cwd, timeout, env=None):
    try:
        p = subprocess.run(
            ["prlimit", "--as=6000000000", *argv],
            check=False,
            capture_output=True,
            text=True,
            errors="replace",
            timeout=timeout,
            cwd=cwd,
            env=env,
            stdin=subprocess.DEVNULL,
        )
        return p.returncode, p.stdout + p.stderr
    except subprocess.TimeoutExpired:
        return None, "timeout"


ERR = re.compile(r"^(\S+?:\d+:\d+): error(?:\[[^\]]*\])?: (.*)$")


# Names that number their type or function by its ZIR instruction, which the
# compilers count differently, and an inferred error set's.
NUMBERED = re.compile(r"__([a-z]+)_[0-9]+(?:_[0-9]+)?")
INFERRED = re.compile(
    r"@typeInfo\(@typeInfo\(@TypeOf\([^()]*(?:\([^()]*\))?[^()]*\)\)\.@\"fn\"\.return_type\.\?\)\.error_union\.error_set"
)


def errors_of(text):
    """{(place, message)} of the errors."""
    out = set()
    for line in text.splitlines():
        if m := ERR.match(line):
            message = INFERRED.sub("(inferred error set)", NUMBERED.sub(r"__\1_N", m.group(2)))
            out.add((re.sub(r"^/.*/lib/std/", "std/", m.group(1)), message))
    return out


def crashed(rc, text):
    return rc is None or rc < 0 or rc > 128 or "panic:" in text or "bs bug" in text or "Segmentation fault" in text


# What a test program prints that differs between compilers: addresses,
# and the traces below a panic.
def output_of(text):
    keep = []
    for line in text.splitlines():
        if re.match(r"^\d+/\d+ .*\.\.\.", line) or re.match(r"^\d+ (passed|failed)", line) or "panic: " in line:
            keep.append(re.sub(r"0x[0-9a-f]+|thread \d+|@[0-9a-f]+", "N", line))
    return keep


def outcome(tools, which, src, d, emit):
    """("crash", text), ("errors", set), or ("ok", what the tests printed)."""
    path = os.path.join(d, "m.zig")
    with open(path, "w") as f:
        f.write(src)
    exe = os.path.join(d, which)
    argv = [getattr(tools, which), "test", "m.zig", "-target", "x86_64-linux"]
    argv += [f"-femit-bin={exe}", "--test-no-exec"] if emit else ["-fno-emit-bin"]
    env = dict(os.environ)
    if which == "zig":
        argv += ["--cache-dir", os.path.join(d, "zc")]
    else:
        env["BS_CACHE"] = "off"
    rc, text = limited(argv, d, 60, env)
    if crashed(rc, text):
        return "crash", text[-3000:]
    errs = errors_of(text)
    if errs or rc != 0:
        return "errors", errs or {("", text[-300:])}
    if not emit:
        return "ok", []
    rc, text = limited([exe], d, 10)
    return "ok", ["timeout"] if rc is None else [*output_of(text), f"exit {rc}"]


def load_seeds(only):
    """name -> text of the programs to change."""
    out = {}
    for sub in ("behavior", "cases/compile_errors"):
        for p in sorted(glob.glob(os.path.join(UPSTREAM_TEST, sub, "*.zig"))):
            name = os.path.relpath(p, UPSTREAM_TEST)
            text = open(p, errors="replace").read()
            # Those that import a file next to them stay out, and those for
            # another target.
            if re.search(r'@import\("[^"]*\.zon?|@import\("[^"]*\.zig|@embedFile', text):
                continue
            if sub != "behavior" and re.search(r"^// (target|backend)=", text, re.MULTILINE):
                continue
            out[name] = text
    for p in sorted(glob.glob(os.path.join(REPO_DIR, "test", "programs", "corpus", "*.zig"))):
        cases = re.split(r"^(?=pub const case_)", open(p).read(), flags=re.MULTILINE)
        prologue = cases.pop(0)
        for i in range(0, len(cases), 12):
            part = cases[i : i + 12]
            names = [re.match(r"pub const (case_\w+)", c).group(1) for c in part]
            tests = "".join(
                f'test "{n}" {{\n    try @import("std").testing.expectEqual({n}[1], {n}[0]());\n}}\n' for n in names
            )
            out[f"corpus/{names[0]}"] = prologue + "".join(part) + tests
    return {k: v for k, v in out.items() if only is None or only in k}


def ast_ok(tools, src, d):
    path = os.path.join(d, "a.zig")
    with open(path, "w") as f:
        f.write(src)
    rc, _ = limited([tools.zig, "ast-check", path], d, 20)
    return rc == 0


def signature(z, b):
    if z[0] == "crash" or b[0] == "crash":
        lines = [x for x in b[1].splitlines() if "panic:" in x or "bug" in x] if b[0] == "crash" else []
        return f"{b[0]}: " + (lines[0] if lines else (b[1][-80:] if b[0] == "crash" else ""))
    if z[0] == "errors" or b[0] == "errors":
        zs = z[1] if z[0] == "errors" else set()
        bs = b[1] if b[0] == "errors" else set()

        def line_of(p):
            return p.rsplit(":", 1)[0]

        zl, bl = {line_of(p) for p, _ in zs}, {line_of(p) for p, _ in bs}
        miss = sorted(m for p, m in zs if line_of(p) not in bl)
        extra = sorted(m for p, m in bs if line_of(p) not in zl)
        norm = lambda m: re.sub(r"'[^']*'|\d+", "_", m)[:100]
        if miss or extra:
            return (
                "misses: "
                + "; ".join(sorted({norm(m) for m in miss}))
                + " | extra: "
                + "; ".join(sorted({norm(m) for m in extra}))
            )
        zm, bm = {m for _, m in zs}, {m for _, m in bs}
        if zm == bm:
            return "column: " + " / ".join(sorted({norm(m) for _, m in zs ^ bs}))
        return "text: " + " / ".join(norm(m) for m in sorted(zm ^ bm))
    return "output"


def differ(z, b):
    """Whether bs's outcome is a finding. Upstream's own crashes are not."""
    return z[0] != "crash" and (z[0] != b[0] or z[1] != b[1])


def check(seed, tools, seeds, n_edits):
    r = random.Random(seed)
    name = r.choice(list(seeds))
    base = seeds[name]
    d = tempfile.mkdtemp(prefix="mut-")
    try:
        m = Mutator(r, base)
        edits = []
        want = max(1, min(n_edits, len(m.toks) // 40))
        for _ in range(want * 12):
            if len(edits) >= want:
                break
            e = m.one()
            if e is None or base[e[0] : e[1]] == e[2] or any(e[0] <= b and a <= e[1] for a, b, _ in edits):
                continue
            if ast_ok(tools, apply(base, [*edits, e]), d):
                edits.append(e)
        if not edits:
            return None
        emit = tools.run

        def both(es):
            src = apply(base, es)
            z = outcome(tools, "zig", src, d, emit)
            return (z, None) if z[0] == "crash" else (z, outcome(tools, "bs", src, d, emit))

        z, b = both(edits)
        if b is None:
            return ("upstream-crash", name, "", "")
        if not differ(z, b):
            return (z[0], name, "", "")
        # Each mutation alone, else all of them.
        found = []
        for e in edits if len(edits) > 1 else []:
            z1, b1 = both([e])
            if b1 is not None and differ(z1, b1):
                found.append(([e], z1, b1))
        out = []
        for es, z1, b1 in found or [(edits, z, b)]:
            src = apply(base, es)
            diff = "".join(
                x + "\n"
                for x in difflib.unified_diff(base.splitlines(), src.splitlines(), name, "mutant", n=2, lineterm="")
            )
            text = f"{diff}\nzig: {z1[0]}\n{show(z1, b1)}\nbs: {b1[0]}\n{show(b1, z1)}\n"
            out.append((signature(z1, b1), text, src))
        return ("finding", name, out, "")
    finally:
        shutil.rmtree(d, ignore_errors=True)


def show(x, other):
    if x[0] == "errors":
        o = other[1] if other[0] == "errors" else set()
        return "\n".join(f"  {p}: {m}" for p, m in sorted(x[1] - o))
    if x[0] == "crash":
        return "\n".join("  " + s for s in x[1].splitlines()[-25:])
    return "\n".join(f"  {s}" for s in x[1] if not isinstance(other[1], list) or s not in other[1])


STATE = {}


def init_worker(tools, only):
    STATE["tools"], STATE["seeds"] = tools, load_seeds(only)


def job(seed, n_edits):
    return seed, check(seed, STATE["tools"], STATE["seeds"], n_edits)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--bs", help="bs binary (default zig-out/bin/bs)")
    ap.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 2) - 1))
    ap.add_argument("--seed", type=int, default=random.randrange(1 << 40), help="first seed (default: random)")
    ap.add_argument("--count", type=int, help="stop after this many programs")
    ap.add_argument("--hours", type=float, help="stop after this long")
    ap.add_argument("--only", help="change only the programs whose name contains this")
    ap.add_argument("--edits", type=int, default=6, help="mutations of one program")
    ap.add_argument("--run", action="store_true", help="also run the tests of the programs both accept")
    ap.add_argument("--one", type=int, help="check one seed and print its findings")
    args = ap.parse_args()
    tools = Tools(args.bs, args.run)
    if args.one is not None:
        res = check(args.one, tools, load_seeds(args.only), args.edits)
        print(res[:2] if res else res)
        for sig, text, _ in res[2] if res and res[0] == "finding" else []:
            print(sig, text, sep="\n")
        return
    os.makedirs(FOUND, exist_ok=True)
    counts, sigs = {}, {}
    t0, seed = time.time(), args.seed
    print(f"first seed {seed}", flush=True)
    with cf.ProcessPoolExecutor(args.jobs, initializer=init_worker, initargs=(tools, args.only)) as pool:
        pending = set()
        while True:
            stop = (args.count is not None and seed - args.seed >= args.count) or (
                args.hours is not None and time.time() - t0 > args.hours * 3600
            )
            while not stop and len(pending) < args.jobs * 2:
                pending.add(pool.submit(job, seed, args.edits))
                seed += 1
            if not pending:
                break
            done, pending = cf.wait(pending, return_when=cf.FIRST_COMPLETED)
            for f in done:
                s, res = f.result()
                kind = res[0] if res else "no-mutation"
                counts[kind] = counts.get(kind, 0) + 1
                for i, (sig, text, src) in enumerate(res[2] if kind == "finding" else []):
                    sigs[sig] = sigs.get(sig, 0) + 1
                    if sigs[sig] > 1:
                        continue
                    base = os.path.join(FOUND, f"{s}-{i}")
                    with open(base + ".txt", "w") as out:
                        out.write(f"{sig}\n{res[1]}\n{text}")
                    with open(base + ".zig", "w") as out:
                        out.write(src)
                    print(f"{s}-{i} {sig}", flush=True)
    print(counts)
    for sig, n in sorted(sigs.items(), key=lambda x: -x[1]):
        print(n, sig)


if __name__ == "__main__":
    sys.exit(main())
