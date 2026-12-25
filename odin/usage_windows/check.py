#!/usr/bin/env python3
"""Single entry point for the usage_windows verification.

    mise exec -- python -B odin/usage_windows/check.py [--seed N]

Runs from the repository root. It never calls `mise run test`. It:

  1. refuses to start when a required tool is missing or the wrong version
     (odin, quint 0.35.x, .raven/raven built from vendor/raven);
  2. delegates every stage to tools/verify.py with no stage skipped: native
     tests (-vet, fail on bad memory), `.raven/raven ir/lean/quint`, Quint
     typecheck/directed/seeded `--backend rust` runs, ITF replay against the
     real Odin package, tamper rejection and the boundary mutant;
  3. then audits coverage independently of verify.py's own pass flags:
     every stage log must end in an `[ok]` status, ITF traces must exist and
     contain states, and the traces must exercise the Exact, Today and Bucket
     actions at least once, and at least one directed Quint test must have run.

Any failure, missing tool, missing log or zero coverage exits nonzero.
All generated files stay under .raven. No network and no personal files.
"""

import argparse
import glob
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

PKG = "odin/usage_windows"
SCRATCH = Path(".raven/usage_windows")
REQUIRED_TOOLS = ["odin", "quint"]
REQUIRED_BINS = [".raven/raven"]  # pinned CLI from vendor/raven (mise run build:port-raven)
WITNESSES = (
    "w_exact_positive", "w_watermark_cost", "w_preseed", "w_bad_watermark",
    "w_missing_boundary", "w_row_at_watermark", "w_bucket_rounds_down", "w_filtered",
    "w_legacy_source", "w_interior_source",
)
REQUIRED_STAGES = [
    "native-tests", "ir-check", "ir-obligations", "ir-extract-quint", "ir-check-quint",
    "quint-check-kernel", "ir-extract-lean", "ir-check-lean", "ir-lean-olean", "lean-prove",
    "lean-correspondence",
    "quint-typecheck", "quint-directed", "quint-run-safe",
    *[f"quint-witness-{w}" for w in WITNESSES],
    "codegen", "check-codegen", "build-runner-clean_root", "replay-clean",
    "tamper-result", "tamper-fault", "tamper-boundary", "tamper-missing_field",
    "tamper-unknown_action", "shrink", "shrunk-still-fails",
    "build-runner-mutant_root", "mutant-replay", "mutant-ir-extract-lean", "mutant-lean",
    "mutant-native-tests",
    # The benchmark measures optimized speed: release check only.
    *(["build-bench", "bench"] if check_modes.release() else []),
]
REQUIRED_ACTIONS = {"Exact", "Today", "Bucket", "Choose"}


def fail(msg: str) -> int:
    print(f"CHECK FAILED: {msg}", file=sys.stderr)
    return 1


def preflight() -> str | None:
    if not Path("mise.toml").exists():
        return "run from the repository root"
    for tool in REQUIRED_TOOLS:
        if shutil.which(tool) is None:
            return f"missing tool on PATH: {tool} (run via `mise exec --`)"
    for b in REQUIRED_BINS:
        if not Path(b).exists():
            return f"missing {b}; run `mise run build:port-raven` first"
    out = subprocess.run(["quint", "--version"], capture_output=True, text=True, errors="replace")
    if out.returncode != 0 or not re.search(r"\b0\.35\.", out.stdout + out.stderr):
        return f"quint 0.35.x required, got: {(out.stdout + out.stderr).strip()!r}"
    return None


def audit(seed: int) -> list[str]:
    problems: list[str] = []
    summary = SCRATCH / "summary.json"
    if not summary.exists():
        return ["no summary.json: verify.py did not finish"]
    results = json.loads(summary.read_text(encoding="utf-8"))
    by_stage = {r["stage"]: r for r in results}
    for stage in REQUIRED_STAGES:
        r = by_stage.get(stage)
        if r is None:
            problems.append(f"required stage did not run: {stage}")
        elif not r["ok"]:
            problems.append(f"stage failed: {stage} ({r['log']})")
    for r in results:
        log = Path(r["log"])
        if not r["ok"]:
            problems.append(f"stage failed: {r['stage']} ({r['log']})")
        elif not log.exists() or not log.read_text(encoding="utf-8", errors="replace").rstrip().endswith("[ok]"):
            problems.append(f"incomplete log: {r['log']}")
    traces = sorted(glob.glob(str(SCRATCH / "traces" / "safe_*.itf.json")))
    if not traces:
        problems.append("zero ITF traces: coverage is empty")
    seen: set[str] = set()
    states_total = 0
    for t in traces:
        doc = json.loads(Path(t).read_text(encoding="utf-8"))
        states_total += len(doc["states"])
        for st in doc["states"]:
            tag = st.get("last", {}).get("tag")
            if tag:
                seen.add(tag)
    if traces and states_total < len(traces) * 2:
        problems.append("ITF traces contain no transitions")
    missing = REQUIRED_ACTIONS - seen
    if traces and missing:
        problems.append(f"traces never exercised actions: {sorted(missing)}")
    ran = 0
    directed = by_stage.get("quint-directed")  # only this run's log, never a stale one
    if directed is not None and Path(directed["log"]).exists():
        m = re.search(r"(\d+) passing", Path(directed["log"]).read_text(encoding="utf-8", errors="replace"))
        ran = int(m.group(1)) if m else 0
    if ran == 0:
        problems.append("no directed Quint test reported passing")
    print(f"coverage: {len(traces)} traces, {states_total} states, actions {sorted(seen)}, "
          f"{ran} directed tests, seed {seed}")
    return problems


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, default=20261215)
    args = ap.parse_args()
    err = preflight()
    if err:
        return fail(err)
    summary = SCRATCH / "summary.json"
    if summary.exists():
        summary.unlink()  # a stale summary must never count as evidence
    if subprocess.run([sys.executable, "-B", f"{PKG}/tools/test_verdict.py"]).returncode:
        return fail("mutation verdict regression")
    proc = subprocess.run(
        [sys.executable, "-B", f"{PKG}/tools/verify.py", "--seed", str(args.seed)],
    )
    problems = audit(args.seed)
    if proc.returncode != 0:
        problems.insert(0, f"verify.py exited {proc.returncode}")
    for p in problems:
        print(f"  - {p}", file=sys.stderr)
    if problems:
        return fail(f"{len(problems)} problem(s); logs under {SCRATCH}/logs")
    print("CHECK OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
