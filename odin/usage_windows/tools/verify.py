#!/usr/bin/env python3
"""Run every usage_windows check and keep each log in a private Raven output directory.

Run from the repository root inside the prepared offline environment:

    mise exec -- python odin/usage_windows/tools/verify.py [--seed N] [--skip STAGE ...]

Stages (each writes <scratch>/logs/NN-name.log with the command, complete
output and terminal exit status; a stage that did not run is never a pass):

  native      odin test with the Raven attributes, native differential tests
  ir          raven-ir check / obligations / extract / freshness for the kernel
  lean        raven-lean prove of the independent contracts, axiom audit
  quint       typecheck, directed runs, seeded random runs, witnesses
  replay      codegen, build runner, replay real ITF, tamper rejection, shrink
  mutants     boundary mutant: native tests and replay must both fail

No network, no home directory, no production data; only the synthetic model.
No generated file is written outside the Raven output directory. The Python here is the
verification harness, not product code.
"""

import argparse
import glob
import json
import os
import re
import shutil
import tempfile
import subprocess
import sys
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[3] / "scripts"))
import raven_paths
import fault_controls
import check_modes  # noqa: E402

PKG = "odin/usage_windows"
KERNEL = f"{PKG}/scalar.odin"
MODEL = f"{PKG}/model/usage_windows.qnt"
PROOFS = f"{PKG}/proofs/UsageWindowsProofs.lean"
CORRESPONDENCE = f"{PKG}/proofs/KernelCorrespondence.lean"
ATTR = "-custom-attribute:raven_checked,raven_wrap"
RAVEN = str(raven_paths.RAVEN)
STRICT = ["-vet", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]
WITNESSES = [
    "w_exact_positive",
    "w_watermark_cost",
    "w_preseed",
    "w_bad_watermark",
    "w_missing_boundary",
    "w_row_at_watermark",
    "w_bucket_rounds_down",
    "w_filtered",
    "w_legacy_source",
    "w_interior_source",
]


def boundary_failure(source: Path, output: str) -> bool:
    """Only accept a counterexample inside the extracted membership proof."""
    lines = source.read_text(encoding="utf-8").splitlines()
    in_spec = False
    proof_lines = set()
    for number, line in enumerate(lines, 1):
        if line.startswith("theorem "):
            in_spec = line.startswith("theorem in_half_open_spec ")
        if in_spec:
            proof_lines.add(number)
    diagnostics = re.findall(
        r"^(.+?):(\d+):\d+: error(?:\([^)]*\))?: (.*)$", output, re.MULTILINE,
    )
    return bool(diagnostics) and all(
        path == str(source) and int(line) in proof_lines
        and message.startswith("omega could not prove the goal")
        for path, line, message in diagnostics
    )


class Harness:
    def __init__(self, scratch: Path) -> None:
        self.logs = scratch / "logs"
        self.logs.mkdir()
        self.results = []
        self.n = 0

    def run(self, name, argv, cwd=None, expect_fail=False, must_contain=None, env=None):
        """Run argv, write the complete log, record (name, status, ok)."""
        self.n += 1
        log = self.logs / f"{self.n:02d}-{name}.log"
        try:
            proc = subprocess.run(
                argv, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                errors="replace",
            )
            status, out = proc.returncode, proc.stdout
        except OSError as exc:
            status, out = 127, f"cannot start {argv[0]}: {exc}\n"
        ok = status == (1 if expect_fail else 0)
        if expect_fail and name != "mutant-lean" and not must_contain:
            ok = False
            out += "\n[verify] missing expected failure diagnostic\n"
        if ok and must_contain is not None and must_contain not in out:
            ok = False
            out += f"\n[verify] expected output to contain: {must_contain!r}\n"
        if name == "mutant-lean":
            boundary_source = Path(argv[-1])
            # Reject ambiguous runs, including a failed retry after a previous success.
            clean = [r["ok"] for r in self.results if r["stage"] == "lean-correspondence"] == [True]
            if not clean or not expect_fail or not boundary_failure(boundary_source, out):
                ok = False
                out += "\n[verify] need a passing clean proof and only the interval counterexample\n"
        log.write_text(
            f"$ {' '.join(argv)}\n(cwd={cwd or '.'}) expect_fail={expect_fail}\n\n{out}\n"
            f"[exit status {status}] [{'ok' if ok else 'FAILED'}]\n",
            encoding="utf-8",
        )
        self.results.append({"stage": name, "status": status, "ok": ok, "log": str(log)})
        print(f"{'ok  ' if ok else 'FAIL'} {name} (exit {status}) {log}", flush=True)
        return ok, out


