"""Check KiBi commands against Debug. Only --benchmark builds production binaries."""

import argparse
import hashlib
import os
import random
import shutil
import statistics
import subprocess
import tempfile
import time
from pathlib import Path

from run import CPU, HERE, ROOT, SEED, ZIG_FLAGS, llvm, run

ZIG = ("zig", "build-obj", *ZIG_FLAGS, "--dep", "kibi", "-Mroot=seq.zig", "-Mkibi=kibi.zig")
HASHES = {
    "seq": "1f7216524f794eaf62155bb4cc1bbab436a852198770395b80cfafed447f79ef",
    "basename": "adc33aa3acf2fa09c759edf2a09c3f91d0675699abd45b391e21327497bcb4fb",
    "sort": "5d738dfd5b34250f1bdbe22f4ba19a47a081055fa134069340836dcd097f75ab",
}


def prepare(repo, command):
    app = (repo / f"os/bin/{command}.zig").read_bytes()
    if hashlib.sha256(app).hexdigest() != HASHES[command]:
        raise SystemExit(f"wrong KiBi {command} revision")
    Path("app.zig").write_bytes(app)
    adapters = ("process.zig", "errno.zig", "wasi.zig")
    manifest = hashlib.sha256()
    for path in sorted((repo / "os/lib/kibi").glob("*.zig")):
        if path.name in adapters:
            continue
        data = path.read_bytes()
        manifest.update(path.name.encode() + b"\0" + hashlib.sha256(data).digest())
        Path(path.name).write_bytes(data)
    if manifest.hexdigest() != "0ff43a19316b2794b6e595c0820c60bb83a0e581325faa2bf0975bc123ceca16":
        raise SystemExit("wrong KiBi library revision")
    if command == "sort":
        adapters += ("fs.zig", "memory.zig")
    for source in ("seq.zig", *adapters):
        shutil.copy(HERE / source, source)


def execute(name, args, stdout=subprocess.PIPE, *, stdin=None, data=None, timeout=10):
    result = subprocess.run(
        args,
        executable=f"./{name}",
        stdin=stdin,
        input=data,
        stdout=stdout,
        stderr=subprocess.PIPE,
        timeout=timeout,
        check=False,
    )
    if result.returncode < 0:
        raise RuntimeError((name, args[:4], result.returncode))
    return result.returncode, result.stdout, result.stderr


def verify(repo, command, opt, llc):
    run("as", HERE / "argv.s", "-o", "start.o")
    prepare(repo, command)
    run(*ZIG, "-ODebug", "-femit-bin=d.o")
    run("cc", "-nostartfiles", "-no-pie", "start.o", "d.o", "-o", "debug")
    modes = []
    for mode in ("checked", "proved"):
        run("bin/emit-program", "seq.zig", mode, "app.ll", "--dep=kibi")
        run(opt, "-passes=verify", "-disable-output", "app.ll")
        run(llc, "-O0", CPU, "-filetype=obj", "app.ll", "-o", "app.o")
        run("ld", "start.o", "app.o", "-o", mode)
        modes.append(mode)
        # Optimize the same Debug IR, keeping all source-level safety checks.
        run(opt, "-O3", CPU, "app.ll", "-o", "opt.bc")
        run(llc, "-O3", CPU, "-filetype=obj", "opt.bc", "-o", "app.o")
        run("ld", "start.o", "app.o", "-o", mode + "-opt")
        modes.append(mode + "-opt")
    if command == "sort":
        cases = sort_cases()
    else:
        cases = [(args, None, None) for args in (seq_cases() if command == "seq" else basename_cases())]
    for case, data, answer in cases:
        args = [command, *case]
        expected = execute("debug", args, data=data)
        if answer is not None and expected != (0, answer, b""):
            raise RuntimeError(("Debug oracle mismatch", args[:4]))
        for name in modes:
            if execute(name, args, data=data) != expected:
                raise RuntimeError((name, args[:4], expected))
    with open("/dev/full", "wb") as full:
        for name in ("debug", *modes):
            args = [command, "-" if command == "sort" else "5000"]
            if execute(name, args, full, data=b"a\n" * 2500 if command == "sort" else None) != (0, None, b""):
                raise RuntimeError(f"{name}: write failure mismatch")
    print(
        len(cases), "Debug argv cases plus /dev/full agree; functions:", Path("app.ll").read_text().count("\ndefine ")
    )


