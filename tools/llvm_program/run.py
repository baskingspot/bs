"""Verify programs in Debug. Only --benchmark builds production executables."""

import argparse
import ast
import hashlib
import os
import platform
import random
import re
import resource
import shutil
import signal
import statistics
import struct
import subprocess
import tempfile
import time
import zlib
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
MODES = ("checked", "unchecked", "flags", "proved")
CPU = "-mcpu=x86-64-v2"
ZIG_FLAGS = ("-fllvm", "-mcpu=x86_64_v2", "-fno-stack-check", "-fno-stack-protector")
SEED = 430


def llvm(name):
    exe = shutil.which(f"{name}-23") or shutil.which(name)
    if not exe:
        raise SystemExit(f"Need LLVM 23 {name}")
    version = subprocess.check_output([exe, "--version"], text=True)
    if not re.search(r"LLD 23\." if name == "ld.lld" else r"LLVM version 23\.", version):
        raise SystemExit(f"Expected LLVM 23 from {exe}")
    print(exe, version.splitlines()[0])
    return exe


def run(*args):
    subprocess.run(args, check=True)


def reference(record):
    template, signal = record[:256], record[256:]
    return min(range(3841), key=lambda i: sum((x - y) ** 2 for x, y in zip(template, signal[i : i + 256], strict=True)))


def observe(name, data, status, expected, **kwargs):
    result = subprocess.run([f"./{name}"], input=data, capture_output=True, timeout=10, check=False, **kwargs)
    if (result.returncode, result.stdout) != (status, expected):
        raise SystemExit(f"{name}: expected {(status, expected)}, got {result}")


def verify_io_errors(name, data):
    with open("write-only", "wb") as unreadable:
        observe(name, None, 1, b"", stdin=unreadable)
    with open("/dev/full", "wb") as full:
        failed = subprocess.run([f"./{name}"], input=data, stdout=full, timeout=10, check=False)
        if failed.returncode != 3:
            raise SystemExit(f"{name}: expected write failure")


def verify_paths(module, build_debug):
    source = module.read_bytes()
    if hashlib.sha256(source).hexdigest() != "ae93d0187fb166eacdce75009faf76e7b54cdf50d4fc93d1a26b8650cfb94ccd":
        raise SystemExit("expected globlin 61924270127713e3b4fa5b6ace27abdaf73ef34d src/glob.zig")
    Path("glob.zig").write_bytes(source)
    shutil.copyfile(HERE / "paths.zig", "paths.zig")

    # Globlin calls mem.eql on three bytes. Exercise its longer vector
    # path too, including the overlapping tail and a change in every lane.
    Path("equal.zig").write_text(
        'const std = @import("std");\n'
        "fn same(a: []const u8, b: []const u8) bool {return std.mem.eql(u8,a,b);}\n"
        "export fn equal() usize {\n"
        '    const text = "123456789abcdefghijklmnopqrstuvwxyz";\n'
        "    var copy: [35]u8 = text.*;\n"
        "    if (!same(text, &copy)) return 1;\n"
        "    var i: usize = 0;\n"
        "    while (i < copy.len) : (i += 1) {\n"
        "        copy[i] ^= 128;\n"
        "        if (same(text, &copy)) return i + 2;\n"
        "        copy[i] ^= 128;\n"
        "    }\n"
        "    return 0;\n"
        "}\n"
    )
    build_debug("equal.zig", "equal", "checked")
    observe("checked", b"", 0, b"")

    def field(data):
        return struct.pack("<H", len(data)) + data

    # The pinned tests use literal strings whose escapes are shared with Python.
    # Anchor at the start of a line to exclude commented-out assertions.
    cases = re.findall(r"^\s*try expect\((!?)match(Same)?\((.*?)\)\);", source.decode(), re.MULTILINE | re.DOTALL)
    inputs = bytearray()
    answers = bytearray()
    for negated, same, args in cases:
        pair = ast.literal_eval("[" + args + "]")
        if len(pair) != (1 if same else 2):
            raise SystemExit("unexpected globlin test syntax")
        inputs.extend(field(field(pair[0].encode()) + field(pair[-1].encode())))
        answers.append(not negated)
    if len(answers) != 1232:
        raise SystemExit("incomplete globlin test corpus")

    tree = ROOT / "upstream"
    paths = sorted(
        p.relative_to(tree).as_posix().encode()
        for d in ("lib", "src", "test")
        for p in (tree / d).rglob("*")
        if p.is_file()
    )
    queries = (
        b"**/*.zig",
        b"src/**/{Sema,CodeGen}*.zig",
        b"lib/std/**/[A-Z]*.zig",
        b"**/**/linux/**/*.h",
        b"lib/**/x86_64*/**",
        b"!**/test/**",
        b"**/*.{c,h,cpp}",
        b"test/**/error*.zig",
        b"**/??.zig",
        b"lib/{libc,libcxx}/**/*[0-9]*",
    )
    with open("records", "wb") as stream:
        for query in queries:
            batch = bytearray(field(query))
            for path in paths:
                if len(batch) + 2 + len(path) > 32766:
                    stream.write(field(batch))
                    batch = bytearray(field(query))
                batch.extend(field(path))
            stream.write(field(batch))
    for mode in ("debug", "checked", "proved"):
        build_debug("paths.zig", "paths", mode)
        observe(mode, inputs, 0, answers)
        verify_io_errors(mode, field(field(b"*") + field(b"a")))
        for invalid in (b"\x00", b"\xff\xff", field(b"\x01\x00"), field(field(b"*") + b"\x01\x00")):
            observe(mode, invalid, 2, b"")
        with open("records", "rb") as stream:
            if mode == "debug":
                expected = subprocess.check_output(["./debug"], stdin=stream, timeout=20)
                if len(expected) != len(paths) * len(queries) or set(expected) != {0, 1}:
                    raise SystemExit("invalid Zig path results")
            else:
                observe(mode, None, 0, expected, stdin=stream)
    print(
        f"Debug: {len(answers)} globlin assertions, {len(queries)} queries × {len(paths)} paths, {sum(expected)} hits"
    )
    print("stdout SHA256", hashlib.sha256(expected).hexdigest(), flush=True)
    return expected


