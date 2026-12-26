#!/usr/bin/env python3
"""Hunter for C ABI bugs in the code bs generates (see README.md).

python3 tools/abihunt/hunt.py                          # bs Debug, 5 programs
python3 tools/abihunt/hunt.py --cpu x86_64_v2 --cc var
python3 tools/abihunt/hunt.py --bs clang               # Clang against itself
python3 tools/abihunt/hunt.py --without vector --only 17 --seed 3 --count 1
"""

import argparse
import collections
import concurrent.futures as cf
import os
import random
import re
import subprocess
import sys

TOOL_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_DIR = os.path.dirname(os.path.dirname(TOOL_DIR))
WORK = os.path.join(TOOL_DIR, ".work")
RESULT = 50  # the seed of a result's value; an argument's is its number

FEATURES = ["vector", "wide", "union", "nested", "array", "f16", "i128", "f80", "f128", "aligned", "packed", "empty"]
CONVENTIONS = {
    # Name -> (C attribute, Zig calling convention).
    "c": ("", ""),
    "var": ("", ""),
    "win": ("__attribute__((ms_abi))", "callconv(.{ .x86_64_win = .{} })"),
}
SCALARS = {
    # C type -> Zig type.
    "signed char": "i8",
    "unsigned char": "u8",
    "short": "i16",
    "unsigned short": "u16",
    "int": "i32",
    "unsigned": "u32",
    "long long": "i64",
    "unsigned long long": "u64",
    "_Bool": "bool",
    "void *": "?*anyopaque",
    "float": "f32",
    "double": "f64",
    "_Float16": "f16",
    "__int128": "i128",
    "long double": "f80",
    "__float128": "f128",
}
C_OF = {zig: c for c, zig in SCALARS.items()} | {"u128": "unsigned __int128"}
SMALL = ["signed char", "unsigned char", "short", "unsigned short", "_Bool", "_Float16", "float"]

C_PRELUDE = """#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
#define I static inline __attribute__((always_inline))
typedef unsigned long long h64;
extern void rep(int sig, int arg, int dir);
I h64 hash(int k, int i) { return (h64)(k * 1000 + i + 1) * 0x9E3779B97F4A7C15ull; }
I unsigned __int128 wide(h64 h) { return (unsigned __int128)h << 64 | ~h; }
"""
C_MAIN = """void rep(int sig, int arg, int dir) { printf("%d %d %d\\n", sig, arg, dir); fflush(stdout); }
"""
C_ONE = """static void one(int i, void (*f)(void)) {
    if (!fork()) { f(); _exit(0); }
    int s = 0; wait(&s); if (s) rep(i, -2, 2);
}
"""
ZIG_PRELUDE = """fn hash(k: c_int, i: usize) u64 {
    return @as(u64, @intCast(k * 1000 + @as(c_int, @intCast(i)) + 1)) *% 0x9E3779B97F4A7C15;
}
fn mk(comptime T: type, k: c_int, i: usize) T {
    const h = hash(k, i);
    switch (@typeInfo(T)) {
        .int => |int| return if (int.bits == 128) @bitCast(@as(u128, h) << 64 | ~h) else @bitCast(@as(@Int(.unsigned, int.bits), @truncate(h))),
        .float => return @floatFromInt(@as(i32, @intCast(h >> 40 & 1023)) - 512),
        .bool => return h >> 40 & 1 != 0,
        .optional => return @ptrFromInt(@as(usize, @truncate(h | 1))),
        .vector => |v| {
            var r: [v.len]v.child = undefined;
            for (&r, 0..) |*p, n| p.* = mk(v.child, k, i + n);
            return r;
        },
        else => unreachable,
    }
}
fn eq(comptime T: type, v: T, k: c_int, i: usize) bool {
    if (@typeInfo(T) == .vector) return @reduce(.And, v == mk(T, k, i));
    return v == mk(T, k, i);
}
extern fn rep(c_int, c_int, c_int) void;
extern fn fork() c_int;
extern fn wait(*c_int) c_int;
extern fn _exit(c_int) noreturn;
fn one(i: c_int, f: *const fn () void) void {
    if (fork() == 0) { f(); _exit(0); }
    var s: c_int = 0;
    _ = wait(&s);
    if (s != 0) rep(i, -2, 2);
}
"""