def numeric_sort(count):
    rng = random.Random(SEED)
    rows = []
    first = {}
    for i in range(count):
        cents = rng.randrange(-25000, 25001)
        row = f"row{i:06}:{cents / 100:.2f}{'0' * (i % 3)}:x\n".encode()
        rows.append(row)
        first.setdefault(cents, row)
    return ["-nu", "-t:", "-k2,2"], b"".join(rows), b"".join(first[k] for k in sorted(first))


def sort_cases():
    cases = [
        ([], b"", b""),
        (["-"], b"z\n\xff\n\n\x00a", b"\n\x00a\nz\n\xff\n"),
        (["-bfru"], b" Z\nz\nA\na\n", b" Z\nA\n"),
        (["-n", "-k2,2"], b"x -0\ny -.5\nz 0.02\na\n", b"y -.5\na\nx -0\nz 0.02\n"),
        (["-k0"], b"", None),
        (["-t"], b"", None),
        (["missing"], b"", None),
        (["-o", "out"], b"a", None),
        ([], b"\n" * (262144 + 1), None),
        ([], b"x" * (4 * 1024 * 1024), None),
        numeric_sort(8193),
    ]
    rng = random.Random(SEED)
    for n in (1, 2, 3, 7, 8, 9, 31, 32, 33, 8191, 8192, 8193):
        rows = [rng.randbytes(12).replace(b"\n", b".") + b"\n" for _ in range(n)]
        cases.append(([], b"".join(rows), b"".join(sorted(rows))))
    return cases


def basename_cases():
    cases = [
        [],
        ["-a"],
        ["-s"],
        ["-x"],
        ["a", "b", "c"],
        ["--", "-s"],
        ["", ""],
        ["a/b", "b"],
        ["-as.txt", "//", "", "a/b.txt///", ".txt", "λ.txt", "a\nb.txt"],
        ["-s", "", "abc"],
    ]
    cases.extend([["x" * n] for n in (4095, 4096, 4097, 65526, 65527)])
    cases.extend([["-a", *(["x"] * n)] for n in (4094, 4095)])
    rng = random.Random(SEED)
    for _ in range(100):
        paths = ["".join(rng.choices("ab./ /λ", k=rng.randrange(40))) for _ in range(12)]
        cases.append(["-s", rng.choice(["b", ".", "ab", "λ"]), *paths])
    return cases


def seq_cases():
    cases = [
        line.split()
        for line in (
            "",
            "5",
            "0",
            "-w 8 11",
            "-- -2 2",
            "5 -2 -3",
            "-s 4",
            "-x",
            "1 2 3 4",
            "1 0 3",
            "1..2",
            ".",
            "1e5",
            "-ws: -1.00 .25 2.38",
            "-w -5 1 -2.9",
            "-w 1 1.9",
            "+.1 .1 .3333333333",
            "0 .000000001 .000000003",
            "9223372036854775806 9223372036854775807",
            "-9223372036854775807 -2 -9223372036854775807",
            "9223372036854775808",
            "99999999999999999999",
            "999999999999999999 0.01 1",
            "5000",
        )
    ]
    cases += [["-s", s, "4"] for s in ("", "λ ", "x" * 4096, "y" * 4101)]
    cases.append(["1"] * 4096)
    cases.extend([["-s", "z" * n, "2"] for n in (65526, 65527)])
    rng = random.Random(SEED)
    for _ in range(100):
        cases.append(
            ["-w", "-s,", str(rng.randrange(-50, 51)), rng.choice(["-1.25", ".5", "2"]), str(rng.randrange(-50, 51))]
        )
    return cases


