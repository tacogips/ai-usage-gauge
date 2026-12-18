#!/usr/bin/env python3
"""Verification driver for odin/dashboard_surface.

    mise exec -- python -B odin/dashboard_surface/check.py

Run from the repository root. Foreground only; complete logs under an
exclusive .raven/dashboard-surface-check*/ directory. Gates:
  1. Odin tests (debug and speed, bad-memory failure on).
  2. Lean proof audit for proofs/Verified.lean.
  3. Quint check + directed *_run tests (rust backend) + bounded TLC
     (quint verify --backend tlc --invariant safe; states/depth reported).
  4. Replay driver: directed checks, ITF trace replay over simulated
     traces, tampered-trace negative controls (unknown op, missing
     field, wrong alpha, step-after-close all rejected), and the
     differential decision table compared directly against
     proofs/Verified.lean evaluated with lean --run and against an
     independent Python oracle (all 32 state/sample/page combinations).
  5. Mutation controls on an isolated copy of odin/: pristine targeted
     tests pass; latch, alpha, occluding-fill and ignored-clear mutants
     are killed and each restored copy passes again. The real tree is
     never mutated (hash checked).

The live Metal-validated surface_live.py run is driven by
scripts/migration/surface_live.py (see verify.py), not here.
"""

from __future__ import annotations

import glob
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path.cwd().resolve()
PKG = Path("odin/dashboard_surface")
SCENE = Path("odin/dashboard_scene")
PAINT = Path("odin/dashboard_paint")
ATTRS = "-custom-attribute:raven_checked,raven_wrap"
COLLECTION = "-collection:gekko=vendor/gekko"
FAILURES: list[str] = []


def sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def stage(logs: Path, name: str, argv: list[str], expect: int = 0, cwd=None, env=None) -> tuple[bool, str]:
    log = logs / f"{name}.log"
    e = dict(os.environ)
    e["MISE_JOBS"] = "1"
    if env:
        e.update(env)
    with log.open("wb") as fh:
        rc = subprocess.run(argv, cwd=cwd or ROOT, stdout=fh, stderr=subprocess.STDOUT, env=e).returncode
    ok = rc == expect
    print(f"{'PASS' if ok else 'FAIL'} {name} exit={rc} log={log}", flush=True)
    text = log.read_text(encoding="utf-8", errors="replace")
    if not ok:
        FAILURES.append(name)
        print(text[-3000:], flush=True)
    return ok, text


def oracle_table() -> dict[str, str]:
    def allowed(prev, s):
        return {"Invalid": s != "Invalid", "Blur": s in ("Blur", "Reduced"),
                "Reduced": s == "Reduced", "Unsupported": s == "Unsupported"}[prev]

    def alpha(s, p):
        if s == "Blur":
            return 82 if p == "Dashboard" else 88
        return 100 if s in ("Reduced", "Unsupported") else 0

    out = {}
    for prev in ("Invalid", "Blur", "Reduced", "Unsupported"):
        for s in ("Invalid", "Blur", "Reduced", "Unsupported"):
            for p in ("Dashboard", "Settings"):
                ok = allowed(prev, s)
                out[f"decide.{prev}.{s}.{p}"] = f"{str(ok).lower()},{alpha(s, p) if ok else 0},{s if ok else prev}"
    return out


def find_lean() -> str | None:
    """First lean binary that actually runs --version (mise/elan/homebrew)."""
    candidates = []
    if os.environ.get("LEAN"):
        candidates.append(os.environ["LEAN"])
    w = shutil.which("lean")
    if w:
        candidates.append(w)
    home = Path.home()
    candidates += sorted(glob.glob(str(home / ".local/share/mise/installs/github-leanprover-lean4/*/bin/lean")))
    candidates += sorted(glob.glob(str(home / ".elan/toolchains/*/bin/lean")))
    candidates.append("/opt/homebrew/bin/lean")
    for c in candidates:
        try:
            r = subprocess.run([c, "--version"], capture_output=True, timeout=15)
        except Exception:
            continue
        if r.returncode == 0:
            return c
    return None