def stage_runner(h, root: Path, generated: Path | None = None, mutate=None) -> Path:
    """Build a replay runner from a self-contained scratch root.

    The generated adapters import ../../quint-odin and the driver imports
    ../../odin/usage_windows, both relative to <root>/stage/usage_windows_replay,
    so the root mirrors the repository layout for exactly those paths.
    """
    if root.exists():
        shutil.rmtree(root)
    shutil.copytree("quint-odin", root / "quint-odin", ignore=shutil.ignore_patterns("__pycache__"))
    shutil.copytree(PKG, root / PKG, ignore=shutil.ignore_patterns("__pycache__", "tools"))
    if mutate:
        path, old, new = mutate
        target = root / path
        text = target.read_text(encoding="utf-8")
        if old not in text:
            raise SystemExit(f"mutation anchor not found in {path}: {old!r}")
        target.write_text(text.replace(old, new, 1), encoding="utf-8")
    run_dir = root / "stage/usage_windows_replay"
    run_dir.mkdir(parents=True)
    if generated is None:
        manifest = Path("stage/usage_windows_replay/raven.model.json")
        shutil.copy(f"{PKG}/replay/raven.model.json", root / manifest)
        for action in ("codegen", "check-codegen"):
            ok, _ = h.run(action, [RAVEN, "quint", action, str(manifest)], cwd=root)
            if not ok:
                raise SystemExit(f"{action} failed in {root}")
    else:
        for gen in generated.glob("*.gen.odin"):
            shutil.copy(gen, run_dir / gen.name)
    shutil.copy(f"{PKG}/replay/driver.odin.in", run_dir / "main.odin")
    binary = root / "runner"
    ok, _ = h.run(
        f"build-runner-{root.name}",
        ["odin", "build", str(run_dir), ATTR, f"-out:{binary}"],
    )
    if not ok:
        raise SystemExit(f"cannot build runner in {root}")
    return binary


def itf_int(value, delta):
    """Add delta to an ITF integer (plain number or #bigint)."""
    if isinstance(value, dict) and "#bigint" in value:
        return {"#bigint": str(int(value["#bigint"]) + delta)}
    if isinstance(value, int) and not isinstance(value, bool):
        return value + delta
    raise ValueError(f"not an ITF integer: {value!r}")


def write_tampered(src: Path, dst: Path, how: str) -> bool:
    """Produce an invalid copy of a real trace; False if the trace has no site."""
    doc = json.loads(src.read_text(encoding="utf-8"))
    states = doc["states"]
    if len(states) < 2:
        return False
    if how == "result":
        # Tamper at step index >= 2 so that shrinking has a multi-step trace
        # to minimize; steps 0..1 cannot be dropped without changing the failure.
        for st in states[2:]:
            if st["last"].get("tag") in ("Exact", "Today", "Bucket"):
                st["result"] = itf_int(st["result"], 1)
                break
        else:
            return False
    elif how == "fault":
        for st in states[1:]:
            if st["last"].get("tag") == "Today":
                st["fault"] = itf_int(st["fault"], 1)
                break
        else:
            return False
    elif how == "boundary":  # shift a stored row time by one second
        for st in states[1:]:
            if len(st["raw"]) > 0:
                st["raw"][0]["t"] = itf_int(st["raw"][0]["t"], 1)
                break
        else:
            return False
    elif how == "missing_field":
        del states[-1]["steps"]
    elif how == "unknown_action":
        states[-1]["last"] = {"tag": "NoSuchAction", "value": {"#tup": []}}
    else:
        raise ValueError(how)
    dst.write_text(json.dumps(doc), encoding="utf-8")
    return True


