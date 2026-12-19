"""Gate isolated bs2 execution against the live Zig 0.17.1 Linux Debug runner.

    zig build coverage-bs2 -- --execute --jsonl > isolated.jsonl
    python3 tools/conformance/bs2.py isolated.jsonl > comparison.jsonl

The input remains the recursive top-level series. Run the suite root and
namespace tests separately. Emit the union, including unselected files, and
exit 1 unless every selected identity agrees, including skips.
"""

import argparse
import json
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path

ROOT = Path("upstream/test/behavior.zig")
TREE = ROOT.with_suffix("")


def runner(output):
    lines = output.splitlines()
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


def inventory(tests, files):
    # Resolve the deepest source prefix before interpreting namespace names.
    # A test description may itself contain dots, slashes and 'test.'.
    sources = {"behavior": ROOT.name}
    for path in files:
        prefix = "behavior." + path.removesuffix(".zig").replace("/", ".")
        if prefix in sources:
            raise ValueError(f"ambiguous source prefix: {prefix}")
        sources[prefix] = path
    result = {}
    for full, outcome in tests.items():
        prefix = full.rpartition(".")[0]
        while prefix and prefix not in sources:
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


def supplement(rows, path, *names):
    cmd = ["zig", "build", "coverage-bs2", "--", "--execute", "--jsonl", "--file", path, *names]
    read_rows(rows, subprocess.check_output(cmd, text=True).splitlines(), "supplement")


def unselected_tests(files):
    # Zig 0.17.1's remaining files have only simple, column-zero test
    # declarations. Reject unfamiliar spellings rather than exempting a file.
    for path in files:
        unnamed = 0
        for line in (TREE / path).read_text().splitlines():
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


def compare(expected, rows, files):
    unselected = set(unselected_tests(files - {path for path, _ in expected}))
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
        yield dict(row, runner=full, expected=want, source=source, status=status)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("isolated", type=Path)
    args = parser.parse_args()
    if subprocess.check_output(["zig", "version"], text=True).strip() != "0.17.1":
        raise ValueError("expected Zig 0.17.1")
    files = {str(p.relative_to(TREE)) for p in TREE.rglob("*.zig")}
    cmd = ["zig", "test", ROOT, "-target", "x86_64-linux-musl", "-O", "Debug"]
    run = subprocess.run(cmd, check=False, stderr=subprocess.PIPE, text=True)
    if run.returncode:
        sys.exit(run.stderr)
    expected = inventory(runner(run.stderr), files)
    rows = {}
    with args.isolated.open() as stream:
        read_rows(rows, stream, "isolated")
    supplement(rows, ROOT.name)
    for (path, name), (_, _, nested) in expected.items():
        if nested and (path, name) not in rows:
            supplement(rows, f"behavior/{path}", name)
    counts = Counter()
    for row in compare(expected, rows, files):
        print(json.dumps(row, ensure_ascii=False))
        counts[row["status"]] += 1
    wanted = Counter(outcome for _, outcome, _ in expected.values())
    print(f"Zig selected {len(expected)}: {wanted['pass']} pass, {wanted['skip']} skip", file=sys.stderr)
    print("bs2: " + ", ".join(f"{n} {k}" for k, n in sorted(counts.items())), file=sys.stderr)
    return int(bool(counts.keys() - {"pass", "skip", "unselected"}))


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, KeyError) as err:
        sys.exit(str(err))