def verify_livia(module, build_debug):
    source = module.read_bytes()
    if hashlib.sha256(source).hexdigest() != "f1f10bbbd3261b7aaa58684ac6677b9b43492b126094c6b3468890bf71cc2da6":
        raise SystemExit("expected SparkBubble/livia-kernel 8942d294f6a0357a1e36e8f9c7f349f749048b1e user/wc.zig")
    Path("tool.zig").write_bytes(source)
    Path("livia.zig").write_text('export fn livia() usize { return @import("tool.zig").main(); }\n')
    shutil.copyfile(HERE / "sys.zig", "sys.zig")
    samples = [b"", b"a b\n", b" \t\r\n", b"a\vb\fc\x00d", bytes(range(256))]
    samples.extend(b"x" * n + b"y\r\nz " for n in (510, 511, 512, 513, 1024))
    # Livia treats only SP, HT, CR and LF as whitespace. Keep the GNU wc
    # corpus in their shared domain; check arbitrary bytes separately.
    text = (ROOT / "upstream/src/Sema.zig").read_bytes().replace(b"\v", b" ").replace(b"\f", b" ")
    size = 16 * 1024 * 1024
    data = (text * (size // len(text) + 1))[:size]
    Path("records").write_bytes(data)
    counts = subprocess.check_output(["wc", "-lwc"], input=data, env={**os.environ, "LC_ALL": "C"})
    expected = b" ".join(counts.split()) + b"\n"
    for mode in ("debug", "checked", "flags", "proved"):
        build_debug(Path("livia.zig"), "livia", mode)
        for sample in samples:
            words = re.findall(rb"[^ \t\r\n]+", sample)
            observe(mode, sample, 0, b"%d %d %d\n" % (sample.count(b"\n"), len(words), len(sample)))
        with open("write-only", "wb") as unreadable:
            observe(mode, None, 1, b"", stdin=unreadable)
        with open("records", "rb") as stream:
            observe(mode, None, 0, expected, stdin=stream)
    print("Debug: Livia wc, read failure, boundary cases and 16 MiB GNU wc:", expected.decode().strip())
    return expected


def verify_tail(module, build_debug):
    source = module.read_bytes()
    if hashlib.sha256(source).hexdigest() != "33971d459feb2ecbb96c319543635d9fc33daab599995d1c9c0920c4321c8a13":
        raise SystemExit("expected SparkBubble/livia-kernel 8942d294f6a0357a1e36e8f9c7f349f749048b1e user/tail.zig")
    Path("tool.zig").write_bytes(source)
    shutil.copyfile(HERE / "tail.zig", "sys.zig")
    shutil.copyfile(HERE / "process.zig", "process.zig")
    Path("tail.zig").write_text(
        "export fn tail(n: usize, ptr: [*]const [*:0]const u8) usize {\n"
        '    if (!@import("sys").init(n, ptr)) return 2;\n'
        '    return @import("tool.zig").main();\n}\n'
    )
    rng = random.Random(SEED)
    samples = [b"", b"a", b"abc\r\ndef\n", b"\n\nxyz", bytes(range(256)) * 17]
    samples.extend(rng.randbytes(n + k) for n in (65536, 1048576) for k in (-1, 0, 1))
    cases = []
    for data in samples:
        for args in ([], ["-n", "0"], ["-n", "1"], ["-n", "13"]):
            cases.append((args, data, 0, subprocess.check_output(["tail", *args], input=data), b""))
    # Livia skips the terminating newline before scanning, so it emits
    # nothing for a single empty line, unlike GNU tail.
    cases.append(([], b"\n", 0, b"", b""))
    for args in (["-n"], ["-n", "bogus"], ["-n", "18446744073709551616"]):
        cases.append((args, b"", 2, b"", b"usage: tail [-n N] [FILE...]\n"))

    # Ten distinct records force a backward scan across eight heap increments.
    mib = 1 << 20
    lengths = [mib - 1] * 7 + [7, 15, mib - 24]
    suffix = b"\n".join(rng.randbytes(n).replace(b"\n", b"\0") for n in lengths)
    Path("records").write_bytes(rng.randbytes(24 * mib - 1) + b"\n" + suffix)
    for mode in ("debug", "checked", "proved"):
        build_debug(Path("tail.zig"), "tail", mode)
        for args, data, status, out, err in cases:
            result = subprocess.run([f"./{mode}", *args], input=data, capture_output=True, timeout=10, check=False)
            if (result.returncode, result.stdout, result.stderr) != (status, out, err):
                raise SystemExit(f"{mode}: tail {args}, {len(data)} bytes: mismatch, status {result.returncode}")
        with open("write-only", "wb") as unreadable:
            result = subprocess.run([f"./{mode}"], stdin=unreadable, capture_output=True, timeout=10, check=False)
            if (result.returncode, result.stdout, result.stderr) != (1, b"", b"tail: stdin: Read\n"):
                raise SystemExit(f"{mode}: expected read failure")
        with open("/dev/full", "wb") as full:
            if subprocess.run([f"./{mode}"], input=b"abc", stdout=full, timeout=10, check=False).returncode != 1:
                raise SystemExit(f"{mode}: expected write failure")
        with open("records", "rb") as stream:
            observe(mode, None, 0, suffix, stdin=stream)
    print(f"Debug: tail {len(cases)} cases, read/write errors, 32 MiB input, {len(suffix)} bytes output")
    return suffix


def verify_spans(build_debug):
    """Compare the file a loop leaves behind with a bytewise model."""
    shutil.copyfile(HERE / "spans.zig", "spans.zig")
    modes = ("debug", "checked", "proved")
    for mode in modes:
        build_debug("spans.zig", "spans", mode)

    cases = []
    # Equal, adjacent, one vector apart and disjoint ranges in both orders.
    # The last two also overlap the second destination at 2048.
    ranges = ((64, 64), (64, 65), (65, 64), (64, 80), (80, 64), (64, 1024), (64, 2040), (2050, 64))
    for d, s in ranges:
        for kind, lengths in (
            (0, (0, 1, 16, 17, 300)),
            (1, (0, 1, 16, 17, 300)),
            (2, (256,)),
            (3, (0, 1, 16, 17, 300)),
        ):
            for n in lengths:
                # The last fitting offset, near the end and near each guard.
                for fits in sorted(
                    {0, 1, 15, 16, 17, max(n - 2, 0), max(n - 1, 0), n, 254, 255, 256, 65533, 65534, 65535}
                ):
                    cases.append((d, s, fits, n, kind, modes))
    # The byte after the file faults. Without optimization the load comes
    # before a wrapping address of the same trip, but not of an earlier one.
    cases.extend((64, 4080, fits, 300, kind, modes[1:3]) for fits in (14, 15, 16) for kind in (0, 1))
    outcomes = {0: 0, -signal.SIGILL: 0, -signal.SIGBUS: 0}
    fill = random.Random(SEED).randbytes(4096)
    for d, s, fits, n, kind, names in cases:
        data = bytearray(struct.pack("<5H", d, s, fits, n, kind) + fill[10:])
        after = bytearray(data)
        status = 0
        for i in range(n if kind == 3 else 0):
            # Pairs of bytes. Only an odd second byte needs the address.
            previous = (n if i == 0 else i) - 1
            after[d + 2 * i] = (after[s + 2 * i] + after[s + 2 * previous + 1]) % 256
            if after[s + 2 * i + 1] % 2 == 0:
                continue
            address = 2**64 - 1 - fits + 2 * i
            if address >= 2**64:
                status = -signal.SIGILL
                break
            after[d + 2 * i + 1] = address % 256
        for i in range(n if kind != 3 else 0):
            if s + i >= len(after):
                status = -signal.SIGBUS
                break
            byte = after[s + i]
            address = 2**64 - 1 - fits + i
            wraps = address >= 2**64
            # Only the second loop writes before it forms the last address.
            if kind == 1 or not wraps:
                after[d + i] = (byte + (address if kind == 0 else 1)) % 256
            if wraps:
                status = -signal.SIGILL
                break
            if kind != 0:
                after[2048 + i] = address % 256
        outcomes[status] += 1
        for name in names:
            # Zig lets the address of an element wrap. bs2 traps.
            if name == "debug" and status != 0:
                continue
            Path("input").write_bytes(data)
            with open("input", "r+b") as stream:
                result = subprocess.run([f"./{name}"], stdin=stream, capture_output=True, timeout=10, check=False)
            if result.returncode != status or Path("input").read_bytes() != after:
                raise SystemExit(f"{name}: spans {(d, s, fits, n, kind)}: expected {status}, got {result.returncode}")
    if min(outcomes.values()) == 0:
        raise SystemExit("spans: an outcome never occurred")
    print(f"Debug: {len(cases)} loops with one wrapping range, statuses {list(outcomes.values())}", flush=True)


def imports_for(source):
    std = ROOT / "upstream/lib/std"
    if source.stem in ("paths", "equal", "trace"):
        return [std]
    return {"livia": ["--dep=sys"], "tail": [std, "--dep=sys"]}.get(source.stem, [])


def zig_object(source, *flags):
    command = ("zig", "build-obj", *ZIG_FLAGS, *flags)
    if source.stem in ("livia", "tail"):
        return (*command, "--dep", "sys", f"-Mroot={source}", "-Msys=sys.zig")
    return (*command, source)


def verify_main(opt, llc):
    # Static GNU ld omits PT_PHDR. std.posix.dl_iterate_phdr needs it when
    # SafeAllocator captures a stack trace, even in a program that never fails.
    linker = llvm("ld.lld")
    runtime = subprocess.check_output(["gcc", "-print-libgcc-file-name"], text=True).strip()
    run("as", HERE / "main.s", HERE / "memset.s", "-o", "start.o")
    # LLVM lowers scalar math intrinsics such as cos to compiler-rt calls.
    run(
        "zig",
        "build-obj",
        "-ODebug",
        "-target",
        "x86_64-linux",
        "-mcpu=x86_64_v2",
        "-fcompiler-rt",
        HERE / "strings.s",
        "-femit-bin=runtime.o",
    )

    def build(source, *imports, objects=()):
        root = [source] if source else []
        run("bin/emit-program", "--main", *root, "checked", "app.ll", ROOT / "upstream/lib/std", *imports)
        run(opt, "-passes=verify", "-disable-output", "app.ll")
        run(llc, "-O0", CPU, "-filetype=obj", "app.ll", "-o", "app.o")
        run(linker, "--eh-frame-hdr", "-static", "start.o", "app.o", *objects, "runtime.o", runtime, "-o", "app")

    def execute(exe, args, env):
        # Preserve argv[0] across the two executables. The template logs it.
        result = subprocess.run(
            ["./hello", *args], executable=exe, env=env, capture_output=True, timeout=10, check=False
        )
        return result.returncode, result.stdout, result.stderr

    Path("hello").mkdir()
    subprocess.run(["zig", "init"], cwd="hello", check=True)
    subprocess.run(["zig", "build", "-Doptimize=Debug"], cwd="hello", check=True)
    build("hello/src/main.zig", "--dep=hello=root.zig")
    for args, env in (([], {}), (["one", "two words", "", "λ"], {"A": "1", "B": "two"}), (["x"], None)):
        expected = execute("hello/zig-out/bin/hello", args, env)
        actual = execute("./app", args, env)
        if expected[0] != 0 or not expected[1] or not expected[2] or actual != expected:
            raise SystemExit(f"zig init: expected {expected}, got {actual}")
    print("Debug: unchanged zig init matched Zig on exit status, stdout and stderr for three argv/environment pairs")

    Path("compute.zig").write_text(
        "pub fn convert(n: i16) u8 {\n"
        "    if (n -| 100 != -32768 or n +| -100 != -32768) return 1;\n"
        "    const x: f64 = @floatFromInt(n);\n"
        "    const y = (x + 32768.0) * 3.0 / 2.0 - 0.25;\n"
        "    if (y < 0.0) return 2;\n"
        "    return @intFromFloat(y);\n"
        "}\n"
    )
    Path("alias.zig").write_text('pub const convert = @import("math").convert;\n')
    Path("root.zig").write_text('var n: i16 = -32740; pub fn main() u8 { return @import("alias").convert(n); }\n')
    graph = [
        "build-exe",
        "--dep",
        "alias",
        "-Mroot=root.zig",
        "--dep",
        "math=calc",
        "-Malias=alias.zig",
        "-Mcalc=compute.zig",
    ]
    run("zig", *graph, "-femit-bin=oracle")
    build(None, *graph)
    for exe in ("oracle", "app"):
        observe(exe, b"", 41, b"")

    # Keep both operands dynamic. Comptime extrema break ties differently.
    Path("extrema.zig").write_text(
        "fn check(x: f32, y: f64, neg: f32, pos: f32, nan: f32, other: f32) u8 {\n"
        "    if (@floor(x) != -2 or @ceil(x) != -1 or @floor(y) != 1 or @ceil(y) != 2) return 1;\n"
        "    if (@cos(neg) != 1 or @cos(y) < 0.31 or @cos(y) > 0.32) return 2;\n"
        "    if (@min(x, neg) != x or @max(x, neg) != 0) return 3;\n"
        "    if (@max(nan, x) != x or @min(x, nan) != x) return 4;\n"
        "    if (@as(u32, @bitCast(@min(neg, pos))) != 0x80000000) return 5;\n"
        "    if (@as(u32, @bitCast(@max(nan, other))) != 0x7fc00002) return 6;\n"
        "    if (@as(u8, @intFromFloat(@trunc(nan))) != 0) return 7;\n"
        "    if (@as(i16, @intFromFloat(@trunc(-32767.5 - y))) != -32768) return 8;\n"
        "    if (@round(x + x) != -3 or @round(y + y) != 3) return 9;\n"
        "    return 0;\n"
        "}\n"
        "pub fn main() u8 {\n"
        "    return check(-1.25, 1.25, -0.0, 0.0, @bitCast(@as(u32, 0x7fc00001)), @bitCast(@as(u32, 0x7fc00002)));\n"
        "}\n"
    )
    run("zig", "build-exe", "-ODebug", "extrema.zig", "-femit-bin=oracle")
    build("extrema.zig")
    for exe in ("oracle", "app"):
        observe(exe, b"", 0, b"")

    # std.json rounds binary128 before converting decimal tokens to integers.
    # Doubling the same input also checks that low mantissa bits survive.
    run(
        "zig",
        "build-obj",
        "-ODebug",
        "-target",
        "x86_64-linux",
        "-mcpu=x86_64_v2",
        ROOT / "src/bs2/math_runtime.zig",
        "-femit-bin=math.o",
    )
    Path("wide.zig").write_text(
        "var hi: u64 = 0xbfff800000000000;\n"
        "var lo: u64 = 5;\n"
        "pub fn main() u8 {\n"
        "    const x: f128 = @bitCast((@as(u128, hi) << 64) | lo);\n"
        "    const r: u128 = @bitCast(@round(x));\n"
        "    if (r != 0xc0000000000000000000000000000000) return 1;\n"
        "    const y: u128 = @bitCast(x + x);\n"
        "    if (y != 0xc0008000000000000000000000000005) return 2;\n"
        "    return 0;\n"
        "}\n"
    )
    run("zig", "build-exe", "-ODebug", "wide.zig", "-femit-bin=oracle")
    build("wide.zig", objects=("math.o",))
    for exe in ("oracle", "app"):
        observe(exe, b"", 0, b"")

    Path("breakpoint.zig").write_text("pub fn main() void { @breakpoint(); }\n")
    run("zig", "build-exe", "-ODebug", "breakpoint.zig", "-femit-bin=oracle")
    build("breakpoint.zig")
    for exe in ("oracle", "app"):
        observe(exe, b"", -signal.SIGTRAP, b"")

    # Truncating -0.75 and 255.75 fits u8. Overflow of CVTT's i32 result
    # must trap even though the indefinite integer has a zero low byte.
    for quarters, status in (
        (-3, 0),
        (-4, -signal.SIGILL),
        (1023, 255),
        (1024, -signal.SIGILL),
        (1 << 34, -signal.SIGILL),
    ):
        Path("cast.zig").write_text(
            f"var n: i64 = {quarters};\n"
            "pub fn main() u8 { const x: f32 = @floatFromInt(n); return @intFromFloat(x / 4.0); }\n"
        )
        build("cast.zig")
        observe("app", b"", status, b"")

    Path("callback.zig").write_text(
        "threadlocal var x: u8 = 17; threadlocal var y: u8 = 0;\n"
        "fn plus(n: u8) u8 { y += n; return x + y; }\n"
        "const Table = struct { apply: *const fn (u8) u8 };\n"
        "const table = Table{ .apply = plus };\n"
        "pub fn main() !u8 { return table.apply(4); }\n"
    )
    build("callback.zig")
    observe("app", b"", 21, b"")

    # A child must start from the ELF template, not a copy of the parent's
    # mutated TLS. This also exercises the naked clone body and child exit.
    Path("thread.zig").write_text(
        'const std = @import("std");\n'
        "threadlocal var number: u8 = 11;\n"
        "fn child(ptr: *u8) void { ptr.* = number; number = 7; }\n"
        "pub fn main() !u8 {\n"
        "    number = 22;\n"
        "    var result: u8 = 0;\n"
        "    const t = try std.Thread.spawn(.{}, child, .{&result});\n"
        "    t.join();\n"
        "    return result + number;\n"
        "}\n"
    )
    build("thread.zig")
    observe("app", b"", 33, b"")
    print("Debug: callback relocation, fallible status and independent parent/child TLS passed")


def verify(opt, llc, globlin, livia, tail, stock):
    work = Path.cwd()
    subprocess.run(["zig", "build", "test-bs2-llvm-program", "--prefix", work], cwd=ROOT, check=True)
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    if stock:
        return verify_main(opt, llc)
    run("as", HERE / ("argv.s" if tail else "start.s"), "-o", "start.o")

    def build_debug(source, entry, mode):
        source = Path(source)
        if mode == "debug":
            run(*zig_object(source, "-ODebug"), "-femit-bin=debug.o")
            # Debug panic support references libc. Neither production build needs it.
            run("cc", "-nostartfiles", "-no-pie", f"-Wl,--defsym=entry={entry}", "start.o", "debug.o", "-o", mode)
        else:
            run("bin/emit-program", source, mode, "app.ll", *imports_for(source))
            run(opt, "-passes=verify", "-disable-output", "app.ll")
            run(llc, "-O0", CPU, "-filetype=obj", "app.ll", "-o", "app.o")
            run("ld", f"--defsym=entry={entry}", "start.o", "app.o", "-o", mode)

    if tail:
        return verify_tail(tail, build_debug)
    if livia:
        return verify_livia(livia, build_debug)
    if globlin:
        return verify_paths(globlin, build_debug)

    Path("trace.zig").write_text(
        "fn get(n:usize) error{Empty}!usize {if(n==0) return error.Empty; return n;}\n"
        "export fn f() usize {return get(0) catch return @errorReturnTrace().?.index;}\n"
    )
    build_debug("trace.zig", "f", "checked")
    observe("checked", b"", 1, b"")

    rng = random.Random(SEED)
    data = rng.randbytes(4096)
    records = [bytes(4352), bytes([255]) * 256 + bytes(4096), rng.randbytes(4352)]
    records.extend(data[i : i + 256] + data for i in (0, 1, 2107, 3840))
    records.append(data[:256] + data[:256] + data[:3840])
    expected = b"".join(struct.pack("<Q", reference(record)) for record in records)
    match = HERE / "match.zig"
    lines = HERE / "lines.zig"
    # Change the caller and defeat recognition of the leaf. Ordinary checked
    # IR must still execute the two-byte stride and the renamed call.
    edited = match.read_text().replace("kernel", "distance").replace("i += 1", "i += 2", 1)
    Path("edited.zig").write_text(edited.replace("answer = offset;", "answer = offset + 1;"))
    build_debug("edited.zig", "match", "proved")
    # The even bytes already match at zero, but the full pattern only
    # matches at the end. The edited caller reports one-based positions.
    observe("proved", bytes(256) + b"\x00\xff" * 1920 + bytes(256), 0, struct.pack("<Q", 1))
    # Interleave same-signature calls so swapped or deduplicated bindings fail.
    Path("dispatch.zig").write_text(
        "fn triple(n:u16) u16 {return n * 3;}\n"
        "fn bump(n:u16) u16 {return n + 5;}\n"
        "export fn route() usize {return bump(triple(bump(2)));}\n"
    )
    build_debug("dispatch.zig", "route", "proved")
    observe("proved", b"", 26, b"")
    Path("shifts.zig").write_text(
        "fn mix(x:i8, y:u8, n:u3) u8 {return @as(u8,@bitCast(x >> n)) ^ (y >> n) ^ (y << n);}\n"
        "export fn shifts() usize {return mix(-127, 3, 7);}\n"
    )
    build_debug("shifts.zig", "shifts", "checked")
    observe("checked", b"", 127, b"")
    # A u3 may share its source carrier or narrow from a larger one.
    # Checking against the carrier would accept 8; truncating to it would keep 253.
    for source in ("u8", "u16"):
        for cast, value, status in (("intCast", 7, 7), ("intCast", 8, -signal.SIGILL), ("truncate", 253, 5)):
            Path("low.zig").write_text(
                f"fn low(x:{source}) u3 {{return @{cast}(x);}}\nexport fn bits() usize {{return low({value});}}\n"
            )
            build_debug("low.zig", "bits", "checked")
            observe("checked", b"", status, b"")
    # Make a checked addition overflow in a private function.
    Path("overflow.zig").write_text(
        lines.read_text().replace("total: usize = 0", "total: usize = 0xffffffffffffffff", 1)
    )
    build_debug("overflow.zig", "lines", "proved")
    observe("proved", b"\n", -signal.SIGILL, b"")

    # The continue edge proves i+1 but feeds a new, unbounded counter to
    # the header. The counter must trap on the next increment, not before.
    for n, status in ((3, 255), (4, -signal.SIGILL)):
        Path("counter.zig").write_text(
            "fn tally(n:u32) u32 {var i:u32=0;var hits:u32=0;while(i<n):(i+=1){"
            "if(i==2){hits=0xffffffff;continue;}if(i>0)hits+=1;}return hits;}\n"
            f"export fn probe() usize {{return tally({n});}}\n"
        )
        for mode in ("checked", "proved"):
            build_debug("counter.zig", "probe", mode)
            observe(mode, b"", status, b"")

    # Form addresses without dereferencing them. The last byte fits, the
    # next wraps, and a failed guard must not check an unused address.
    for index, status in ((1, 255), (2, -signal.SIGILL), (3, 19)):
        Path("address.zig").write_text(
            "fn at(s:[]const u8,i:usize) usize {if(i<s.len)return @intFromPtr(&s[i]);return 19;}\n"
            "export fn probe() usize {const p:[*]const u8=@ptrFromInt(0xfffffffffffffffe);"
            f"return at(p[0..3],{index});}}\n"
        )
        build_debug("address.zig", "probe", "proved")
        observe("proved", b"", status, b"")

    # A 3-byte element can start at the last address. Check addition,
    # multiplication, slice bounds and subtraction independently.
    for base, length, cursor, status in (
        (2**64 - 4, 3, 2, 255),
        (2**64 - 4, 3, 3, -signal.SIGILL),
        (1, 2**64 - 1, 2**64 // 3 + 2, -signal.SIGILL),
        (1, 2, 3, -signal.SIGILL),
        (1, 2, 0, -signal.SIGILL),
    ):
        Path("scaled.zig").write_text(
            "fn at(s:[]const [3]u8,i:usize) usize {const j=i-1;if(i==0)return 19;return @intFromPtr(&s[j]);}\n"
            f"export fn probe() usize {{const p:[*]const [3]u8=@ptrFromInt({base});"
            f"return at(p[0..{length}],{cursor});}}\n"
        )
        build_debug("scaled.zig", "probe", "proved")
        observe("proved", b"", status, b"")

    # An overlapping byte loop sees its own earlier writes. Compare all
    # bytes, including the untouched margins, against a streaming model.
    for swap in (False, True):
        body = "const tmp=x.*; x.*=y.*; y.*=tmp;" if swap else "y.*=x.*;"
        Path("stream.zig").write_text(
            lines.read_text().split("fn count(")[0]
            + "fn stream(a:*[24]u8,b:*[24]u8) void {for(a,b) |*x,*y| {"
            + body
            + "}}\n"
            "export fn probe() usize {var buf:[54]u8=undefined;"
            "if(transfer(0,@intFromPtr(&buf),54)!=54)return 1;"
            "stream(buf[buf[0]..][0..24],buf[buf[1]..][0..24]);"
            "return transfer(1,@intFromPtr(&buf),54);}\n"
        )
        build_debug("stream.zig", "probe", "proved")
        for a, b in ((3, 3), (3, 4), (4, 3), (3, 26), (26, 3), (3, 27), (27, 3), (3, 30)):
            data = bytes([a, b, *range(52)])
            expected_bytes = bytearray(data)
            for i in range(24):
                old = expected_bytes[b + i]
                expected_bytes[b + i] = expected_bytes[a + i]
                if swap:
                    expected_bytes[a + i] = old
            observe("proved", data, 54, expected_bytes)

    # The dynamic copy helper must stream forward even when the input and
    # output overlap. Cover both operand orders and an empty view at EOF.
    for dest, src in (("x", "y"), ("y", "x")):
        Path("copy.zig").write_text(
            lines.read_text().split("fn count(")[0]
            + "fn copy(a:[]u8,b:[]u8) void {for(a,b) |*x,*y| {"
            + f"{dest}.*={src}.*;"
            + "}}\nexport fn probe() usize {var buf:[72]u8=undefined;"
            "if(transfer(0,@intFromPtr(&buf),72)!=72)return 1;"
            "copy(buf[buf[0]..][0..buf[2]],buf[buf[1]..][0..buf[2]]);"
            "return transfer(1,@intFromPtr(&buf),72);}\n"
        )
        build_debug("copy.zig", "probe", "proved")
        for a, b, n in ((72, 72, 0), (4, 4, 65), (5, 4, 64), (4, 5, 64), (4, 36, 32), (4, 35, 32)):
            data = bytes([a, b, n, *range(69)])
            expected_bytes = bytearray(data)
            dst, source = (a, b) if dest == "x" else (b, a)
            for i in range(n):
                expected_bytes[dst + i] = expected_bytes[source + i]
            observe("proved", data, 72, expected_bytes)

    # HashMap reads a header before its metadata. A forward address would
    # read another valid element, while an underflow must trap before use.
    Path("previous.zig").write_text(
        lines.read_text().split("fn count(")[0] + "fn previous(p:[*]const u32) usize {return (p-2)[0];}\n"
        "export fn probe() usize {var buf:[1]u8=undefined; if(transfer(0,@intFromPtr(&buf),1)!=1)return 255;"
        "const n=buf[0];"
        "const words=[_]u32{11,23,47,51,67}; if(n==0)return previous(@ptrFromInt(@as(usize,n)+4));"
        "return previous(words[n..].ptr);}\n"
    )
    for mode in ("checked", "proved"):
        build_debug("previous.zig", "probe", mode)
        observe(mode, b"\x02", 11, b"")
        observe(mode, b"\x00", -signal.SIGILL, b"")

    # Form addresses without dereferencing them. A wrapping iteration must
    # trap before its write, but must not suppress any earlier writes.
    Path("paired.zig").write_text(
        lines.read_text().split("fn count(")[0]
        + "fn walk(a:[*]u8,b:[*]u8,n:usize) void {for(a[0..n],b[0..n]) |*x,*y| {"
        "const byte:u8=@truncate(@intFromPtr(x)^@intFromPtr(y)); _=transfer(1,@intFromPtr(&byte),1);}}\n"
        "export fn probe() usize {var buf:[3]u8=undefined; if(transfer(0,@intFromPtr(&buf),3)!=3)return 255;"
        "walk(@ptrFromInt(~@as(usize,buf[0])),@ptrFromInt(~@as(usize,buf[1])),buf[2]);return 0;}\n"
    )
    for mode in ("checked", "proved"):
        build_debug("paired.zig", "probe", mode)
        for a, b in ((0, 0), (0, 3), (5, 2), (1, 7)):
            for n in range(5):
                out = bytearray()
                for i in range(n):
                    if i > a or i > b:
                        break
                    out.append((a - i) ^ (b - i))
                observe(mode, bytes([a, b, n]), 0 if len(out) == n else -signal.SIGILL, out)

    # The first mismatch decides both order and position. A shorter right
    # slice traps only if the comparison actually reaches its end.
    prefix = (
        lines.read_text().split("fn count(")[0] + "const View=struct{bytes:[]const u8};\n"
        "fn compare(a:[]const u8,b:View) usize {for(a,0..) |x,i| {"
        "if(x<b.bytes[i])return LESS; if(x>b.bytes[i])return GREATER;}return 0;}\n"
        "export fn probe() usize {var buf:[68]u8=undefined;"
        "if(transfer(0,@intFromPtr(&buf),68)!=68)return 255;"
        "return compare(buf[2..35][0..buf[0]],.{.bytes=buf[35..][0..buf[1]]});}\n"
    )
    for indexed in (True, False):
        less, greater = ("i+1", "i+100") if indexed else ("7", "2")
        Path("prefix.zig").write_text(prefix.replace("LESS", less).replace("GREATER", greater))
        build_debug("prefix.zig", "probe", "proved")
        for n, m in [(k, k) for k in range(10)] + [
            (4, 0),
            (8, 6),
            (15, 16),
            (16, 16),
            (17, 17),
            (33, 17),
            (33, 32),
            (33, 33),
        ]:
            left = bytes([128]) * 33
            header = bytes([n, m])
            observe("proved", header + left + left, 0 if n <= m else -signal.SIGILL, b"")
            for i in range(min(n, m)):
                right = left[:i] + bytes([255]) + bytes(32 - i)
                observe("proved", header + left + right, i + 1 if indexed else 7, b"")
                observe("proved", header + right + left, i + 100 if indexed else 2, b"")

    # The same index after a scan can be in range or at the end. Even
    # on exhaustion the write must happen before the second access traps.
    Path("scan.zig").write_text(
        lines.read_text().split("fn count(")[0]
        + "fn scan(s:[]const u8) usize {var i:usize=0; while(i<s.len and s[i]=='0') i+=1;"
        ' _=transfer(1,@intFromPtr("!"),1); return s[i];}\n'
        "export fn probe() usize {var buf:[2]u8=undefined;"
        "const n=transfer(0,@intFromPtr(&buf),2);return scan(buf[0..n]);}\n"
    )
    for mode in ("checked", "proved"):
        build_debug("scan.zig", "probe", mode)
        for data, status in ((b"", -signal.SIGILL), (b"00", -signal.SIGILL), (b"0x", ord("x"))):
            observe(mode, data, status, b"!")

    # Three batches reach exactly 255. Check both the total's overflow
    # and a counter that can overflow independently of a wrapping total.
    for n, update, limit, status in (
        (85, "+=", 85, 255),
        (86, "+=", 85, -signal.SIGILL),
        (86, "+%=", 86, -signal.SIGILL),
    ):
        Path("batches.zig").write_text(
            "fn tally(n:u8) u8 {var total:u8=0;var hits:u8=0;var left:u8=3;"
            f"while(left!=0){{left-=1;total{update}n;var i:u8=0;"
            f"while(i<n):(i+=1){{if(i<{limit}) hits+=1;}}}}return hits;}}\n"
            f"export fn batches() usize {{return tally({n});}}\n"
        )
        build_debug("batches.zig", "batches", "proved")
        observe("proved", b"", status, b"")

    # Records of 9 to 16 bytes travel in two registers, or on the stack when
    # two are not free. The tail then still takes R9. Each export spells out
    # the layout of its extern.
    for elem, count, high in (("u8", 9, "u8"), ("u16", 5, "u16"), ("u32", 3, "u32"), ("u64", 2, "u64")):
        size = int(elem[1:]) // 8
        data = bytes(range(129, 129 + size * count))
        words = [int.from_bytes(data[i : i + size], "little") for i in range(0, len(data), size)]
        for before in (0, 4, 5, 6):
            words_in, tail_in = f"lo: u64, hi: {high}", "tail: u64"
            slots = f"{tail_in}, {words_in}" if before == 5 else f"{words_in}, {tail_in}"
            Path("records.zig").write_text(
                f"const R = extern struct {{ a: [{count}]{elem} }};\n"
                f"extern fn probe({'u64, ' * before}R, u64) u64;\n"
                f"const callee = struct {{ export fn probe({''.join(f'p{i}: u64, ' for i in range(before))}"
                f"{slots}) u64 {{\n"
                + "".join(f"if (p{i} != {i + 40}) return 1;\n" for i in range(before))
                + f"if (lo != {int.from_bytes(data[:8], 'little')} or tail != 99) return 2;\n"
                "return @as(u8, @truncate(hi)); } };\ncomptime { _ = callee; }\n"
                f"export fn records() usize {{ const r: R = .{{ .a = .{{ {', '.join(map(str, words))} }} }};\n"
                f"return probe({''.join(f'{i + 40}, ' for i in range(before))}r, 99); }}\n"
            )
            for mode in ("debug", "checked", "proved"):
                build_debug("records.zig", "records", mode)
                observe(mode, b"", data[8], b"")

    # The hidden result takes RDI and MEMORY words follow all six registers.
    # The result overwrites its own argument, which was copied before the call.
    Path("hidden.zig").write_text(
        "const R = extern struct { a: u64, b: u64, c: u64 };\n"
        "extern fn probe(u64, R, u64, u64, u64, u64, u8) R;\n"
        "const callee = struct { export fn probe(out: *R, p: u64, q: u64, r: u64, s: u64, t: u64, a: u64, b: u64, c: u64, u: u8) *R {\n"
        "out.* = .{ .a = p + 2 * q + 3 * r, .b = 4 * s + 5 * t, .c = 6 * a + 7 * b + 8 * c + u };\nreturn out; } };\n"
        "comptime { _ = callee; }\n"
        "fn mix(n: u64) u64 { var x = R{ .a = n, .b = 2, .c = 3 }; x = probe(1, x, 2, 3, 4, 5, 9); return x.a + x.b + x.c; }\n"
        "export fn hidden() usize { return mix(4); }\n"
    )
    for mode in ("debug", "checked", "proved"):
        build_debug("hidden.zig", "hidden", mode)
        observe(mode, b"", (1 + 4 + 9) + (16 + 25) + (24 + 14 + 24 + 9), b"")

    # 65535 squares of 255 end exactly at the largest u32, or one past it.
    for seed, status in ((33553920, 0), (33553921, -signal.SIGILL)):
        Path("squares.zig").write_text(
            "fn row(a:[*]const u8,b:[*]const u8,n:u16) u32 "
            f"{{var i:u16=0;var s:u32={seed};while(i<n):(i+=1){{"
            "const d=@as(i32,a[i])-@as(i32,b[i]);s+=@intCast(d*d);}return s;}\n"
            "export fn squares() usize {var a:[65535]u8=undefined;var b:[65535]u8=undefined;"
            "for(&a,&b,0..)|*x,*y,i|{x.*=if(i%2==0)255 else 0;y.*=255-x.*;}"
            "return @intFromBool(row(&a,&b,65535)!=0xffff_ffff);}\n"
        )
        for mode in ("checked", "flags", "proved"):
            build_debug("squares.zig", "squares", mode)
            observe(mode, b"", status, b"")

    verify_spans(build_debug)

    # Signed division must trap before LLVM sees either invalid operand pair.
    for divisor, status in ((0, -signal.SIGILL), (-1, -signal.SIGILL), (3, 214)):
        Path("quotient.zig").write_text(
            "fn divide(a:i8,b:i8) u8 {return @bitCast(@divTrunc(a,b));}\n"
            f"export fn quotient() usize {{return divide(-128,{divisor});}}\n"
        )
        build_debug("quotient.zig", "quotient", "checked")
        observe("checked", b"", status, b"")

    # Two relocations alias the same backing array. Check both directions,
    # exactly touching ranges, empty copies and unequal lengths.
    for dst, src, n, m, status in (
        (2, 0, 2, 2, 41),
        (0, 2, 2, 2, 43),
        (0, 0, 0, 0, 41),
        (1, 0, 2, 2, -signal.SIGILL),
        (0, 1, 2, 2, -signal.SIGILL),
        (0, 2, 1, 2, -signal.SIGILL),
    ):
        Path("copies.zig").write_text(
            "const Views = struct { a: []u8, b: []u8 };\n"
            "var buf: [4]u8 = .{41,42,43,44};\n"
            "var views: Views = .{ .a = &buf, .b = &buf };\n"
            "fn copy(d:usize,s:usize,n:usize,m:usize) usize {\n"
            "    @memcpy(views.a[d..][0..n], views.b[s..][0..m]); return buf[d];\n"
            "}\n"
            f"export fn copies() usize {{return copy({dst},{src},{n},{m});}}\n"
        )
        build_debug("copies.zig", "copies", "proved")
        observe("proved", b"", status, b"")

    samples = (
        b"",
        b"\x00\r\nlast",
        b"\n" * 9,
        b"\n" * 10,
        b"\n" * 10000,
        rng.randbytes(32769).translate(bytes([10, 0]) * 128),
        b"x" * 16383 + b"\n\n",
        rng.randbytes(100007),
    )
    # Both compilers read the same unedited module, including its tests.
    adler = Path("adler.zig")
    shutil.copyfile(HERE / adler, adler)
    shutil.copyfile(ROOT / "upstream/lib/std/hash/Adler32.zig", "Adler32.zig")
    print("Adler32.zig SHA256", hashlib.sha256(Path("Adler32.zig").read_bytes()).hexdigest())
    payload = rng.randbytes(100007)
    for source, modes in ((match, MODES), (lines, ("checked", "flags", "proved")), (adler, ("checked", "proved"))):
        for name in ("debug", *modes):
            build_debug(source, source.stem, name)
            if source == match:
                observe(name, b"", 0, b"")
                observe(name, b"".join(records), 0, expected)
                observe(name, records[0] + records[1][:-1], 2, expected[:8])
            elif source == adler:
                # Regular files keep reads at the requested boundaries.
                for n in (0, 1, 2, 15, 16, 17, 5551, 5552, 5553, 16383, 16384, 16385, len(payload)):
                    Path("input").write_bytes(payload[:n])
                    with open("input", "rb") as stream:
                        observe(name, None, 0, struct.pack("<I", zlib.adler32(payload[:n])), stdin=stream)
                sample = b"\xff" * 5553
                observe(name, sample, 0, struct.pack("<I", zlib.adler32(sample)))
            else:
                for sample in samples:
                    observe(name, sample, 0, str(sample.count(b"\n")).encode() + b"\n")
            verify_io_errors(name, records[0])
        print(f"Debug: {source.name} agreed with independent output and I/O statuses", flush=True)


def workload(source):
    if source.stem in ("lines", "adler"):
        rng = random.Random(SEED)
        with open("records", "wb") as stream:
            stream.writelines(rng.randbytes(1024 * 1024) for _ in range(64))
        with open("records", "rb") as stream:
            if source.stem == "adler":
                checksum = zlib.adler32(stream.read())
                print(f"64 MiB, zlib.adler32: {checksum:08x}")
                return struct.pack("<I", checksum)
            expected = subprocess.check_output(["wc", "-l"], stdin=stream)
        print("64 MiB, wc -l:", expected.decode().strip())
        return expected
    rng = random.Random(SEED)
    records = bytearray()
    expected = bytearray()
    for _ in range(384):
        signal = rng.randbytes(4096)
        pos = rng.randrange(3841)
        template = bytearray(signal[pos : pos + 256])
        for i in range(0, 256, 8):
            template[i] ^= 1
        # The planted window scores 32. Prove every other window loses
        # using just the first four nonnegative terms, else search fully.
        for i in range(3841):
            if i != pos and sum((template[j] - signal[i + j]) ** 2 for j in range(4)) <= 32:
                pos = reference(template + signal)
                break
        records.extend(template + signal)
        expected.extend(struct.pack("<Q", pos))
    Path("records").write_bytes(records)
    print("384 records, expected stdout SHA256", hashlib.sha256(expected).hexdigest())
    return expected


def benchmark(opt, llc, rounds, source, expected=None):
    cpu = min(os.sched_getaffinity(0))
    os.sched_setaffinity(0, {cpu})
    print(f"x86-64-v2, CPU {cpu}, seed {SEED}, {rounds} rounds; wall ms median [Q1, Q3]")
    print(source.name)
    if expected is None:
        expected = workload(source)
    imports = imports_for(source)
    entry = HERE / ("argv.s" if source.stem == "tail" else "start.s")
    runtime = [HERE / "memset.s"] if source.stem == "paths" else []
    if source.stem == "tail":
        runtime = [HERE / "strings.s"]
    fast = ("-OReleaseFast", "-fstrip")
    # Replay starts at bitcode. Capture pre-optimization bitcode
    # outside stock timings, which must not pay for the extra output.
    run(*zig_object(source, *fast), "--verbose-llvm-bc=raw.bc", "-femit-bin=capture.o")
    modes = MODES if source.stem == "match" else ("checked", "flags", "proved")
    names = ["zig", "zig-no-unwind", *modes, "proved-scalar", "replay", "replay-scalar"]
    if source.stem == "tail":
        names = ["zig", "replay", "checked", "proved"]
    builds = {n: [] for n in names}
    times = {n: [] for n in names}
    rng = random.Random(SEED)
    for iteration in range(rounds + 1):
        for name in rng.sample(names, len(names)):
            replay = name.startswith("replay")
            if iteration and replay and source.stem != "tail":
                continue
            with tempfile.TemporaryDirectory(dir=".") as tmp:
                obj = Path(tmp) / "app.o"
                start = time.perf_counter_ns()
                run("as", entry, *runtime, "-o", "start.o")
                if name.startswith("zig"):
                    unwind = ["-fno-unwind-tables"] if name == "zig-no-unwind" else []
                    run(*zig_object(source, *fast, *unwind), "--cache-dir", tmp, f"-femit-bin={obj}")
                else:
                    if not replay:
                        run("bin/emit-program", source, name.removesuffix("-scalar"), "app.ll", *imports)
                    flags = ["-vectorize-loops=0"] if name.endswith("-scalar") else []
                    run(opt, "-O3", CPU, *flags, "raw.bc" if replay else "app.ll", "-o", "opt.bc")
                    run(llc, "-O3", CPU, "-filetype=obj", "opt.bc", "-o", obj)
                run("ld", "-s", f"--defsym=entry={source.stem}", "start.o", obj, "-o", name)
                elapsed = time.perf_counter_ns() - start
                if iteration:
                    builds[name].append(elapsed / 1e6)
        for name in rng.sample(names, len(names)):
            with open("records", "rb") as stream:
                start = time.perf_counter_ns()
                output = subprocess.check_output([f"./{name}"], stdin=stream, timeout=20)
                elapsed = time.perf_counter_ns() - start
            if output != expected:
                raise SystemExit(f"{name}: wrong stdout")
            if iteration:
                times[name].append(elapsed / 1e6)

    def summary(samples):
        if not samples:
            return "n/a"
        q1, median, q3 = statistics.quantiles(samples, method="inclusive")
        return f"{median:.2f} [{q1:.2f}, {q3:.2f}]"

    print("variant         ELF bytes  .text bytes  build ms (replay: from BC)  run ms")
    for name in names:
        sections = subprocess.check_output(["size", "-A", name], text=True).splitlines()
        text = next(line.split()[1] for line in sections if line.startswith(".text "))
        print(f"{name:15} {Path(name).stat().st_size:9} {text:12}  {summary(builds[name]):27} {summary(times[name])}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--benchmark", action="store_true")
    project = parser.add_mutually_exclusive_group()
    project.add_argument("--main", action="store_true", help="verify stock zig init using Linux startup and LLD 23")
    project.add_argument("--globlin", type=Path, help="run only the path workload with this globlin src/glob.zig")
    project.add_argument("--livia", type=Path, help="run only Livia's user/wc.zig")
    project.add_argument("--tail", type=Path, help="run Livia's user/tail.zig on stdin")
    parser.add_argument("--rounds", type=int, default=11)
    args = parser.parse_args()
    if args.main and args.benchmark:
        parser.error("--main is a Debug check only")
    if args.rounds < 2 or (platform.system(), platform.machine()) != ("Linux", "x86_64"):
        parser.error("need x86_64 Linux and at least two rounds")
    if subprocess.check_output(["zig", "version"], text=True).strip() != "0.17.1":
        parser.error("need Zig 0.17.1")
    os.environ["ZIG_DEBUG_CMD"] = "1"
    opt, llc = llvm("opt"), llvm("llc")
    globlin = args.globlin.resolve() if args.globlin else None
    livia = args.livia.resolve() if args.livia else None
    tail = args.tail.resolve() if args.tail else None
    (ROOT / ".zig-cache").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT / ".zig-cache") as directory:
        os.chdir(directory)
        expected = verify(opt, llc, globlin, livia, tail, args.main)
        if args.benchmark and tail:
            benchmark(opt, llc, args.rounds, Path("tail.zig"), expected)
        elif args.benchmark and livia:
            benchmark(opt, llc, args.rounds, Path("livia.zig"), expected)
        elif args.benchmark and globlin:
            benchmark(opt, llc, args.rounds, Path("paths.zig"), expected)
        elif args.benchmark:
            for source in (Path("adler.zig"), HERE / "match.zig", HERE / "lines.zig"):
                benchmark(opt, llc, args.rounds, source)


if __name__ == "__main__":
    main()
