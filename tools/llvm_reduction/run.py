"""Verify bs2 reductions in Debug, then optionally measure the production LLVM pipeline."""

import argparse
import os
import platform
import random
import re
import resource
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
MODES = ("checked", "unchecked", "flags", "proved")
CPU = "-mcpu=x86-64-v2"
SEED = 430


def zig_object(source):
    return ("zig", "build-obj", HERE / source, "-fllvm", "-mcpu=x86_64_v2")


def llvm(name):
    path = shutil.which(f"{name}-23") or shutil.which(name)
    if not path:
        sys.exit(f"Need LLVM 23 {name} on PATH")
    version = subprocess.check_output([path, "--version"], text=True)
    if not re.search(r"LLVM version 23\.", version):
        sys.exit(f"Expected LLVM 23 from {path}")
    print(path, version.splitlines()[0])
    return path


def verify(opt, llc):
    work = Path.cwd()
    subprocess.run(["zig", "build", "test-bs2-reduction", "--prefix", work], cwd=ROOT, check=True)
    subprocess.run([work / "bin/emit-reduction"], check=True)
    subprocess.run([*zig_object("dot.zig"), "-ODebug", "-femit-bin=debug.o"], check=True)
    subprocess.run([*zig_object("distance.zig"), "-ODebug", "-femit-bin=row.o"], check=True)
    subprocess.run(["objcopy", "--redefine-sym", "kernel=ssd_zig", "row.o"], check=True)
    objects = ["debug.o", "row.o"]
    for name in (*MODES, "exact", "over", "trapmul", "trapadd", *(f"ssd_{m}" for m in MODES)):
        obj = f"debug-{name}.o"
        subprocess.run([opt, "-passes=verify", "-disable-output", f"{name}.ll"], check=True)
        subprocess.run([llc, "-O0", CPU, "-filetype=obj", f"{name}.ll", "-o", obj], check=True)
        subprocess.run(["objcopy", "--redefine-sym", f"kernel={name}", obj], check=True)
        objects.append(obj)
    subprocess.run(["zig", "cc", "-O0", "-g", "-no-pie", HERE / "debug.c", *objects, "-o", "debug"], check=True)
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))  # The overflow cases deliberately trap.
    subprocess.run(["./debug"], check=True)


def measure(labels, rounds, sample):
    rng = random.Random(SEED)
    results = {name: [] for name in labels}
    for i in range(rounds + 1):
        for name in rng.sample(list(labels), len(labels)):
            values = sample(name)
            if i:  # one warmup per variant
                results[name].append(values)
    for name, samples in results.items():
        row = []
        for column in zip(*samples, strict=True):
            q1, median, q3 = statistics.quantiles(column, method="inclusive")
            row.append(f"{median:.3f} [{q1:.3f}, {q3:.3f}]")
        print(f"{name:12}", *row, sep="  ", flush=True)


def benchmark(opt, llc, rounds, source):
    distance = source == "distance.zig"
    prefix = "ssd_" if distance else ""
    inputs = {name: f"{prefix}{name}.ll" for name in MODES}
    print(source, flush=True)
    for mode in ("Fast", "Safe"):
        raw = f"{mode}.input"
        subprocess.run(
            [*zig_object(source), f"-ORelease{mode}", "-fstrip", f"-femit-bin={mode}.o", f"--verbose-llvm-bc={raw}"],
            check=True,
        )
        inputs[f"replay-{mode}"] = raw
    # Zig 0.17.1 disables loop vectorization even in ReleaseFast.
    inputs["scalar-Fast"] = inputs["replay-Fast"]

    # Upstream bitcode can carry unknown negative CPU features. Report each once.
    seen = set()

    def invoke(*cmd):
        start = time.perf_counter_ns()
        result = subprocess.run(cmd, stderr=subprocess.PIPE, text=True, check=False)
        wall = (time.perf_counter_ns() - start) / 1e6
        if result.returncode:
            print(result.stderr, file=sys.stderr)
            result.check_returncode()
        for line in result.stderr.splitlines():
            if line not in seen and "-time-passes" not in cmd:
                print(line, file=sys.stderr)
                seen.add(line)
        return wall, result.stderr

    def compile_module(name):
        # Instrument a separate run so the pass timers don't inflate wall times.
        vectorizer = ("-vectorize-loops=0",) if name == "scalar-Fast" else ()
        args = (opt, "-O3", CPU, *vectorizer, inputs[name])
        opt_ms, _ = invoke(*args, "-o", f"{name}.bc")
        llc_ms, _ = invoke(llc, "-O3", CPU, "-filetype=obj", f"{name}.bc", "-o", f"{name}.o")
        _, report = invoke(*args, "-time-passes", "-disable-output")
        passes = report.split("Pass execution timing report", 1)[1]
        seconds = passes.split("Total Execution Time:", 1)[1].split()[0]
        return float(seconds) * 1000, opt_ms, llc_ms

    cpu = min(os.sched_getaffinity(0))
    os.sched_setaffinity(0, {cpu})
    print(f"x86-64-v2, CPU {cpu}, seed {SEED}, {rounds} rounds, median [Q1, Q3] ms", flush=True)
    print("module        opt pass CPU             opt wall                 llc wall", flush=True)
    measure(inputs, rounds, compile_module)

    defines = ["-DSSD"] if distance else []
    subprocess.run(["cc", "-O3", "-march=x86-64-v2", *defines, "-c", HERE / "search.c"], check=True)
    names = [*inputs, "Fast", "Safe"]
    for name in names:
        subprocess.run(["zig", "cc", "-no-pie", "search.o", f"{name}.o", "-o", f"app-{name}"], check=True)
        symbols = subprocess.check_output(["nm", "-S", "-t", "d", f"{name}.o"], text=True)
        size = next(int(s.split()[1]) for s in symbols.splitlines() if s.endswith(" T kernel"))
        print(f"{name:12} {size} kernel bytes")

    expected = "7785924770134295377" if distance else "14344746901033943397"

    def search(name):
        ms, digest = subprocess.check_output([f"./app-{name}"], text=True).split()
        if digest != expected:
            sys.exit(f"{name}: wrong search checksum {digest}")
        return (float(ms),)

    print("kernel        search CPU", flush=True)
    measure(names, rounds, search)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify-only", action="store_true", help="stop after Debug checks")
    parser.add_argument("--rounds", type=int, default=11)
    args = parser.parse_args()
    if args.rounds < 2:
        parser.error("need at least two rounds")
    if platform.system() != "Linux" or platform.machine() != "x86_64":
        parser.error("requires x86_64 Linux")
    os.environ["ZIG_DEBUG_CMD"] = "1"
    opt, llc = llvm("opt"), llvm("llc")
    print("Zig", subprocess.check_output(["zig", "version"], text=True).strip(), flush=True)
    (ROOT / ".zig-cache").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT / ".zig-cache") as directory:
        os.chdir(directory)
        verify(opt, llc)
        if not args.verify_only:
            for source in ("dot.zig", "distance.zig"):
                benchmark(opt, llc, args.rounds, source)


if __name__ == "__main__":
    main()
