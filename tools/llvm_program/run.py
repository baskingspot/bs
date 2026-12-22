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
    if not re.search(r"LLVM version 23\.", version):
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


def verify(opt, llc, globlin):
    work = Path.cwd()
    subprocess.run(["zig", "build", "test-bs2-llvm-program", "--prefix", work], cwd=ROOT, check=True)
    run("as", HERE / "start.s", "-o", "start.o")
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))

    def build_debug(source, entry, mode):
        if mode == "debug":
            run("zig", "build-obj", source, *ZIG_FLAGS, "-ODebug", "-femit-bin=debug.o")
            # Debug panic support references libc. Neither production build needs it.
            run("cc", "-nostartfiles", "-no-pie", f"-Wl,--defsym=entry={entry}", "start.o", "debug.o", "-o", mode)
        else:
            run("bin/emit-program", source, mode, "app.ll", *([ROOT / "upstream/lib/std"] if globlin else []))
            run(opt, "-passes=verify", "-disable-output", "app.ll")
            run(llc, "-O0", CPU, "-filetype=obj", "app.ll", "-o", "app.o")
            run("ld", f"--defsym=entry={entry}", "start.o", "app.o", "-o", mode)

    if globlin:
        return verify_paths(globlin, build_debug)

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
    # Make a checked addition overflow in a private function.
    Path("overflow.zig").write_text(
        lines.read_text().replace("total: usize = 0", "total: usize = 0xffffffffffffffff", 1)
    )
    build_debug("overflow.zig", "lines", "proved")
    observe("proved", b"\n", -signal.SIGILL, b"")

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
    std_dir = [ROOT / "upstream/lib/std"] if source.stem == "paths" else []
    runtime = [HERE / "memset.s"] if source.stem == "paths" else []
    fast = ("zig", "build-obj", source, *ZIG_FLAGS, "-OReleaseFast", "-fstrip")
    # Replay is a runtime control only. Capture pre-optimization bitcode
    # outside stock timings, which must not pay for the extra output.
    run(*fast, "--verbose-llvm-bc=raw.bc", "-femit-bin=capture.o")
    modes = MODES if source.stem == "match" else ("checked", "flags", "proved")
    names = ["zig", "zig-no-unwind", *modes, "proved-scalar", "replay", "replay-scalar"]
    builds = {n: [] for n in names}
    times = {n: [] for n in names}
    rng = random.Random(SEED)
    for iteration in range(rounds + 1):
        for name in rng.sample(names, len(names)):
            replay = name.startswith("replay")
            if iteration and replay:
                continue
            with tempfile.TemporaryDirectory(dir=".") as tmp:
                obj = Path(tmp) / "app.o"
                start = time.perf_counter_ns()
                run("as", HERE / "start.s", *runtime, "-o", "start.o")
                if name.startswith("zig"):
                    unwind = ["-fno-unwind-tables"] if name == "zig-no-unwind" else []
                    run(*fast, *unwind, "--cache-dir", tmp, f"-femit-bin={obj}")
                else:
                    if not replay:
                        run("bin/emit-program", source, name.removesuffix("-scalar"), "app.ll", *std_dir)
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

    print("variant         ELF bytes  .text bytes  full build ms               run ms")
    for name in names:
        sections = subprocess.check_output(["size", "-A", name], text=True).splitlines()
        text = next(line.split()[1] for line in sections if line.startswith(".text "))
        print(f"{name:15} {Path(name).stat().st_size:9} {text:12}  {summary(builds[name]):27} {summary(times[name])}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--benchmark", action="store_true")
    parser.add_argument("--globlin", type=Path, help="run only the path workload with this globlin src/glob.zig")
    parser.add_argument("--rounds", type=int, default=11)
    args = parser.parse_args()
    if args.rounds < 2 or (platform.system(), platform.machine()) != ("Linux", "x86_64"):
        parser.error("need x86_64 Linux and at least two rounds")
    if subprocess.check_output(["zig", "version"], text=True).strip() != "0.17.1":
        parser.error("need Zig 0.17.1")
    os.environ["ZIG_DEBUG_CMD"] = "1"
    opt, llc = llvm("opt"), llvm("llc")
    globlin = args.globlin.resolve() if args.globlin else None
    (ROOT / ".zig-cache").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT / ".zig-cache") as directory:
        os.chdir(directory)
        expected = verify(opt, llc, globlin)
        if args.benchmark and globlin:
            benchmark(opt, llc, args.rounds, Path("paths.zig"), expected)
        elif args.benchmark:
            for source in (Path("adler.zig"), HERE / "match.zig", HERE / "lines.zig"):
                benchmark(opt, llc, args.rounds, source)


if __name__ == "__main__":
    main()
