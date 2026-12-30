"""Run the synthetic benchmark matrix and write its report next to the binary.

Usage (repository root, after the benchmark binary was built by verify.py):
    python -B odin/usage_windows/tools/bench.py --binary BIN --flags "BUILD FLAGS"

The binary verifies every cell against an inline oracle and exits 1 on a
mismatch. This script adds the build flags, hardware, tool version and command,
writes `report.json` and `report.md` next to the binary, and prints a table.
Nothing is written outside the directory of the binary.
"""
import argparse
import json
import platform
import subprocess
import sys
from pathlib import Path


def sysctl(name: str) -> str:
    try:
        out = subprocess.run(["sysctl", "-n", name], capture_output=True, text=True, errors="replace")
        return out.stdout.strip() if out.returncode == 0 else ""
    except OSError:
        return ""


def parse_matrix(output: str) -> tuple[dict, list[dict]]:
    records = [json.loads(line) for line in output.splitlines()]
    if not records or records[0] != {"seed": 20261215, "days": 14}:
        raise ValueError("unexpected seed or day count")
    if records[-1] != {"done": True}:
        raise ValueError("missing completion marker")
    pending = {
        (size, shape, order, op, count)
        for size in (1000, 10000, 100000)
        for shape in ("sparse", "dense")
        for order in ("sorted", "shuffled")
        for op, count in (("setup_aggregate", 0), ("scan_raw", 1), ("scan_raw", 100),
                          ("scan_sessions", 1), ("scan_sessions", 100))
    }
    for cell in records[1:-1]:
        if not isinstance(cell, dict):
            raise ValueError("malformed measurement")
        for field in ("rows", "queries", "median_ns", "allocations", "peak_bytes", "result"):
            if type(cell.get(field)) is not int or cell[field] < 0:
                raise ValueError(f"invalid {field}")
        key = tuple(cell.get(k) for k in ("rows", "keys", "order", "op", "queries"))
        if not all(isinstance(x, (str, int)) for x in key) or key not in pending:
            raise ValueError(f"duplicate or unexpected measurement {key}")
        pending.remove(key)
    if pending:
        raise ValueError(f"missing {len(pending)} measurements")
    return records[0], records[1:-1]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--binary", required=True)
    ap.add_argument("--flags", default="")
    args = ap.parse_args()
    binary = Path(args.binary)
    outdir = binary.parent
    proc = subprocess.run([str(binary)], capture_output=True, text=True, errors="replace")
    sys.stderr.write(proc.stderr)
    if proc.returncode != 0:
        print(f"benchmark exited {proc.returncode}", file=sys.stderr)
        return 1
    try:
        header, cells = parse_matrix(proc.stdout)
    except ValueError as exc:
        print(f"invalid benchmark report: {exc}", file=sys.stderr)
        return 1
    report = {
        "command": str(binary),
        "build_flags": args.flags,
        "seed": header.get("seed"),
        "days": header.get("days"),
        "hardware": {
            "machine": platform.machine(),
            "system": f"{platform.system()} {platform.release()}",
            "cpu": sysctl("machdep.cpu.brand_string"),
            "logical_cpus": sysctl("hw.logicalcpu"),
            "memory_bytes": sysctl("hw.memsize"),
        },
        "repetitions": "5 for 1k and 10k rows, 3 for 100k rows; median reported; "
                       "allocations and peak bytes from one extra tracked run",
        "cells": cells,
    }
    (outdir / "report.json").write_text(json.dumps(report, indent=2), encoding="utf-8")
    rows = ["| rows | keys | order | op | queries | median ms | allocations | peak bytes |",
            "| ---: | --- | --- | --- | ---: | ---: | ---: | ---: |"]
    for c in cells:
        rows.append(
            f"| {c['rows']} | {c['keys']} | {c['order']} | {c['op']} | {c['queries']} | "
            f"{c['median_ns'] / 1e6:.3f} | {c['allocations']} | {c['peak_bytes']} |"
        )
    (outdir / "report.md").write_text("\n".join(rows) + "\n", encoding="utf-8")
    print(f"build flags: {args.flags}")
    print(f"hardware: {report['hardware']}")
    print(f"seed: {report['seed']}")
    print("\n".join(rows))
    return 0


if __name__ == "__main__":
    sys.exit(main())
