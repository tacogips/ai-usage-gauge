"""Materialize successive reviewed Riela jobs in the checkout's evidence directory."""
from pathlib import Path
from collections import deque
import re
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
    "dashboard_surface": """Integrate Gekko's public window appearance API in the actual
    resident dashboard. Study crates/ai-usage-app/src/ui/mod.rs, window/backdrop/design.md
    under vendor/gekko, dashboard_scene, dashboard_paint and the resident host. The
    production dashboard requests behind-window blur and a transparent title bar.
    Preserve controls, focus, hit testing, legibility and fully opaque text and chart
    ink. Remove occluding full-viewport fills on the transmitting path. Use the live
    effective appearance to select straight-alpha clears and handle reduced transparency,
    fallback, sticky downgrade, a resize and close/reopen. Keep opaque clients compatible
    with their existing explicit requests. No direct GPU, platform or AppKit calls.
    Do not change vendor files. Keep pure policy and proof/replay under odin/dashboard_surface.
    The package root must build without the gekko collection. You may additionally edit
    odin/resident_app, odin/dashboard_scene, odin/dashboard_paint and their tests for
    integration. Limit existing dependency-check edits to exact new package paths.
    Preserve prior assertions, including G2. Do not change settings or refresh policy.
    Include a real inline main-thread Odin test named dashboard_surface_live in
    odin/resident_app. It must exercise actual production paths with a generated snapshot,
    inspect effective appearance and real scene output, check text/chart contrast, usable
    controls and settings, close/reopen, balanced GPU completion, and zero idle redraws.
    Print GAUGE_SURFACE_OK on its own line only after all required checks succeed.
    The independent verifier runs this test twice with memory tracking and Metal validation.
    Exercise opaque fallback and preference changes deterministically via production
    decisions without changing OS settings. Verify pixel composition over two backings
    through public Gekko test infrastructure. Record exact observations and outstanding
    limitations. Use the real UI, never a replacement demo.""",
    "usage_storage": """Deliver Storage from docs/migration/README.md. Integrate durable
    preferences and separately disposable derived data into the real resident app.
    Also allowed: odin/gauge_app including app, and necessary APIs and tests under
    usage_sources and usage_snapshot. Preserve every existing check and verifier.
    Use the exclusive state directory and explicit source selection. Bound parsing,
    version the format and define startup precedence. Never persist credentials,
    raw conversations or source lines. No GUI imports in the storage library.
    Restore selected sources, names, dashboard preferences and reset policy after
    restart and cache eviction. Preserve corrupt or newer settings without silently
    replacing them. Publish complete generations via atomic replacement. Key by
    source identity, schema, parser and pricing generation. Handle rotation,
    truncation, partial records, stale results, corruption, short writes and OOM.
    Measure cold and warm load, filtered query latency and memory on fixed corpora.
    Require cold rebuild equivalence and no reparsing of unchanged session bodies.
    check.py must exercise production persistence, scanner, snapshot and app startup
    on isolated generated files, process death before and after commit, restart,
    cache clear and precise mutation controls. No real data or OS preference edits.
    Add integration tests in odin/gauge_app/app. Both app modes are required.""",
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
    "test": """Muse Ember: independently test the actual production code and failure paths.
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


def restart(name, events):
    if len(events) < 4:
        return
    step, budget, end, error = events[-4:]
    session = end.get("sessionId", "")
    if not re.fullmatch(re.escape(name) + r"-session-[0-9]+", session):
        return
    if any(e.get("sessionId") != session for e in events[-4:]):
        return
    if any(e.get("workflowId") != name for e in (step, budget, end)):
        return
    # A resumed CLI session emits session_failure rather than run_result.
    # Bind its exception text to the immediately preceding budget diagnostic.
    if error.get("type") == "session_failure":
        diagnostic = budget.get("loopBudgetDiagnostic")
        if (error.get("exitCode") != 1
                or error.get("error") != f'loopBudgetExceeded("{diagnostic}")'
                or error.get("status", "failed") != "failed"):
            return
    elif (error.get("exitCode") != 1 or error.get("failureKind") != "budgetExceeded" or error.get("target") != name
          or error.get("persistedSession") is not True or error.get("status") != "failed"):
        return
    if (step.get("type") != "step_completed" or budget.get("type") != "budget_exceeded"
            or budget.get("loopBudgetAction") != "fail"
            or not str(budget.get("loopBudgetDiagnostic")).startswith("loop budget exceeded: session wall-clock ")
            or not budget.get("loopBudgetElapsedMs", 0) > budget.get("loopBudgetMaxWallClockMs", 0) > 0
            or end.get("type") != "session_completed" or end.get("status") != "failed"
            or end.get("workflowId") != name or end.get("exitCode") != 1):
        return
    entry = end.get("currentStepId")
    if not entry or any(e.get("currentStepId") != entry for e in (step, budget)):
        return
    if entry in ("review", "accepted"):
        entry = "verify"
    if entry in ("design", "design-review", "implement", "test", "verify"):
        return session, entry


def expired_entry(base, pkg):
    logs = list(base.glob(pkg + ".*/run.jsonl"))
    if not logs:
        return None
    latest = max(logs, key=lambda p: p.stat().st_mtime_ns)
    with latest.open() as records:
        tail = [json.loads(line) for line in deque(records, 4)]
    return restart("gauge-" + pkg, tail)


def main(*, recheck_sources=False, surface_only=False, storage_only=False):
    os.chdir(ROOT)
    base = ROOT / ".raven/usage-migration"
    base.mkdir(parents=True, exist_ok=True)
    lock = (base / "lock").open("a")
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    reference = prepare_reference(base)
    print("reference", BASE, reference, flush=True)
    selected = ("usage_storage",) if storage_only else ("dashboard_surface",) if surface_only else JOBS
    for pkg in selected:
        if pkg == "usage_sources" and recheck_sources:
            stage = ROOT / "odin" / pkg
            if ((stage / "design-review.md").read_text().splitlines()[0] != "APPROVED"
                    or not (stage / "proofs/Verified.lean").is_file()):
                raise SystemExit("source recheck requires a reviewed design and proof")
            pending = None
        else:
            pending = expired_entry(base, pkg)
        while True:
            run = Path(tempfile.mkdtemp(prefix=pkg + ".", dir=base))
            definitions = run / "definitions"
            materialize(pkg, definitions, reference)
            wf = "gauge-" + pkg
            args = [wf, "--workflow-definition-dir", str(definitions)]
            subprocess.run(["riela", "workflow", "validate", *args], check=True)
            if pkg == "usage_sources" and recheck_sources:
                args.extend(["--entry-step", "verify"])
                recheck_sources = False
            elif pending:
                old_session, entry = pending
                print("Continuing expired session", old_session, "at", entry, flush=True)
                args.extend(["--entry-step", entry])
                pending = None
            log = run / "run.jsonl"
            print(pkg, log, flush=True)
            with log.open("x") as out, (run / "err").open("x") as err:
                result = subprocess.run(["riela", "workflow", "run", *args, "--max-steps", "800",
                                         "--max-loop-iterations", "200", "--output", "jsonl"],
                                        stdout=out, stderr=err)
            with log.open() as records:
                events = [json.loads(line) for line in deque(records, 4)]
            if result.returncode == 1:
                pending = restart(wf, events)
                if pending:
                    continue
            last = events[-1] if events else {}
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
    import argparse
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--storage-only", action="store_true",
                      help="run persistence against the reviewed resident application")
    mode.add_argument("--surface-only", action="store_true",
                        help="run dashboard composition in a separate checkout with resident code")
    mode.add_argument("--recheck-sources", action="store_true",
                        help="verify an existing approved scanner design after a workflow change")
    main(**vars(parser.parse_args()))