LEAN_MAIN = '''
def dsSampleName : DashboardSurface.Sample -> String
  | .Invalid => "Invalid"
  | .Blur => "Blur"
  | .Reduced => "Reduced"
  | .Unsupported => "Unsupported"

def dsPageName : DashboardSurface.Page -> String
  | .Dashboard => "Dashboard"
  | .Settings => "Settings"

def dsBoolStr : Bool -> String
  | true => "true"
  | false => "false"

def main : IO Unit := do
  for (prev, s, p) in DashboardSurface.allCases do
    let plan := DashboardSurface.decide prev s p
    IO.println s!"decide.{dsSampleName prev.last}.{dsSampleName s}.{dsPageName p}={dsBoolStr plan.ok},{plan.alphaPct},{dsSampleName plan.next.last}"
'''


def parse_table(text: str) -> dict[str, str]:
    out = {}
    for line in text.splitlines():
        line = line.strip()
        if line.startswith("decide.") and "=" in line:
            k, v = line.split("=", 1)
            out[k] = v
    return out


def mutations(scratch_root: Path) -> list[tuple[str, str, str, str]]:
    """(name, relative file, old, new) applied to the isolated copy."""
    return [
        ("latch", "odin/dashboard_surface/surface.odin",
         "case .Reduced:\n\t\treturn s == .Reduced",
         "case .Reduced:\n\t\treturn s == .Reduced || s == .Blur"),
        ("alpha", "odin/dashboard_surface/surface.odin",
         "return 82 if p == .Dashboard else 88",
         "return 83 if p == .Dashboard else 88"),
        ("occluding-fill", "odin/dashboard_scene/build.odin",
         "if !b.resident {",
         "if true {"),
        ("ignored-clear", "odin/dashboard_paint/paint.odin",
         "clear      = clear,",
         "clear      = CLEAR,"),
    ]


MUTANT_TESTS = {
    "latch": ("odin/dashboard_surface", "", "dashboard_surface.decide_exhaustive_table", "dashboard_surface"),
    "alpha": ("odin/dashboard_surface", "", "dashboard_surface.decide_exhaustive_table", "dashboard_surface"),
    "occluding-fill": ("odin/dashboard_scene", COLLECTION, "dashboard_scene.resident_scene_has_no_root_fill", "dashboard_scene,dashboard_state"),
    "ignored-clear": ("odin/dashboard_paint", COLLECTION, "dashboard_paint.capture_with_clear_threads_the_clear", "dashboard_paint"),
}