def verify_shrink(h, failing, runner):
    # Raven creates its output exclusively. Preserve older counterexamples and
    # never feed a previous run's output to the current replay.
    attempt = Path(tempfile.mkdtemp(prefix="shrink.", dir=failing.parent))
    short = attempt / "result.short.itf.json"
    ok, _ = h.run(
        "shrink",
        [RAVEN, "quint", "shrink", str(failing), str(short), "--runner", str(runner)],
    )
    if ok:
        h.run("shrunk-still-fails", [str(runner), str(short)], expect_fail=True, must_contain="result")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--run-dir", type=Path)
    ap.add_argument("--seed", type=int, default=20261215)
    ap.add_argument("--max-samples", type=int, default=400)
    ap.add_argument("--skip", nargs="*", default=[])
    args = ap.parse_args()
    if not Path("mise.toml").exists() or not Path(RAVEN).exists():
        print("run from the repository root after `mise run build:port-raven`", file=sys.stderr)
        return 2
    scratch = args.run_dir or raven_paths.run_dir("usage_windows")
    print(f"Run directory: {scratch}", flush=True)
    skip = set(args.skip)
    h = Harness(scratch)
    traces_dir = scratch / "traces"

    if "native" not in skip:
        h.run("native-tests", ["odin", "test", PKG, ATTR, *STRICT, f"-out:{scratch}/usage_windows_test"])

    if "ir" not in skip:
        h.run("ir-check", [RAVEN, "ir", "check", KERNEL])
        h.run("ir-obligations", [RAVEN, "ir", "obligations", KERNEL])
        h.run("ir-extract-quint", [RAVEN, "ir", "extract-quint", KERNEL, "-o", f"{scratch}/kernel.qnt"])
        h.run("ir-check-quint", [RAVEN, "ir", "check-quint", KERNEL, f"{scratch}/kernel.qnt"])
        h.run("quint-check-kernel", [RAVEN, "quint", "check", f"{scratch}/kernel.qnt"])
        h.run("ir-extract-lean", [RAVEN, "ir", "extract-lean", KERNEL, "-o", f"{scratch}/Kernel.lean"])
        h.run("ir-check-lean", [RAVEN, "ir", "check-lean", KERNEL, f"{scratch}/Kernel.lean"])
        h.run("ir-lean-olean", [RAVEN, "lean", "olean", f"{scratch}/Kernel.lean"],
              env=dict(os.environ, RAVEN_LEAN_SRC=str(scratch),
                       RAVEN_LEAN_OLEAN=str(scratch / "olean")))

    # Use the identical proof text for both extractions even during a concurrent edit.
    proof = Path(CORRESPONDENCE).read_text(encoding="utf-8") if not {"lean", "mutants"} <= skip else ""
    if "lean" not in skip:
        h.run("lean-prove", [RAVEN, "lean", "prove", PROOFS])
        # Correspondence: the independent contracts are proved about the
        # extracted production kernel itself, not about a re-statement of it.
        if (scratch / "Kernel.lean").exists():
            checked = scratch / "Checked.lean"
            checked.write_text(
                (scratch / "Kernel.lean").read_text(encoding="utf-8")
                + "\n"
                + proof,
                encoding="utf-8",
            )
            h.run("lean-correspondence", [RAVEN, "lean", "prove", str(checked)])
        else:
            h.run("lean-correspondence", ["false"])  # no extracted kernel: recorded as FAILED

    if "quint" not in skip:
        h.run("quint-typecheck", [RAVEN, "quint", "check", MODEL])
        h.run("quint-directed", ["quint", "test", MODEL, "--main", "usage_windows", "--backend", "rust", "--match", ".*Run"])
        traces_dir.mkdir(parents=True, exist_ok=True)
        for old in traces_dir.glob("safe_*.itf.json"):
            old.unlink()
        h.run(
            "quint-run-safe",
            [
                "quint", "run", MODEL, "--main", "usage_windows", "--backend", "rust",
                "--invariant", "safe", "--max-steps", "8", "--max-samples", str(args.max_samples),
                "--n-traces", "40", "--seed", str(args.seed),
                "--out-itf", f"{traces_dir}/safe_{{seq}}.itf.json",
            ],
        )  # fmt: skip
        for name in WITNESSES:
            h.run(
                f"quint-witness-{name}",
                [
                    "quint", "run", MODEL, "--main", "usage_windows", "--backend", "rust",
                    "--invariant", name, "--max-steps", "8", "--max-samples", "3000",
                    "--seed", str(args.seed),
                ],
                expect_fail=True, must_contain=f"❌ {name}\n",
            )  # fmt: skip

    clean_root = scratch / "clean_root"
    if "replay" not in skip:
        runner = stage_runner(h, clean_root)
        traces = sorted(glob.glob(f"{traces_dir}/safe_*.itf.json"))
        if not traces:
            print("no ITF traces: run the quint stage first", file=sys.stderr)
            return 2
        ok, _ = h.run("replay-clean", [str(runner), *traces])
        if ok:
            tamper = scratch / "tamper"
            tamper.mkdir(exist_ok=True)
            expectations = {
                "result": "result",
                "fault": "fault",
                "boundary": "raw",
                "missing_field": "steps",
                "unknown_action": "NoSuchAction",
            }
            failing = None
            for how, needle in expectations.items():
                made = None
                for t in traces:
                    dst = tamper / f"{how}.itf.json"
                    if write_tampered(Path(t), dst, how):
                        made = dst
                        break
                if made is None:
                    h.results.append({"stage": f"tamper-{how}", "status": -1, "ok": False, "log": "no trace had a tamper site"})
                    print(f"FAIL tamper-{how}: no trace had a tamper site")
                    continue
                good, _ = h.run(f"tamper-{how}", [str(runner), str(made)], expect_fail=True, must_contain=needle)
                if good and failing is None and how == "result":
                    failing = made
            if failing is not None:
                verify_shrink(h, failing, runner)

    def mutation_control():
        # Mutant: make the lower bound exclusive. Both the native tests and the
        # replay of the clean traces must notice.
        mutate = (KERNEL, boundary.text, "t_nanos > start_nanos")
        mroot = scratch / "mutant_root"
        generated = clean_root / "stage/usage_windows_replay" if "replay" not in skip else None
        mrunner = stage_runner(h, mroot, generated=generated, mutate=mutate)
        traces = sorted(glob.glob(f"{traces_dir}/safe_*.itf.json"))
        if not traces:
            print("no ITF traces: run the quint stage first", file=sys.stderr)
            return 2
        # The runner stops at the first failing trace and exits 1; exit 0 here
        # means the mutant survived every clean trace and is recorded as FAILED.
        h.run("mutant-replay", [str(mrunner), *traces], expect_fail=True, must_contain="field result: expected")
        # The same mutant must also falsify a Lean theorem about the extracted
        # kernel (the lower bound is inclusive).
        mlean = mroot / "lean"
        mlean.mkdir(parents=True, exist_ok=True)
        ok, _ = h.run(
            "mutant-ir-extract-lean",
            [RAVEN, "ir", "extract-lean", str(mroot / KERNEL), "-o", str(mlean / "Kernel.lean")],
        )
        if ok:
            mchecked = mlean / "Checked.lean"
            mchecked.write_text(
                (mlean / "Kernel.lean").read_text(encoding="utf-8")
                + "\n"
                + proof,
                encoding="utf-8",
            )
            h.run("mutant-lean", [RAVEN, "lean", "prove", str(mchecked)], expect_fail=True)
        h.run(
            "mutant-native-tests",
            ["odin", "test", str(mroot / PKG), ATTR, *STRICT, f"-out:{mroot}/usage_windows_test"],
            expect_fail=True, must_contain="test_exact_event_cost_half_open_windows()] expected",
        )

    if "mutants" not in skip and all(result["ok"] for result in h.results):
        boundary = fault_controls.Anchor("inclusive-lower-bound", KERNEL, "t_nanos >= start_nanos")
        if fault_controls.gate("verify:usage-scalar", len(h.results), [boundary], mutation_control):
            return 2

    if "bench" not in skip and not check_modes.release():
        print("benchmark: release check only", flush=True)
    elif "bench" not in skip:
        # Synthetic 1k/10k/100k matrix (sparse/dense, sorted/shuffled, 1 and 100
        # overlapping queries). The binary checks every cell against an inline
        # oracle; the runner records flags, hardware and seed in the report.
        bench_dir = scratch / "bench"
        bench_dir.mkdir(parents=True, exist_ok=True)
        bench_bin = bench_dir / "bench"
        flags = [f"-o:{check_modes.binary_mode()}", ATTR, "-vet"]
        built, _ = h.run("build-bench", ["odin", "build", f"{PKG}/bench", *flags, f"-out:{bench_bin}"])
        if built:
            h.run(
                "bench",
                [sys.executable, "-B", f"{PKG}/tools/bench.py", "--binary", str(bench_bin),
                 "--flags", " ".join(["odin", "build", f"{PKG}/bench", *flags])],
            )

    summary = scratch / "summary.json"
    summary.write_text(json.dumps(h.results, indent=2), encoding="utf-8")
    failed = [r for r in h.results if not r["ok"]]
    print(f"\n{len(h.results) - len(failed)} ok, {len(failed)} failed; summary: {summary}")
    if not h.results:
        print("CHECK FAILED: no stage ran", file=sys.stderr)
        return 2
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