def benchmark(command, opt, llc, rounds):
    cpu = min(os.sched_getaffinity(0))
    os.sched_setaffinity(0, {cpu})
    data = None
    if command == "sort":
        args, data, output_bytes = numeric_sort(100003)
        workload = [command, *args]
        Path("input").write_bytes(data)
        print("stdin", len(data), "rows", data.count(b"\n"), "unique", output_bytes.count(b"\n"))
    elif command == "basename":
        paths = sorted(p.relative_to(ROOT / "upstream") for p in (ROOT / "upstream/lib").rglob("*.zig"))
        if not paths:
            raise SystemExit("need upstream/lib for the basename workload")
        workload = [command, "-s", ".zig", *map(str, paths)]
        output_bytes = "".join(p.stem + "\n" for p in paths).encode()
    else:
        workload = [command, "-w", "-s,", "-125000.00", ".25", "124999.75"]
        # Quarter steps are exact in binary. The widest number includes the minus sign.
        numbers = ",".join(f"{i / 4:010.2f}" for i in range(-500000, 500000))
        output_bytes = (numbers + "\n").encode()
    expected = execute("debug", workload, data=data)
    if expected != execute("proved", workload, data=data) or expected != (0, output_bytes, b""):
        raise RuntimeError("Debug workload mismatch")
    print("CPU", cpu, "stdout", len(expected[1]), hashlib.sha256(expected[1]).hexdigest())
    rng = random.Random(SEED)
    # Replay Zig's pre-optimization bitcode through the same LLVM tools as bs2.
    # Capture outside build timing; replay is a runtime control only.
    fast = (*ZIG[:2], "-OReleaseFast", "-fstrip")
    run(*fast, *ZIG[2:], "--verbose-llvm-bc=raw.bc", "-femit-bin=capture.o")
    names = ["ReleaseFast", "checked", "proved", "replay"]
    builds = {n: [] for n in names}
    runs = {n: [] for n in names}
    for iteration in range(rounds + 1):
        for name in rng.sample(names, len(names)):
            with tempfile.TemporaryDirectory(dir=".") as tmp:
                start = time.perf_counter_ns()
                run("as", HERE / "argv.s", HERE / "strings.s", "-o", "start.o")
                if name == "ReleaseFast":
                    run(*fast, "--cache-dir", tmp, *ZIG[2:], "-femit-bin=app.o")
                else:
                    if name != "replay":
                        run("bin/emit-program", "seq.zig", name, "app.ll", "--dep=kibi")
                    run(opt, "-O3", CPU, "raw.bc" if name == "replay" else "app.ll", "-o", "opt.bc")
                    run(llc, "-O3", CPU, "-filetype=obj", "opt.bc", "-o", "app.o")
                run("ld", "-s", "start.o", "app.o", "-o", name)
                build = time.perf_counter_ns() - start
            with tempfile.TemporaryFile(dir=".") as output, open("input" if data else os.devnull, "rb") as source:
                # Timed waitpid polling can add a millisecond to a sub-ms command.
                start = time.perf_counter_ns()
                status, _, err = execute(name, workload, output, stdin=source, timeout=None if iteration else 10)
                elapsed = time.perf_counter_ns() - start
                output.seek(0)
                if (status, output.read(), err) != expected:
                    raise RuntimeError(f"{name}: workload mismatch")
            if iteration:
                if name != "replay":
                    builds[name].append(build / 1e6)
                runs[name].append(elapsed / 1e6)

    def summary(samples):
        if not samples:
            return "n/a"
        q1, median, q3 = statistics.quantiles(samples, method="inclusive")
        return f"{median:.2f} [{q1:.2f}, {q3:.2f}]"

    print(rounds, "rounds: variant, ELF bytes, build ms and run ms median [Q1, Q3]")
    for name in names:
        print(name, Path(name).stat().st_size, summary(builds[name]), summary(runs[name]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("repo", type=Path)
    parser.add_argument("--app", choices=HASHES, default="seq")
    parser.add_argument("--benchmark", action="store_true")
    parser.add_argument("--rounds", type=int, default=11)
    args = parser.parse_args()
    if args.rounds < 2 or subprocess.check_output(["zig", "version"], text=True).strip() != "0.17.1":
        parser.error("need Zig 0.17.1 and at least two rounds")
    repo = args.repo.resolve()
    os.environ["ZIG_DEBUG_CMD"] = "1"
    opt, llc = llvm("opt"), llvm("llc")
    (ROOT / ".zig-cache").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT / ".zig-cache") as work:
        run("zig", "build", "test-bs2-llvm-program", "--prefix", work)
        os.chdir(work)
        verify(repo, args.app, opt, llc)
        if args.benchmark:
            benchmark(args.app, opt, llc, args.rounds)


if __name__ == "__main__":
    main()