class T:
    """A type: its names in C and in Zig, and the leaves that hold a value,
    each a path from the value and the C name of the leaf's type."""

    def __init__(self, c, zig, leaves=None, text=None):
        self.c, self.zig, self.text = c, zig, text or c
        self.name = re.sub(r"\W+", "_", c)
        self.leaves = leaves or [("", self)]


class Gen:
    def __init__(self, seed, target, without):
        self.rnd = random.Random(seed)
        self.on = {f: f not in without for f in FEATURES}
        self.scalars = [c for c in SCALARS if self.scalar_on(c, target)]
        self.c_decls, self.zig_decls, self.types = [], [], {}
        self.structs = [self.aggregate(2) for _ in range(40)]
        self.vectors = [self.vector(self.on["wide"]) for _ in range(20)] if self.on["vector"] else []

    def scalar_on(self, c, target):
        feature = {"_Float16": "f16", "__int128": "i128", "long double": "f80", "__float128": "f128"}.get(c)
        return feature is None or self.on[feature] and (feature in ("f16", "i128") or target.startswith("x86_64"))

    def scalar(self):
        c = self.rnd.choice(self.scalars if self.rnd.random() < 0.6 else [c for c in SMALL if c in self.scalars])
        return self.add(T(c, SCALARS[c]))

    def add(self, t):
        return self.types.setdefault(t.name, t)

    def vector(self, wide):
        rnd = self.rnd
        while True:
            elem = rnd.choice(["bool", "bool", "u8", "i16", "i32", "i64", "u128", "f32", "f64", "f16", "f80", "f128"])
            if C_OF[elem] not in self.scalars and elem != "u128" or elem == "u128" and not self.on["i128"]:
                continue
            if elem == "bool":
                n = rnd.choice([1, 2, 3, 4, 7, 8, 9, 16, 17, 32, 33, 64, 65, 100, 127, 128, 129, 256, 512])
                size = n / 8
            else:
                n = rnd.choice([1, 1, 2, 2, 3, 4, 4, 8, 16, 32, 64])
                size = n * (int(elem[1:]) // 8 if elem != "f80" else 16)
            if size <= (64 if wide else 16):
                break
        name = f"{elem}x{n}"
        if name not in self.types:
            self.c_decls.append(f"typedef {C_OF[elem]} {name} __attribute__((ext_vector_type({n})));")
        t = self.add(T(name, f"@Vector({n}, {elem})"))
        t.elem, t.len = elem, n
        return t

    def aggregate(self, depth):
        """A struct or union of 1 to 5 fields, small more often than not."""
        rnd, fields, leaves = self.rnd, [], []
        union = self.on["union"] and rnd.random() < 0.2
        packed = self.on["packed"] and rnd.random() < 0.06
        base = self.scalar() if rnd.random() < 0.4 else None
        for i in range(rnd.choice([1, 1, 2, 2, 2, 3, 3, 4, 5])):
            roll = rnd.random()
            if depth and self.on["nested"] and roll < 0.15:
                t = self.aggregate(depth - 1)
            else:
                t = base or self.scalar()
            n = rnd.choice([1, 2, 2, 3, 4]) if self.on["array"] and rnd.random() < 0.15 else None
            align = 1 if packed else 16 if self.on["aligned"] and rnd.random() < 0.02 else 0
            fields.append((f"f{i}", t, n, align))
        # A union's value is that of one member.
        for name, t, n, _ in [rnd.choice(fields)] if union else fields:
            for at in [f"[{j}]" for j in range(n)] if n else [""]:
                leaves += [(f".{name}{at}{path}", leaf) for path, leaf in t.leaves]
        if self.on["empty"] and rnd.random() < 0.1:
            # A member of no bytes, which still has a say in how some go.
            t = base or self.scalar()
            struct = T(f"struct {{ {t.c} a[0]; }}", f"extern struct {{ a: [0]{t.zig} }}")
            t, n = rnd.choice([(t, 0), (T("struct {}", "extern struct {}"), None), (struct, None)])
            fields.insert(rnd.randint(0, len(fields)), ("e", t, n, 1 if packed else 0))
        name, word = f"S{len(self.types)}", "union" if union else "struct"
        # An `f16` field is Clang's `__fp16`, which x86_64 passes otherwise
        # than a `_Float16`.
        c = " ".join(
            f"{'_Alignas(16) ' if a == 16 else ''}{t.c.replace('_Float16', '__fp16')} {f}{'' if n is None else f'[{n}]'};"
            for f, t, n, a in fields
        )
        text = " ".join(
            f"{t.text} {f}{'' if n is None else f'[{n}]'}{' align 16' if a == 16 else ''};" for f, t, n, a in fields
        )
        self.c_decls.append(f"typedef {word}{' __attribute__((packed))' if packed else ''} {{ {c} }} {name};")
        zig = ", ".join(
            f"{f}: {'' if n is None else f'[{n}]'}{t.zig}{f' align({a})' if a else ''}" for f, t, n, a in fields
        )
        self.zig_decls.append(f"const {name} = extern {word} {{ {zig} }};")
        return self.add(T(name, name, leaves, f"{'packed ' if packed else ''}{word} {{ {text} }}"))

    def value(self):
        rnd = self.rnd
        roll = rnd.random()
        if roll < 0.4 and self.vectors and rnd.random() < 0.5:
            return rnd.choice(self.vectors)
        return rnd.choice(self.structs) if roll < 0.5 else self.scalar()

    def signature(self, variadic):
        ret = None if self.rnd.random() < 0.15 else self.value()
        params = [self.value() for _ in range(self.rnd.choice([1, 2, 3, 4, 5, 6, 7, 8, 10, 12]))]
        if not variadic:
            return ret, params, len(params)
        fixed = self.rnd.randint(1, len(params))
        # C promotes a small scalar that has no parameter. Zig promotes f16
        # to f64 too, and Clang does not.
        promote = lambda t: self.add(T("double", "f64") if t.c in ("float", "_Float16") else T("int", "i32"))
        params[fixed:] = [promote(t) if t.c in SMALL else t for t in params[fixed:]]
        return ret, params, fixed


def c_helpers(gen):
    """mk_T makes the value of a type from a seed, and eq_T compares with it."""
    out = [C_PRELUDE, *gen.c_decls]
    for t in gen.types.values():
        if t.leaves[0][1] is not t:
            sets, tests, i = [], [], 0
            for path, leaf in t.leaves:
                sets.append(f"r{path} = mk_{leaf.name}(k, i + {i});")
                tests.append(f"eq_{leaf.name}(v{path}, k, i + {i})")
                i += getattr(leaf, "len", 1)
            make = f"{t.c} r; {' '.join(sets)} return r;"
            test = f"return {' && '.join(tests)};"
        elif t.zig.startswith("@Vector") and t.elem == "bool":
            # As bytes: Clang 22 -O2 miscompiles one made bit by bit.
            loop = f"for (int n = 0; n < {t.len}; n++)"
            make = f"unsigned char b[sizeof({t.c})] = {{0}}; {loop} b[n / 8] |= (hash(k, i + n) >> 40 & 1) << n % 8;"
            make += f" {t.c} r; memcpy(&r, b, sizeof r); return r;"
            test = f"unsigned char b[sizeof v]; memcpy(b, &v, sizeof v); {loop}"
            test += " if ((b[n / 8] >> n % 8 & 1) != (hash(k, i + n) >> 40 & 1)) return 0; return 1;"
        elif t.zig.startswith("@Vector"):
            elem = C_OF[t.elem]
            loop = f"for (int n = 0; n < {t.len}; n++)"
            make = f"{t.c} r = 0; {loop} r[n] = {c_scalar(elem, 'hash(k, i + n)')}; return r;"
            test = f"{loop} if (v[n] != {c_scalar(elem, 'hash(k, i + n)')}) return 0; return 1;"
        else:
            make = f"return {c_scalar(t.c, 'hash(k, i)')};"
            test = f"return v == {c_scalar(t.c, 'hash(k, i)')};"
        out.append(f"I {t.c} mk_{t.name}(int k, int i) {{ {make} }}")
        out.append(f"I int eq_{t.name}({t.c} v, int k, int i) {{ {test} }}")
    return out


def c_scalar(c, h):
    if c in ("float", "double", "_Float16", "long double", "__float128"):
        return f"({c})((int)({h} >> 40 & 1023) - 512)"
    if "__int128" in c:
        return f"({c})wide({h})"
    return {"_Bool": f"(_Bool)({h} >> 40 & 1)", "void *": f"(void *)({h} | 1)"}.get(c, f"({c}){h}")


def zig_helpers(gen):
    out = [ZIG_PRELUDE, *gen.zig_decls]
    for t in gen.types.values():
        if t.leaves[0][1] is t:
            continue
        sets, tests, i = [], [], 0
        for path, leaf in t.leaves:
            sets.append(f"r{path} = mk({leaf.zig}, k, {i});")
            tests.append(f"eq({leaf.zig}, v{path}, k, {i})")
            i += getattr(leaf, "len", 1)
        out.append(f"fn mk_{t.name}(k: c_int) {t.zig} {{ var r: {t.zig} = undefined; {' '.join(sets)} return r; }}")
        out.append(f"fn eq_{t.name}(v: {t.zig}, k: c_int) bool {{ return {' and '.join(tests)}; }}")
    return out


class C:
    """One side of the calls, in C. `me` is the prefix of the functions it
    defines, `peer` of those it calls, `dir` what it reports when what it
    receives is wrong."""

    def __init__(self, me, peer, dir, cc):
        self.me, self.peer, self.dir, self.attr = me, peer, dir, CONVENTIONS[cc][0]

    def proto(self, prefix, i, sig):
        ret, params, fixed = sig
        args = ", ".join(f"{t.c} a{j}" for j, t in enumerate(params[:fixed]))
        dots = ", ..." if self.variadic else ""
        return f"{self.attr} {ret.c if ret else 'void'} {prefix}_{i}({args}{dots})"

    def lines(self, i, sig, variadic):
        self.variadic = variadic
        ret, params, fixed = sig
        body = f"va_list l; va_start(l, a{fixed - 1}); " if variadic else ""
        body += "".join(f"{t.c} a{j} = va_arg(l, {t.c}); " for j, t in enumerate(params) if j >= fixed)
        body += "".join(
            f"if (!eq_{t.name}(a{j}, {j + 1}, 0)) rep({i}, {j}, {self.dir}); " for j, t in enumerate(params)
        )
        body += f"return mk_{ret.name}({RESULT}, 0);" if ret else ""
        call = f"{self.peer}_{i}({', '.join(f'mk_{t.name}({j + 1}, 0)' for j, t in enumerate(params))})"
        call = (
            f"{ret.c} r = {call}; if (!eq_{ret.name}(r, {RESULT}, 0)) rep({i}, -1, {self.dir});" if ret else call + ";"
        )
        return [
            f"{self.proto(self.me, i, sig)} {{ {body} }}",
            f"{self.proto(self.peer, i, sig)};",
            f"void call_{self.me}_{i}(void) {{ {call} }}",
        ]


def zig_lines(i, sig, variadic, cc, both):
    ret, params, fixed = sig
    conv = CONVENTIONS[cc][1]
    is_struct = lambda t: t.leaves[0][1] is not t
    mk = lambda t, k: f"mk_{t.name}({k})" if is_struct(t) else f"mk({t.zig}, {k}, 0)"
    eq = lambda t, v, k: f"eq_{t.name}({v}, {k})" if is_struct(t) else f"eq({t.zig}, {v}, {k}, 0)"
    zig_ret = ret.zig if ret else "void"
    proto = ", ".join(f"a{j}: {t.zig}" for j, t in enumerate(params[:fixed])) + (", ..." if variadic else "")
    body = "var l = @cVaStart(); " if variadic else ""
    body += "".join(f"const a{j} = @cVaArg(&l, {t.zig}); " for j, t in enumerate(params) if j >= fixed)
    body += "@cVaEnd(&l); " if variadic else ""
    body += "".join(f"if (!{eq(t, f'a{j}', j + 1)}) rep({i}, {j}, 1); " for j, t in enumerate(params))
    body += f"return {mk(ret, RESULT)};" if ret else ""
    call = f"c_{i}({', '.join(mk(t, j + 1) for j, t in enumerate(params))})"
    call = f"const r = {call}; if (!{eq(ret, 'r', RESULT)}) rep({i}, -1, 1);" if ret else call + ";"
    # One line each, so that an error's line names its signature.
    line = f"extern fn c_{i}({proto}) {conv} {zig_ret}; extern fn call_c_{i}() void; "
    if both:
        line += f"export fn z_{i}({proto}) {conv} {zig_ret} {{ {body} }} "
        call += f" call_c_{i}();"
    return line + f"fn t_{i}() void {{ {call} }}"


def run(cmd, **kw):
    return subprocess.run(cmd, check=False, capture_output=True, text=True, **kw)


def hunt(args, seed):
    """Builds and runs one program; returns its report and its counts."""
    gen = Gen(seed, args.target, args.without)
    variadic = args.cc == "var"
    sigs = {i: gen.signature(variadic) for i in range(args.signatures)}
    if args.only is not None:
        sigs = {args.only: sigs[args.only]}
    control = args.bs == "clang"
    # std has no `@cVaStart` for aarch64-linux, so only C has variadic functions.
    both = control or not (variadic and args.target.startswith("aarch64-linux"))
    out = os.path.join(args.out, "-".join([args.target, args.cpu, args.cc, str(seed)] + ["clang"] * control))
    os.makedirs(out, exist_ok=True)
    path = lambda name: os.path.join(out, name)
    flags = ["-target", args.target, "-mcpu=" + args.cpu]
    clang = ["zig", "cc", *flags, "-w", "-fno-sanitize=undefined", "-O0"]
    refused = collections.Counter()
    helpers = c_helpers(gen)
    while True:
        c = C("c", "z", 0, args.cc)
        with open(path("t.c"), "w") as f:
            f.write(
                "\n".join(
                    [*helpers, C_MAIN]
                    + [line for i, s in sigs.items() for line in c.lines(i, s, variadic)[: 3 if both else 2]]
                )
            )
        if control:
            z = C("z", "c", 1, args.cc)
            calls = " ".join(f"one({i}, t_{i});" for i in sigs)
            lines = [line for i, s in sigs.items() for line in z.lines(i, s, variadic)]
            lines += [f"void call_c_{i}(void); static void t_{i}(void) {{ call_z_{i}(); call_c_{i}(); }}" for i in sigs]
            with open(path("z.c"), "w") as f:
                f.write("\n".join([*helpers, C_ONE, *lines, f"int main(void) {{ {calls} rep(-1, -1, -1); }}\n"]))
            r = run([*clang, path("t.c"), path("z.c"), "-o", path("t")])
        else:
            first = "\n".join(zig_helpers(gen)).count("\n") + 2
            calls = "\n".join(f"one({i}, &t_{i});" for i in sigs)
            with open(path("t.zig"), "w") as f:
                f.write(
                    "\n".join(zig_helpers(gen) + [zig_lines(i, s, variadic, args.cc, both) for i, s in sigs.items()])
                )
                f.write(f"\npub fn main() void {{\n{calls}\nrep(-1, -1, -1);\n}}\n")
            build = [args.bs, "build-exe", "-lc", *flags, path("t.zig"), path("t.c")]
            r = run([*build, "-femit-bin=" + path("t")], env={**os.environ, "BS_FALLBACK": "off"})
        if r.returncode == 0:
            break
        # bs refuses some signatures, which are left out.
        order, bad = list(sigs), {}
        for line, message in re.findall(r"t\.zig:(\d+):\d+: error(?:\[[a-z-]+\])?: (.*)", r.stderr):
            if 0 <= int(line) - first < len(order):
                bad.setdefault(order[int(line) - first], message)
        if not bad or control:
            return f"{out}: build failed\n{r.stderr[:1000]}", 0, 0, 1
        for i, message in bad.items():
            refused[re.sub(r"'[^']*'", "'T'", message)] += 1
            del sigs[i]
    if args.no_run:
        return f"built {path('t')}", 0, 0, 0
    if args.read:
        text = open(os.path.join(args.read, f"{seed}.txt")).read()
    else:
        text = run([*(["qemu-aarch64"] if args.target.startswith("aarch64") else []), path("t")]).stdout
    found = collections.defaultdict(list)
    reports = [tuple(map(int, line.split())) for line in text.splitlines()]
    for i, arg, direction in reports[:-1]:
        reader = ["C", "Clang" if control else "bs", ""][direction]
        found[i].append(
            "crash" if arg == -2 else f"{reader} reads a wrong {'result' if arg == -1 else f'argument {arg}'}"
        )
    if not reports or reports[-1] != (-1, -1, -1):
        return f"{out}: the program did not finish", 0, 0, 1
    report = [f"seed {seed}: {len(sigs)} signatures, {len(found)} wrong, {sum(refused.values())} refused"]
    report += [f"    refused {n}: {message}" for message, n in refused.most_common()]
    for i in sorted(found, key=lambda i: sum(len(t.text) for t in sigs[i][1]))[: args.show]:
        ret, params, fixed = sigs[i]
        text = [t.text for t in params]
        if variadic:
            text.insert(fixed, "...")
        report += [f"    {i}: {'; '.join(found[i][:4])}", f"        {ret.text if ret else 'void'} ({', '.join(text)})"]
    return "\n".join(report), len(sigs), len(found), 0


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--bs", default=os.path.join(REPO_DIR, "zig-out/bin/bs"), help="the bs to test, or clang")
    p.add_argument("--target", default="x86_64-linux-musl")
    p.add_argument("--cpu", default="baseline")
    p.add_argument("--cc", default="c", choices=list(CONVENTIONS))
    p.add_argument("--without", default="", help="comma list of " + ", ".join(FEATURES))
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--count", type=int, default=5, help="programs, one per seed")
    p.add_argument("--signatures", type=int, default=100, help="functions per program")
    p.add_argument("--only", type=int, help="the one signature to build, by its number in the report")
    p.add_argument("--show", type=int, default=5, help="wrong signatures to print per program")
    p.add_argument("--jobs", type=int, default=os.cpu_count() or 1)
    p.add_argument("--out", default=WORK)
    p.add_argument("--no-run", action="store_true", help="only build, to run the programs on another machine")
    p.add_argument("--read", metavar="DIR", help="read the programs' output from DIR/SEED.txt instead of running them")
    args = p.parse_args()
    args.without = args.without.split(",") if args.without else []
    if unknown := set(args.without) - set(FEATURES):
        p.error(f"unknown feature {', '.join(unknown)}")
    total = wrong = failed = 0
    with cf.ThreadPoolExecutor(args.jobs) as pool:
        for report, n, bad, fail in pool.map(lambda s: hunt(args, s), range(args.seed, args.seed + args.count)):
            print(report, flush=True)
            total, wrong, failed = total + n, wrong + bad, failed + fail
    print(f"{total} signatures, {wrong} wrong, {failed} programs failed")
    sys.exit(1 if wrong or failed else 0)


if __name__ == "__main__":
    main()