def main() -> int:
    run_dir = Path(tempfile.mkdtemp(prefix="dashboard-surface-check.", dir=".raven"))
    logs = run_dir / "logs"
    logs.mkdir()
    guarded = [PKG / "surface.odin", SCENE / "build.odin", PAINT / "paint.odin"]
    before = {str(p): sha(p) for p in guarded}
    # 1. Odin tests, both modes.
    for mode in ("none", "speed"):
        stage(logs, f"odin-test-{mode}",
              ["odin", "test", str(PKG), "-vet", f"-o:{mode}", ATTRS,
               "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:ODIN_TEST_THREADS=1",
               f"-out:{run_dir / mode}"])
    # 2. Lean proof audit.
    stage(logs, "lean-prove", [".raven/raven", "lean", "prove", str(PKG / "proofs/Verified.lean")])
    # 3. Quint check + directed runs + bounded TLC.
    stage(logs, "quint-check", [".raven/raven", "quint", "check", str(PKG / "model.qnt")])
    stage(logs, "quint-run-tests", ["quint", "test", str(PKG / "model.qnt"), "--backend", "rust", "--match", "_run$"])
    tlc_ok, tlc_text = stage(logs, "quint-tlc",
                             [".raven/raven", "quint", "verify", str(PKG / "model.qnt"),
                              "--backend", "tlc", "--invariant", "safe"])
    if tlc_ok:
        m_gen = re.search(r"(\d+)\s+states generated", tlc_text)
        m_dist = re.search(r"(\d+)\s+distinct states", tlc_text)
        m_depth = (re.search(r"depth of the complete state graph search is (\d+)", tlc_text)
                   or re.search(r"depth\s+(?:of\s+)?(\d+)", tlc_text))
        print(f"PASS quint-tlc-report generated={m_gen.group(1) if m_gen else '?'} "
              f"distinct={m_dist.group(1) if m_dist else '?'} depth={m_depth.group(1) if m_depth else '?'}", flush=True)
    # 4. Replay: directed + simulated traces + differential table.
    replay_bin = run_dir / "replay"
    ok, _ = stage(logs, "replay-build", ["odin", "build", str(PKG / "replay"), "-o:none", f"-out:{replay_bin}"])
    if ok:
        stage(logs, "replay-directed", [str(replay_bin)])
        sim_dir = run_dir / "traces"
        sim_dir.mkdir()
        sok, _ = stage(logs, "quint-simulate",
                       ["quint", "run", str(PKG / "model.qnt"), "--backend", "rust", "--invariant", "safe",
                        "--max-steps", "60", "--n-traces", "20", "--max-samples", "100", "--seed", "12345",
                        "--out-itf", str(sim_dir / "trace_{seq}.itf.json"), "--out", str(run_dir / "sim.json")])
        if sok:
            traces = sorted(str(p) for p in sim_dir.glob("*.itf.json"))
            rok, rtext = stage(logs, "replay-traces", [str(replay_bin), *traces])
            if rok and not re.search(r"replay-trace: ok files=20", rtext):
                FAILURES.append("replay-traces-count")
                print("FAIL replay-traces-count: coverage line missing", flush=True)
        tok, ttext = stage(logs, "replay-table", [str(replay_bin), "--table"])
        if tok:
            got, want = parse_table(ttext), oracle_table()
            if got != want:
                FAILURES.append("differential-table")
                print(f"FAIL differential-table got={len(got)} want={len(want)}", flush=True)
                for k in sorted(set(got) | set(want)):
                    if got.get(k) != want.get(k):
                        print(f"  {k} got={got.get(k)} want={want.get(k)}", flush=True)
            else:
                print(f"PASS differential-table rows={len(want)}", flush=True)
            # Direct Lean-vs-Odin differential: evaluate Verified.lean
            # (allCases/decide) with lean --run on a scratch copy under
            # run_dir (the checked-in proof is never modified) and compare
            # its 32 rows against both production Odin and the oracle.
            lean_bin = find_lean()
            if lean_bin is None:
                FAILURES.append("lean-differential-resolve")
                print("FAIL lean-differential-resolve: no runnable lean found", flush=True)
            else:
                scratch = run_dir / "LeanDiff.lean"
                scratch.write_text((PKG / "proofs/Verified.lean").read_text(encoding="utf-8") + LEAN_MAIN)
                lok, ltext = stage(logs, "lean-differential", [lean_bin, "--run", str(scratch)])
                if lok:
                    lean_table = parse_table(ltext)
                    if lean_table != got or lean_table != want:
                        FAILURES.append("lean-differential")
                        print(f"FAIL lean-differential lean={len(lean_table)} odin={len(got)} oracle={len(want)}", flush=True)
                        for k in sorted(set(lean_table) | set(got) | set(want)):
                            if not (lean_table.get(k) == got.get(k) == want.get(k)):
                                print(f"  {k} lean={lean_table.get(k)} odin={got.get(k)} oracle={want.get(k)}", flush=True)
                    else:
                        print(f"PASS lean-differential rows={len(lean_table)} lean={lean_bin}", flush=True)
        # Tampered-trace negative controls: replay must exit 1 on each
        # corrupted variant; a correctly idle step-after-close exits 0.
        if sok and traces:
            tamp_dir = run_dir / "tampered"
            tamp_dir.mkdir()

            def load_trace():
                return json.loads(Path(traces[0]).read_text(encoding="utf-8"))

            def dump_trace(name: str, data) -> str:
                p = tamp_dir / f"{name}.itf.json"
                p.write_text(json.dumps(data), encoding="utf-8")
                return str(p)

            def alpha_set(row, value: int) -> None:
                a = row["st"].get("alpha")
                row["st"]["alpha"] = {"#bigint": str(value)} if isinstance(a, dict) else value

            variants = []
            d = load_trace(); d["states"][1]["st"]["op"] = "BogusOp"
            variants.append(("tamper-bogus-op", dump_trace("bogus-op", d), 1))
            d = load_trace(); del d["states"][1]["st"]["fault"]
            variants.append(("tamper-missing-fault", dump_trace("missing-fault", d), 1))
            d = load_trace(); alpha_set(d["states"][1], 999)
            variants.append(("tamper-wrong-alpha", dump_trace("wrong-alpha", d), 1))
            d = load_trace()
            for row in d["states"][1:]:
                if row["st"].get("op") == "Reopen":
                    row["st"]["prior"] = "Blur"
                    variants.append(("tamper-stale-reopen-prior", dump_trace("stale-reopen-prior", d), 1))
                    break

            def synth(last_step_accepted: bool, last_step_alpha: int, last_step_open: bool):
                def row(last, prior, op, sample, page, accepted, alpha, fault, open_):
                    return {"st": {"last": last, "prior": prior, "op": op, "sample": sample,
                                   "page": page, "accepted": accepted, "alpha": alpha,
                                   "fault": fault, "open": open_}}
                return {"states": [
                    row("Invalid", "Invalid", "Init", "Invalid", "Dashboard", False, 0, False, True),
                    row("Blur", "Invalid", "Step", "Blur", "Dashboard", True, 82, False, True),
                    row("Blur", "Blur", "Close", "Invalid", "Dashboard", False, 0, False, False),
                    row("Blur", "Blur", "Step", "Blur", "Dashboard", last_step_accepted, last_step_alpha, False, last_step_open),
                ]}

            variants.append(("tamper-step-after-close", dump_trace("step-after-close", synth(True, 82, True)), 1))
            variants.append(("synthetic-idle-good", dump_trace("idle-good", synth(False, 0, False)), 0))
            for vname, vpath, vexpect in variants:
                stage(logs, vname, [str(replay_bin), vpath], expect=vexpect)
    # 5. Mutation controls on an isolated copy of odin/ (+ vendor symlink).
    tree = run_dir / "tree"
    tree.mkdir()
    shutil.copytree(ROOT / "odin", tree / "odin",
                    ignore=shutil.ignore_patterns("__pycache__"))
    (tree / "vendor").symlink_to(ROOT / "vendor")
    if (ROOT / "quint-odin").is_dir():
        (tree / "quint-odin").symlink_to(ROOT / "quint-odin")
    (tree / ".raven").mkdir()
    shutil.copy(ROOT / ".raven" / "raven", tree / ".raven" / "raven")

    def targeted(name: str, suffix: str, expect: int) -> None:
        pkg_dir, extra, test_name, vet_pkgs = MUTANT_TESTS[name]
        argv = ["odin", "test", pkg_dir, "-vet", f"-vet-packages:{vet_pkgs}", ATTRS, "-o:none",
                "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_THREADS=1",
                "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                f"-define:ODIN_TEST_NAMES={test_name}", f"-out:{ROOT / run_dir / ('mut-' + name)}"]
        if extra:
            argv.insert(3, extra)
        stage(logs, f"mutant-{name}-{suffix}", argv, expect=expect, cwd=tree)

    for name in MUTANT_TESTS:
        targeted(name, "pristine", 0)
    for name, rel, old, new in mutations(tree):
        target = tree / rel
        text = target.read_text()
        if old not in text:
            FAILURES.append(f"mutant-{name}-apply")
            print(f"FAIL mutant-{name}-apply: pattern not found in {rel}", flush=True)
            continue
        target.write_text(text.replace(old, new, 1))
        targeted(name, "killed", 1)
        target.write_text(text)
        # Every restored copy passes its targeted test again.
        targeted(name, "restored", 0)
    after = {str(p): sha(p) for p in guarded}
    if after != before:
        FAILURES.append("tree-mutated")
        print("FAIL tree-mutated: real tree changed during controls", flush=True)
    verdict = "PASS" if not FAILURES else f"FAIL {FAILURES}"
    print(f"dashboard_surface check {verdict} run_dir={run_dir}", flush=True)
    return 0 if not FAILURES else 1


if __name__ == "__main__":
    sys.exit(main())
