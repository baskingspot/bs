"""Gate bs2 execution against the live Zig 0.17.1 Linux Debug runner.

    zig build bs2
    python3 tools/conformance/bs2.py --native zig-out/bin/bs2 > comparison.jsonl
    python3 tools/conformance/bs2.py --std --native zig-out/bin/bs2 > std.jsonl

Native mode compiles the same behavior.zig or std.zig once and runs its tests by
protocol index. Compare by full name, never by discovery order. Any extra
test fails the gate, even in a file Zig did not select.

For the separate recursive top-level series:

    zig build coverage-bs2 -- --execute --jsonl > isolated.jsonl
    python3 tools/conformance/bs2.py isolated.jsonl > comparison.jsonl
    zig build coverage-bs2 -- --execute --jsonl --std > isolated-std.jsonl
    python3 tools/conformance/bs2.py --std isolated-std.jsonl > std.jsonl

Both isolated sweeps supplement namespace tests selected by Zig. Behavior
also needs its suite root, which is outside the swept directory. Both
report missing tests as failures and require exact skips.
"""

import argparse
import json
import re
import subprocess
import sys
import tempfile
from collections import Counter
from pathlib import Path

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
        nested = not re.match(r"(?:test\.|decltest\.|test_\d+$)", tail)
        key = path, name
        if key in result:
            raise ValueError(f"duplicate Zig key: {key}")
        result[key] = full, outcome, nested
    return result


def read_rows(rows, lines, source):
    for line in lines:
        row = json.loads(line)
        key = row["path"], row["name"]
        if key in rows:
            raise ValueError(f"duplicate bs2 key: {key}")
        rows[key] = row, source


def supplement(rows, *args, std=False):
    cmd = ["zig", "build", "coverage-bs2", "--", "--execute", "--jsonl"]
    if std:
        cmd.append("--std")
    cmd.extend(args)
    read_rows(rows, subprocess.check_output(cmd, text=True).splitlines(), "supplement")


def unselected_tests(files):
    # Zig 0.17.1's remaining files have only simple, column-zero test
    # declarations. Reject unfamiliar spellings rather than exempting a file.
    for path in files:
        unnamed = 0
        for line in (BEHAVIOR.with_suffix("") / path).read_text().splitlines():
            if not line.startswith("test "):
                continue
            if line == "test {":
                tail = f"test_{unnamed}"
                unnamed += 1
            elif match := re.fullmatch(r'test "([^"\\]*)" \{', line):
                tail = "test." + match[1]
            else:
                raise ValueError(f"unknown test declaration in {path}: {line}")
            yield path, Path(path).stem + "." + tail


def native_rows(args, files, test):
    with tempfile.TemporaryDirectory() as workdir:
        binary = Path(workdir).resolve() / "suite"
        subprocess.run([args.native, *test, "--test-no-exec", f"-femit-bin={binary}"], check=True)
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
    for (path, name), (full, i, _) in tests.items():
        result, detail = results[i]
        row = {"path": path, "name": name, "runner": full, "result": result}
        if detail:
            row["detail"] = detail
        rows[path, name] = row, "native"
    return rows


def compare(expected, rows, unselected):
    for key in sorted(expected.keys() | rows.keys() | unselected):
        path, name = key
        full, want, _ = expected.get(key, (None, None, False))
        row, source = rows.get(key, ({"path": path, "name": name, "result": "missing"}, None))
        if source is None:
            status = "missing"
        elif want is None:
            status = "unselected" if key in unselected else "unexpected"
        elif row["result"] != want:
            status = "mismatch"
        else:
            status = want
        yield dict(row, runner=full or row.get("runner"), expected=want, source=source, status=status)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("isolated", type=Path, nargs="?")
    mode.add_argument("--native", type=Path, metavar="BS2")
    parser.add_argument("--std", action="store_true", help="compare std.zig instead of behavior.zig")
    parser.add_argument("--run-timeout", type=float, default=5, help="seconds per native test")
    args = parser.parse_args()
    if subprocess.check_output(["zig", "version"], text=True).strip() != "0.17.1":
        raise ValueError("expected Zig 0.17.1")
    root = STD if args.std else BEHAVIOR
    tree = root.parent if args.std else root.with_suffix("")
    files = {str(p.relative_to(tree)) for p in tree.rglob("*.zig")}
    test = ["test", root, "-target", "x86_64-linux-musl", "-O", "Debug"]
    if args.std:
        test.extend(["--zig-lib-dir", tree.parent])
    run = subprocess.run(["zig", *test], check=False, stderr=subprocess.PIPE, text=True)
    if run.returncode:
        sys.exit(run.stderr)
    expected = inventory(runner(run.stderr), files, args.std)
    unselected = set()
    if args.native:
        rows = native_rows(args, files, test)
    else:
        rows = {}
        with args.isolated.open() as stream:
            read_rows(rows, stream, "isolated")
        if not args.std:
            supplement(rows, "--file", BEHAVIOR.name)
        exact = []
        for (path, name), (_, _, nested) in expected.items():
            if nested and (path, name) not in rows:
                exact.extend((path if args.std else f"behavior/{path}", name))
        if exact:
            supplement(rows, "--exact", *exact, std=args.std)
        if args.std:
            unselected = rows.keys() - expected.keys()
        else:
            unselected = set(unselected_tests(files - {path for path, _ in expected}))
    counts = Counter()
    for row in compare(expected, rows, unselected):
        print(json.dumps(row, ensure_ascii=False))
        counts[row["status"]] += 1
    wanted = Counter(outcome for _, outcome, _ in expected.values())
    print(f"Zig selected {len(expected)}: {wanted['pass']} pass, {wanted['skip']} skip", file=sys.stderr)
    print("bs2: " + ", ".join(f"{n} {k}" for k, n in sorted(counts.items())), file=sys.stderr)
    return int(bool(counts.keys() - {"pass", "skip", "unselected"}))


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, KeyError, subprocess.CalledProcessError) as err:
        sys.exit(str(err))
