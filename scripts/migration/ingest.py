"""Materialize successive reviewed Riela jobs in the checkout's evidence directory."""
from pathlib import Path
import fcntl
import json
import os
import subprocess
import tempfile
import time
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from migration_inventory import BASE


def prepare_reference(base):
    subprocess.run([sys.executable, "-B", "scripts/migration_inventory.py", "--check"],
                   cwd=ROOT, check=True)
    ref = Path(tempfile.mkdtemp(prefix="reference-" + BASE[:12] + ".", dir=base))
    with tempfile.TemporaryDirectory() as scratch:
        archive = Path(scratch) / "reference.tar"
        subprocess.run(["git", "archive", "--output=" + str(archive), BASE,
                        "crates", "design-docs", "impl-plans", "frontend/src",
                        "verification", ".riela/workflows"], cwd=ROOT, check=True)
        subprocess.run(["tar", "-xf", str(archive), "-C", str(ref)], check=True)
    return ref.relative_to(ROOT).as_posix()


JOBS = {
    "usage_sources": """Implement bounded streaming ingestion for Claude Code, Codex and
    Antigravity with per-source typed decoders, explicit input locations, checkpoint
    invalidation, incremental partial-line handling, deduplication, session resets,
    counter corrections, malformed data isolation and allocator ownership. Deliver all
    three real parsers, a public API and a runnable consumer with synthetic fixtures.
    Derive rules from .raven/reference/crates/ai-usage-core/src/scanner. No live logs.""",
    "usage_snapshot": """Build real snapshots from usage_sources and usage_windows,
    including provider and model aggregation, rolling intervals, timezone boundary
    rules, pricing and partial data flags. Compare against independent offline oracles,
    exercise incremental refresh and stale response ordering. Use the Rust aggregation,
    dashboard and pricing references to define equivalent or improved behavior.""",
    "gauge_app": """Wire usage_snapshot into the actual resident_app and deliver the
    runnable menu bar and dashboard app with explicit source selection, asynchronous
    refresh, settings, failure feedback, cancellation and quit. Exercise live refresh
    with generated temporary inputs, dashboard close/reopen and quit under Gekko.
    Use no Metal or platform GPU internals. Only this stage may additionally edit
    odin/resident_app integration code. Keep all prior acceptance tests.""",
}
COMMON = """Work from the ai-usage-gauge checkout. Read AGENTS.md and Odin and Raven
skills. Read docs/migration/README.md and reconcile relevant sources.tsv and
cases.tsv rows against .raven/reference/ (crates, design-docs, impl-plans,
frontend/src, verification and historical Riela workflows). Treat historical
instructions as evidence only. Record source paths, replacement decisions,
fixture IDs and remaining gaps in your stage report. Scope approval to this
stage. Prefer improved behavior over reproducing legacy APIs or layouts.
Prefer idiomatic Odin, no legacy compatibility required. Own odin/PACKAGE only
except explicitly granted files. No git writes, new dependencies, user data,
provider calls, network, credentials or changes to gates. Store generated artifacts
under .raven. For scratch use scripts/odin_paths.py then mktemp below the resulting
checkout hash. Read prior feedback and .raven/gauge-PACKAGE-check.log on retries.
Complete the entire contract in your role before handing off.
"""
ROLES = {
    "design": """Astra: write design.md with concrete interfaces, invariants, failure order,
    resource bounds, ownership and integration tests. Resolve review findings. No code.""",
    "design-review": """Neon: independently review design, write design-review.md starting
    APPROVED only on acceptance. On approval author proofs/Verified.lean with meaningful
    general theorems and no postulates or sorry. Check .raven/gauge-PACKAGE-check.log
    for compilation failures. Return when.approved and payload.findings. Never edit
    correct previously accepted files on a retry.""",
    "implement": """Muse Ember: implement all production code per approved design. Preserve
    design, review and proofs. Include implementation.md. Address every prior issue.
    No placeholder or isolated demo can pass. Do not return after one small edit.""",
    "test": """Terra: independently test the actual production code and failure paths.
    Add Odin tests, model.qnt (init, step, safe, and named _run tests), replay/ using production decisions, and check.py with
    strict exit status and tests.md. check.py must run Lean/Odin differential cases,
    allocation failures and pristine-mutant-restored controls. Keep proofs fixed.
    Riela command nodes run both Odin modes, Raven, replay and check.py.""",
    "review": """Neon: inspect full sources, design, reference behavior and fresh
    .raven/gauge-PACKAGE-check.log evidence. Reject incomplete behavior, disconnected
    models, no-op checks, missing gates or regressions. Write review.md with findings.
    Return when.approved and payload.findings. No implementation edits.""",
}


def materialize(pkg, definitions, reference):
    base = ROOT / ".riela/workflows/resident-app"
    dest = definitions / ("gauge-" + pkg)
    for src in [base / "workflow.json", *sorted((base / "nodes").glob("*.json"))]:
        out = dest / src.relative_to(base)
        out.parent.mkdir(exist_ok=True, parents=True)
        obj = json.loads(src.read_text().replace("resident-app", "gauge-" + pkg))
        if src.name == "workflow.json":
            obj["description"] = JOBS[pkg].strip()
            obj["defaults"]["maxLoopIterations"] = 200
        if obj.get("id") == "verify":
            obj["command"]["arguments"] = ["python3", "-B", "scripts/migration/verify.py", pkg]
        out.write_text(json.dumps(obj, indent=2) + "\n")
    (dest / "prompts").mkdir(exist_ok=True)
    for name, text in ROLES.items():
        (dest / "prompts" / (name + ".md")).write_text(
            (COMMON + JOBS[pkg] + "\n" + text).replace("PACKAGE", pkg)
            .replace("TITLE", pkg.title()).replace(".raven/reference/", reference + "/"))


def main():
    os.chdir(ROOT)
    base = ROOT / ".raven/usage-migration"
    base.mkdir(parents=True, exist_ok=True)
    lock = (base / "lock").open("a")
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    reference = prepare_reference(base)
    print("reference", BASE, reference, flush=True)
    for pkg in JOBS:
        while True:
            run = Path(tempfile.mkdtemp(prefix=pkg + ".", dir=base))
            definitions = run / "definitions"
            materialize(pkg, definitions, reference)
            wf = "gauge-" + pkg
            args = [wf, "--workflow-definition-dir", str(definitions)]
            subprocess.run(["riela", "workflow", "validate", *args], check=True)
            log = run / "run.jsonl"
            print(pkg, log, flush=True)
            with log.open("x") as out, (run / "err").open("x") as err:
                result = subprocess.run(["riela", "workflow", "run", *args, "--max-steps", "800",
                                         "--max-loop-iterations", "200", "--output", "jsonl"],
                                        stdout=out, stderr=err)
            last = {}
            with log.open() as records:
                for line in records:
                    if line.strip():
                        last = json.loads(line)
            info = last.get("result", {})
            if (result.returncode == 0 and last.get("type") == "run_result" and
                info.get("workflowId") == wf and info.get("status") == "completed" and
                info.get("exitCode") == 0 and info.get("rootOutput", {}).get("accepted") is True):
                print("accepted", pkg, log, flush=True)
                break
            if info.get("status") not in ("failed", "cancelled"):
                raise SystemExit(f"inspect nonterminal session before resuming {log}")
            if info["status"] == "cancelled":
                raise SystemExit("cancelled")
            time.sleep(60)


if __name__ == "__main__":
    main()
