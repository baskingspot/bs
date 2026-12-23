"""Gate bs2 execution against the live Zig 0.17.1 Linux Debug runner.

    zig build bs2
    python3 tools/conformance/bs2.py zig-out/bin/bs2 > comparison.jsonl
    python3 tools/conformance/bs2.py --std zig-out/bin/bs2 > std.jsonl
    python3 tools/conformance/bs2.py -O ReleaseSafe zig-out/bin/bs2 > safe.jsonl
    python3 tools/conformance/bs2.py --target aarch64-linux zig-out/bin/bs2 > aarch64.jsonl

aarch64-linux runs on an x86_64-linux host under qemu, as in run.py.

bs2 compiles the same behavior.zig or std.zig once and runs its tests by
protocol index. Compare by full name, never by discovery order. Any extra
test fails the gate, even in a file Zig did not select.
"""

import argparse
import json
import platform
import re
import subprocess
import sys
import tempfile
from collections import Counter
from pathlib import Path

import run as conformance
from run import query_test_names, run_server

BEHAVIOR = Path("upstream/test/behavior.zig")
STD = Path("upstream/lib/std/std.zig")


def runner(output):
    lines = output.splitlines()
    if lines and re.fullmatch(r"\d+ fuzz tests found\.", lines[-1]):
        lines.pop()
    if len(lines) < 2:
        raise ValueError("empty Zig inventory")
    summary = lines.pop()
    tests = {}
    for i, line in enumerate(lines, 1):
        match = re.fullmatch(rf"{i}/{len(lines)} (.+)\.\.\.(OK|SKIP)", line)
        if not match:
            raise ValueError(f"unexpected Zig runner row {i}: {line!r}")
        name, status = match.groups()
        if name in tests:
            raise ValueError(f"duplicate Zig identity: {name}")
        tests[name] = "pass" if status == "OK" else "skip"
    skips = sum(v == "skip" for v in tests.values())
    expected = (
        f"{len(tests) - skips} passed; {skips} skipped; 0 failed." if skips else f"All {len(tests)} tests passed."
    )
    if summary != expected:
        raise ValueError(f"Zig runner summary {summary!r} disagrees with {expected!r}")
    return tests


def inventory(tests, files, std):
    # Resolve the deepest source prefix before interpreting namespace names.
    # A test description may itself contain dots, slashes and 'test.'.
    sources = {} if std else {"behavior": BEHAVIOR.name}
    for path in files:
        prefix = path.removesuffix(".zig").replace("/", ".")
        if not std:
            prefix = "behavior." + prefix
        if prefix in sources:
            raise ValueError(f"ambiguous source prefix: {prefix}")
        sources[prefix] = path
    result = {}
    for full, outcome in tests.items():
        prefix = full.rpartition(".")[0]
        # tar.test.header parse size belongs to tar.zig, but tar.test.test.*
        # belongs to tar/test.zig. A source must leave a test marker, possibly
        # after a namespace (Random.test.Dilbert.test.Dilbert fill).
        while prefix and (
            prefix not in sources or not re.search(r"\.(?:test\.|decltest\.|test_\d+$)", full[len(prefix) :])
        ):
            prefix = prefix.rpartition(".")[0]
        if not prefix:
            raise ValueError(f"unknown Zig source: {full}")
        path = sources[prefix]
        tail = full[len(prefix) + 1 :]
        name = Path(path).stem + "." + tail
        key = path, name
        if key in result:
            raise ValueError(f"duplicate Zig key: {key}")
        result[key] = full, outcome
    return result


def run_bs2(args, files, test):
    with tempfile.TemporaryDirectory() as workdir:
        binary = Path(workdir).resolve() / "suite"
        subprocess.run([args.bs2, *test, "--test-no-exec", f"-femit-bin={binary}"], check=True)
        names, err = query_test_names(binary, args, workdir)
        if names is None:
            raise ValueError(f"bs2 test metadata unavailable: {err}")
        indices = {name: i for i, name in enumerate(names)}
        if len(indices) != len(names):
            raise ValueError("duplicate bs2 test identity")
        tests = inventory(indices, files, args.std)
        results = {}
        status, log = run_server(binary, names, 0, set(), results, args, workdir)
        if status != "ok":
            raise ValueError(log)
    rows = {}
    for (path, name), (full, i) in tests.items():
        result, detail = results[i]
        row = {"path": path, "name": name, "runner": full, "result": result}
        if detail:
            row["detail"] = detail
        rows[path, name] = row
    return rows


def compare(expected, rows):
    for key in sorted(expected.keys() | rows.keys()):
        path, name = key
        full, want = expected.get(key, (None, None))
        row = rows.get(key)
        if row is None:
            row = {"path": path, "name": name, "result": "missing"}
            status = "missing"
        elif want is None:
            status = "unexpected"
        elif row["result"] != want:
            status = "mismatch"
        else:
            status = want
        yield dict(row, runner=full or row.get("runner"), expected=want, status=status)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("bs2", type=Path)
    parser.add_argument("--std", action="store_true", help="compare std.zig instead of behavior.zig")
    parser.add_argument(
        "-O",
        dest="optimize",
        default="Debug",
        choices=["Debug", "ReleaseSafe", "ReleaseFast"],
        help="the mode of both compilers",
    )
    parser.add_argument("--target", default="x86_64-linux", choices=["x86_64-linux", "aarch64-linux"])
    parser.add_argument("--run-timeout", type=float, default=5, help="seconds per test")
    args = parser.parse_args()
    if subprocess.check_output(["zig", "version"], text=True).strip() != "0.17.1":
        raise ValueError("expected Zig 0.17.1")
    root = STD if args.std else BEHAVIOR
    tree = root.parent if args.std else root.with_suffix("")
    files = {str(p.relative_to(tree)) for p in tree.rglob("*.zig")}
    test = ["test", root, "-target", f"{args.target}-musl", "-O", args.optimize]
    if args.std:
        test.extend(["--zig-lib-dir", tree.parent])
    command = []
    config = conformance.TARGETS[args.target]
    host = platform.system(), platform.machine()
    if config["host"] != host:
        emulator = conformance.emulator(config, host)
        if emulator is None:
            raise ValueError(f"this host cannot run {args.target}")
        conformance.exec_prefix = emulator
        command = [option for arg in emulator for option in ("--test-cmd", arg)] + ["--test-cmd-bin"]
    run = subprocess.run(["zig", *test, *command], check=False, stderr=subprocess.PIPE, text=True)
    if run.returncode:
        sys.exit(run.stderr)
    expected = inventory(runner(run.stderr), files, args.std)
    rows = run_bs2(args, files, test)
    counts = Counter()
    for row in compare(expected, rows):
        print(json.dumps(row, ensure_ascii=False))
        counts[row["status"]] += 1
    wanted = Counter(outcome for _, outcome in expected.values())
    print(f"Zig selected {len(expected)}: {wanted['pass']} pass, {wanted['skip']} skip", file=sys.stderr)
    print("bs2: " + ", ".join(f"{n} {k}" for k, n in sorted(counts.items())), file=sys.stderr)
    return int(bool(counts.keys() - {"pass", "skip"}))


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, KeyError, subprocess.CalledProcessError) as err:
        sys.exit(str(err))
