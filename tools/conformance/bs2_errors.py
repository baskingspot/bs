"""Inventory Zig 0.17.1 compile errors on x86_64 Linux Debug, one row per file.

export ZIG_DEBUG_CMD=1
zig build bs2
python3 tools/conformance/bs2_errors.py zig-out/bin/bs2 > results.jsonl
"""

import argparse
import json
import re
import shutil
import sys
import tempfile
from collections import Counter
from pathlib import Path

from run import CASES_DIR, case_target, parse_manifest, run_process


def classify(code, stderr, timed_out, expected):
    if timed_out:
        return "timeout"
    if code < 0 or code > 1 or "panic: " in stderr:
        return "crash"
    if code == 0:
        return "accepted"
    if stderr.startswith(("bs2: UnsupportedOption", "bs2: UnsupportedTarget", "bs2: UnsupportedBackend")):
        return "unsupported_config"
    if re.search(r"\bunsupported|: bs2 supports ", stderr, re.IGNORECASE):
        return "unsupported"
    # Maker's .exact compares ordered suffixes, including notes and compile logs.
    lines = stderr.splitlines()
    if (
        lines
        and len(lines) == len(expected)
        and all(a.endswith(e.removeprefix(":?:?: ")) for a, e in zip(lines, expected))
    ):
        return "match"
    return "wrong"


def measure(compiler, path):
    kind, cfg, trailing = parse_manifest(path.read_text())
    if kind != "error" or not trailing:
        raise ValueError(f"missing error expectations: {path}")
    expected = trailing.split("\n")
    row = {"path": str(path.relative_to(CASES_DIR)), "config": cfg, "expected": expected}
    target = case_target(cfg, kind, "x86_64-linux")
    if target is None:
        return dict(row, status="unsupported_config")
    if target == "native":
        target = "x86_64-linux"
    mode = ["build-exe" if cfg.get("output_mode") == "Exe" else "build-obj"]
    if cfg.get("is_test") == "true":
        mode = ["test", "--test-no-exec"]
    args = [*mode, "-O", "Debug", "-target", target, "-Mroot=tmp.zig", "-femit-bin=out"]
    with tempfile.TemporaryDirectory() as cwd:
        shutil.copyfile(path, Path(cwd) / "tmp.zig")
        if "imports" in cfg:
            for name in cfg["imports"].split(","):
                dest = Path(cwd) / name
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(path.parent / name, dest)
        code, _, err, timed_out = run_process([compiler, *args], cwd, 10)
    status = classify(code, err, timed_out, expected)
    return dict(row, args=args, code=code, stderr=err, status=status)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    compiler = parser.parse_args().compiler.resolve()
    counts = Counter()
    for path in sorted(CASES_DIR.rglob("*.zig")):
        row = measure(compiler, path)
        print(json.dumps(row))
        counts[row["status"]] += 1
    if not counts:
        sys.exit(f"no cases under {CASES_DIR}")
    print(dict(counts), file=sys.stderr)


if __name__ == "__main__":
    main()
