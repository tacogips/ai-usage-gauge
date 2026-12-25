#!/usr/bin/env python3
"""Verification driver for odin/usage_sources.

    mise exec -- python3 -B odin/usage_sources/check.py

Run from the repository root. Foreground only; every stage logs to a fresh
`.raven/usage_sources.<random>/` directory and any failure fails the run.
No stage is skipped: a missing quint/lean/odin/raven tool is an error.

Stages: Lean proof audit -> Odin package tests (none; speed in the release check) -> Quint
typecheck, directed `*_run` tests with ITF traces, and seeded random runs
through `step` (audited independently of the directed traces)
-> ITF trace replay through the production Odin decisions (with a tampered
trace negative control) -> Lean/Odin differential decision table compared
against an independent Python oracle -> external consumer (synthetic
fixtures, tampered-fixture negative control) -> dependency closure ->
production-code mutant control (pristine passes, mutant fails package
tests, trace replay and the consumer in both optimization modes, restored
passes). TLC checks all eight-transition prefixes of the scanner.
Trace coverage and test-build-tag isolation are audited in-process before
success is reported.
"""

import json
import os
import re
import secrets
import shutil
import subprocess
import sys
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

ROOT = Path.cwd()
PKG = Path("odin/usage_sources")
SCRATCH = ROOT / ".raven" / f"usage_sources.{secrets.token_hex(6)}"
FAILURES = []

REQUIRED_RES = {
    "Reuse", "Resume", "Rescan", "Published", "Append", "Discard",
    "Complete", "Oversized", "Session", "Turn", "Candidate",
    "CandidateIgnored", "Rollback", "Overflow",
}
U64MAX = 2**64 - 1


def run(name, cmd, expect=0):
    """expect: exact exit code, or "nonzero" for any nonzero code."""
    log = SCRATCH / f"{name}.log"
    print(f"== {name}: {' '.join(str(c) for c in cmd)}", flush=True)
    with log.open("w") as fh:
        proc = subprocess.run(cmd, cwd=ROOT, stdout=fh, stderr=subprocess.STDOUT)
    text = log.read_text(errors="replace")
    print(text[-2000:] if len(text) > 2000 else text, end="" if text.endswith("\n") else "\n")
    ok = (proc.returncode != 0) if expect == "nonzero" else (proc.returncode == expect)
    print(f"== {name}: exit {proc.returncode} (want {expect}) log={log.relative_to(ROOT)} "
          f"{'ok' if ok else 'FAIL'}", flush=True)
    if not ok:
        FAILURES.append(name)
    return ok


def parse_table(text):
    out = {}
    for line in text.splitlines():
        line = line.strip()
        if "=" in line and not line.startswith(("replay", "==")):
            k, v = line.split("=", 1)
            out[k] = v
    return out


# --- Independent Python oracle for the differential table -------------------
# Written from design.md rules, not from the Odin or Lean bodies.

def ckpt_oracle(present, binding, reliable, identity, stamps, complete, observed, size):
    if not present or not binding or not reliable or not identity or complete > observed or size < observed:
        return "Rescan"
    if size == observed:
        return "Reuse" if stamps else "Rescan"
    return "Growth"


def frame_oracle(limit, data):
    length, discarding, comp, over = 0, False, 0, 0
    for b in data:
        if b == 10:
            if discarding:
                over += 1
            else:
                comp += 1
            length, discarding = 0, False
        elif discarding:
            pass
        elif length >= limit:
            discarding = True
        else:
            length += 1
    return f"{str(discarding).lower()},{length},{comp},{over}"


def winner_oracle(src, old, new):
    if src != "claude":
        return "true"
    return "true" if new >= old else "false"


def codex_oracle(ops):
    ctx = {"session": "stem", "model": "", "effort": "", "directory": ""}
    for op in ops:
        if op[0] == "turn":
            if op[1]:
                ctx["model"] = op[1]
                ctx["effort"] = op[2]
        else:  # meta
            if op[1] and op[1] != ctx["session"]:
                ctx["session"] = op[1]
                ctx["model"] = ctx["effort"] = ""
            ctx["directory"] = op[2]
    return f'{ctx["session"]}|{ctx["model"]}|{ctx["effort"]}|{ctx["directory"]}'


# H4 post-read recheck: (same_file, old_size, new_size, stamps, eligible).
RECHECK_CASES = [
    ("r0", (True, 8, 8, True, False)),
    ("r1", (True, 8, 8, False, True)),
    ("r2", (False, 8, 8, True, True)),
    ("r3", (True, 8, 7, True, True)),
    ("r4", (True, 8, 9, True, False)),
    ("r5", (True, 8, 9, False, True)),
    ("r6", (False, 8, 9, True, True)),
]


def recheck_oracle(same, old, new, stamps, eligible):
    # Written from the H4 contract: replacement/shrink reject; equal size needs
    # matching stamps; growth is rejected unless the file is append-only.
    if not same or new < old:
        return "Changed"
    if new == old:
        return "Accept" if stamps else "Changed"
    return "Verify_Tail" if eligible else "Changed"


CKPT_CASES = [
    ("c0", (False, True, True, True, True, 0, 0, 0)),
    ("c1", (True, True, True, True, True, 0, 0, 0)),
    ("c2", (True, True, True, True, False, 0, 0, 0)),
    ("c3", (True, True, True, True, True, 5, 8, 8)),
    ("c4", (True, True, True, True, False, 5, 8, 8)),
    ("c5", (True, True, True, True, True, 5, 8, 7)),
    ("c6", (True, True, True, True, True, 5, 8, 9)),
    ("c7", (True, True, True, True, True, 9, 8, 8)),
    ("c8", (True, True, True, True, True, 8, 8, 8)),
    ("c9", (True, True, True, True, True, 0, 0, 1)),
    ("c10", (True, True, True, True, True, U64MAX, U64MAX, U64MAX)),
    ("c11", (True, False, True, True, True, 5, 8, 8)),
]
FRAME_CASES = [
    ("f0", 4, b""),
    ("f1", 4, b"a\n"),
    ("f2", 4, b"abcd\n"),
    ("f3", 4, b"abcde\nz\n"),
    ("f4", 2, b"a\r\n"),
    ("f5", 2, b"a\rx\n"),
    ("f6", 0, b"\n"),
    ("f7", 0, b"a\n"),
    ("f8", 4, b"ab"),
    ("f9", 2, b"abx"),
]
UNCACHED_CASES = [
    ("u0", 0, 0), ("u1", 10, 3), ("u2", 3, 10), ("u3", 5, 5),
    ("u4", U64MAX, 0), ("u5", 0, U64MAX), ("u6", U64MAX, U64MAX), ("u7", 1, 0),
]
WINNER_CASES = [
    ("w0", "claude", (5, 0), (4, 999)),
    ("w1", "claude", (5, 1), (5, 1)),
    ("w2", "claude", (5, 1), (5, 0)),
    ("w3", "claude", (5, 0), (6, 0)),
    ("w4", "claude", (-3, 0), (-4, 0)),
    ("w5", "codex", (99, 0), (0, 0)),
    ("w6", "antigravity", (99, 0), (0, 0)),
    ("w7", "codex", (0, 0), (0, 0)),
]
T, M = "turn", "meta"
CODEX_CASES = [
    ("k0", [(T, "m", "high"), (M, "s2", "/work")]),
    ("k1", [(T, "m", "high"), (M, "", "/a")]),
    ("k2", [(T, "m", "high"), (M, "stem", "/b")]),
    ("k3", [(T, "m", "high"), (T, "", "low")]),
    ("k4", [(T, "m2", "")]),
    ("k5", [(T, "m", "high"), (M, "s3", "")]),
]


def oracle_table():
    out = {}
    for cid, args in CKPT_CASES:
        out[f"ckpt.{cid}"] = ckpt_oracle(*args)
    for cid, args in RECHECK_CASES:
        out[f"recheck.{cid}"] = recheck_oracle(*args)
    for cid, limit, data in FRAME_CASES:
        out[f"frame.{cid}"] = frame_oracle(limit, data)
    for cid, inp, cached in UNCACHED_CASES:
        out[f"uncached.{cid}"] = str(max(0, inp - cached))
    for cid, src, old, new in WINNER_CASES:
        out[f"winner.{cid}"] = winner_oracle(src, old, new)
    for cid, ops in CODEX_CASES:
        out[f"codex.{cid}"] = codex_oracle(ops)
    return out


def lean_source():
    """Verified.lean theorem functions plus a printing main (outside the
    namespace). The generated file lives only in scratch."""
    src = (PKG / "proofs" / "Verified.lean").read_text()
    tail = "\nend UsageSources\n"
    assert src.rstrip().endswith("end UsageSources"), "Verified.lean shape changed"
    src = src[: -len(tail)] if src.endswith(tail) else src.rstrip()[: -len("end UsageSources")]

    def lb(v):
        return "true" if v else "false"

    lines = []
    for cid, (present, binding, reliable, identity, stamps, complete, observed, size) in CKPT_CASES:
        lines.append(
            f'  IO.println s!"ckpt.{cid}={{ckptStr (UsageSources.chooseStep '
            f'(⟨{lb(present)}, {lb(binding)}, {lb(reliable)}, {lb(identity)}, {complete}, {observed}, {size}, '
            f'{lb(stamps)}, true⟩ : UsageSources.CheckpointInput))}}"')
    for cid, (same, old, new, stamps, elig) in RECHECK_CASES:
        lines.append(
            f'  IO.println s!"recheck.{cid}={{rcStr (UsageSources.recheckDecision '
            f'{lb(same)} {old} {new} {lb(stamps)} {lb(elig)})}}"')
    for cid, limit, data in FRAME_CASES:
        bytelist = ", ".join(str(b) for b in data)
        lines.append(f'  IO.println s!"frame.{cid}={{frameStr {limit} [{bytelist}]}}"')
    for cid, inp, cached in UNCACHED_CASES:
        lines.append(f'  IO.println s!"uncached.{cid}={{UsageSources.uncachedU64 {inp} {cached}}}"')
    srcnames = {"claude": "claude", "codex": "codex", "antigravity": "antigravity"}
    for cid, wsrc, (os_, on), (ns, nn) in WINNER_CASES:
        lines.append(
            f'  IO.println s!"winner.{cid}={{UsageSources.rankLe UsageSources.Source.{srcnames[wsrc]} '
            f'(⟨⟨{os_}, {on}⟩, 0, 0, 0⟩ : UsageSources.Candidate Nat) '
            f'(⟨⟨{ns}, {nn}⟩, 0, 1, 0⟩ : UsageSources.Candidate Nat)}}"')
    for cid, ops in CODEX_CASES:
        rows = []
        for op in ops:
            if op[0] == "turn":
                rows.append(f'(UsageSources.CodexRow.turnContext (some "{op[1]}") (some "{op[2]}"))')
            else:
                rows.append(f'(UsageSources.CodexRow.sessionMeta (some "{op[1]}") (some "{op[2]}"))')
        lines.append(
            f'  IO.println s!"codex.{cid}={{codexStr (UsageSources.runCodex codex0 [{", ".join(rows)}]).1}}"')

    helpers = '''
def ckptStr (s : UsageSources.ScanStep) : String :=
  match s with
  | .reuse => "Reuse"
  | .resume => "Growth"
  | .rescan => "Rescan"

def rcStr (d : UsageSources.RecheckDecision) : String :=
  match d with
  | .accept => "Accept"
  | .changed => "Changed"
  | .verifyTail => "Verify_Tail"

def frameStr (limit : Nat) (bytes : List UInt8) : String :=
  let (st, recs) := UsageSources.frameBytes limit (.pending []) bytes
  let comp := recs.countP (fun r => match r with | .line _ => true | .oversized => false)
  let over := recs.countP (fun r => match r with | .line _ => false | .oversized => true)
  match st with
  | .pending buf => s!"false,{buf.length},{comp},{over}"
  | .discarding => s!"true,{limit},{comp},{over}"

def codex0 : UsageSources.CodexContext :=
  { sessionId := "stem", directory := none, model := none, effort := none }

def codexStr (c : UsageSources.CodexContext) : String :=
  s!"{c.sessionId}|{c.model.getD ""}|{c.effort.getD ""}|{c.directory.getD ""}"

def frameBytesPending (limit : Nat) (bytes : List UInt8) : UsageSources.TailState :=
  (UsageSources.frameBytes limit (.pending []) bytes).1

'''
    # frameStr matches on TailState constructors unqualified via the st type;
    # Lean resolves `.pending` from the expected type above.
    return src + "\nend UsageSources\n" + helpers + "\ndef main : IO Unit := do\n" + "\n".join(lines) + "\n"


def res_tags(trace_files):
    seen = set()
    total_states = 0
    for tf in trace_files:
        doc = json.loads(tf.read_text(encoding="utf-8"))
        states = doc.get("states", [])
        total_states += len(states)
        for st in states:
            tag = (st.get("st") or {}).get("res", st.get("res"))
            if tag:
                seen.add(tag)
    return seen, total_states


def audit_traces(trace_files):
    problems = []
    seen, total_states = res_tags(trace_files)
    missing = REQUIRED_RES - seen
    if missing:
        problems.append(f"traces never exercised res tags: {sorted(missing)}")
    if total_states == 0:
        problems.append("zero trace states")
    return problems


# Tags that directed *_run witnesses may produce directly; they must also
# be reachable through `step` alone (seeded random runs), never masked by
# unioning directed traces with random ones.
STEP_REQUIRED_RES = {"Rescan", "CandidateIgnored"}


def check_bound(raven, quint):
    # TLC can explore past the CLI simulation horizon. Count transitions
    # in a separate wrapper so replay retains the scanner's original state.
    model = ROOT / PKG / "bounded.qnt"
    actions = ["--init", "boundedInit", "--step", "boundedStep"]
    work = SCRATCH / "tlc-work"
    work.mkdir()
    log = SCRATCH / "quint-tlc.log"
    cmd = [str(raven), "quint", "verify", str(model), "--backend", "tlc",
           *actions, "--invariant", "boundedSafe"]
    print("== quint-tlc:", cmd, flush=True)
    with log.open("w") as out:
        proc = subprocess.run(cmd, cwd=work, stdout=out, stderr=subprocess.STDOUT,
                              env=dict(os.environ, TMPDIR=str(work), TMP=str(work), TEMP=str(work)))
    text = log.read_text(errors="replace")
    print(text[-1200:], flush=True)
    if (proc.returncode or ", 0 states left on queue." not in text or
            "The depth of the complete state graph search is 9." not in text or
            "[ok] No violation found" not in text):
        FAILURES.append("quint-tlc")
        return

    # Prevent an accidentally shortened bound from silently passing.
    trace = SCRATCH / "depth.itf.json"
    if run("depth-control", [quint, "run", str(model), "--backend", "rust", *actions,
            "--invariant", "belowLimit", "--seed", "42", "--max-samples", "1",
            "--max-steps", "8", "--out-itf", str(trace)], expect=1):
        report = (SCRATCH / "depth-control.log").read_text()
        depths = [state["depth"] for state in json.loads(trace.read_text())["states"]]
        if ("Invariant violated" not in report or "belowLimit" not in report or
                depths != [{"#bigint": str(i)} for i in range(9)]):
            FAILURES.append("depth-control")


def main():
    SCRATCH.mkdir(parents=True, exist_ok=True)
    raven = ROOT / ".raven" / "raven"
    if not raven.exists():
        print("missing .raven/raven; run `mise run build:port-raven` first")
        return 1
    for tool in ("odin", "quint", "lean", "python3"):
        if shutil.which(tool) is None:
            print(f"missing required tool on PATH: {tool} (run via `mise exec --`)")
            return 1
    ver = subprocess.run(["quint", "--version"], capture_output=True, text=True, errors="replace")
    if ver.returncode != 0 or not re.search(r"\b0\.35\.", ver.stdout + ver.stderr):
        print(f"quint 0.35.x required, got: {(ver.stdout + ver.stderr).strip()!r}")
        return 1
    quint = shutil.which("quint")

    run("lean", [str(raven), "lean", "prove", str(PKG / "proofs" / "Verified.lean")])
    for mode in check_modes.modes():
        run(f"test-{mode}", [
            "odin", "test", str(PKG), "-vet", f"-o:{mode}",
            "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
            "-define:ODIN_TEST_THREADS=1",
            f"-out:{SCRATCH}/{mode}",
        ])
    run("quint-check", [str(raven), "quint", "check", str(PKG / "model.qnt")])

    # Directed Quint runs with one ITF trace per run (required: no skip).
    traces_dir = SCRATCH / "traces"
    traces_dir.mkdir()
    run("quint-test", [quint, "test", str(PKG / "model.qnt"), "--match", "_run$",
                       "--backend", "rust",
                       "--out-itf", str(traces_dir / "{test}_{seq}.itf.json")])
    # Seeded random runs through `step` alone for broader transition
    # coverage; audited separately below so directed witnesses cannot mask
    # a dead step transition.
    step_traces = []
    for seed in (42, 7, 99, 12345, 2024, 555):
        step_trace = SCRATCH / f"random-{seed}.itf.json"
        if run(f"quint-run-{seed}", [quint, "run", str(PKG / "model.qnt"), "--backend", "rust",
                                     "--seed", str(seed), "--max-steps", "60",
                                     "--invariants", "safe", "--out-itf", str(step_trace)]):
            step_traces.append(step_trace)

    check_bound(raven, quint)

    trace_files = sorted(traces_dir.glob("*.itf.json"))
    trace_files.extend(step_traces)
    expected_runs = len(re.findall(r"^\s*run\s+(\w+_run)\b",
                                   (PKG / "model.qnt").read_text(), re.M))
    directed_ok = len([t for t in trace_files if t.parent == traces_dir]) == expected_runs
    single = [t for t in trace_files if len(json.loads(t.read_text()).get("states", [])) == 1]
    multi = [t for t in trace_files if t not in single]
    if not directed_ok:
        print(f"check: expected {expected_runs} directed traces, got {len(trace_files)} total")
        FAILURES.append("quint-trace-count")
    if single:
        print(f"check: every directed run must produce a multi-state trace, got {[t.name for t in single]}")
        FAILURES.append("quint-single-trace")
    for p in audit_traces(trace_files):
        print(f"check: {p}")
        FAILURES.append("trace-audit")
    step_seen, _ = res_tags(step_traces) if step_traces else (set(), 0)
    step_missing = STEP_REQUIRED_RES - step_seen
    if step_missing:
        print(f"check: step traces never exercised res tags: {sorted(step_missing)}")
        FAILURES.append("trace-audit-step")

    # Replay: directed checks, then every multi-state trace through production.
    run("replay-build", ["odin", "build", str(PKG / "replay"), "-vet", "-o:none",
                         f"-out:{SCRATCH}/replay"])
    run("replay-directed", [str(SCRATCH / "replay")])
    if multi:
        run("replay-traces", [str(SCRATCH / "replay")] + [str(t) for t in multi])
    # Tampered trace negative control: flip one generation, replay must reject.
    if multi:
        bad = SCRATCH / "tampered.itf.json"
        doc = json.loads(multi[0].read_text())
        doc["states"][-1].setdefault("st", {})["gen"] = {"#bigint": "999"}
        bad.write_text(json.dumps(doc))
        run("replay-tampered", [str(SCRATCH / "replay"), str(bad)], expect="nonzero")

    # Lean/Odin differential table vs the independent Python oracle.
    oracle = oracle_table()
    table_log = SCRATCH / "odin-table.log"
    proc = subprocess.run([str(SCRATCH / "replay"), "--table"], cwd=ROOT,
                          stdout=table_log.open("w"), stderr=subprocess.STDOUT)
    odin_table = parse_table(table_log.read_text(errors="replace")) if proc.returncode == 0 else {}
    if proc.returncode != 0 or odin_table != oracle:
        print("check: Odin differential table != oracle")
        for k in sorted(set(oracle) | set(odin_table)):
            if oracle.get(k) != odin_table.get(k):
                print(f"  {k}: oracle={oracle.get(k)!r} odin={odin_table.get(k)!r}")
        FAILURES.append("differential-odin")
    diff_src = SCRATCH / "Differential.lean"
    diff_src.write_text(lean_source())
    run("lean-differential", ["mise", "exec", "--", "lean", "--run", str(diff_src)])
    lean_log = (SCRATCH / "lean-differential.log").read_text(errors="replace")
    lean_table = parse_table(lean_log)
    if lean_table != oracle:
        print("check: Lean differential table != oracle")
        for k in sorted(set(oracle) | set(lean_table)):
            if oracle.get(k) != lean_table.get(k):
                print(f"  {k}: oracle={oracle.get(k)!r} lean={lean_table.get(k)!r}")
        FAILURES.append("differential-lean")

    run("consumer-build", ["odin", "build", str(PKG / "consumer"), "-vet", "-o:none",
                           f"-out:{SCRATCH}/consumer"])
    fixture = SCRATCH / "fixture"
    fixture.mkdir()
    for src in sorted((PKG / "consumer" / "fixtures").glob("*.jsonl")):
        shutil.copy(src, fixture / src.name)
    run("consumer", [str(SCRATCH / "consumer"), str(fixture)])
    # Production-build visibility probe: test-only symbols must not be
    # linked into the consumer binary built from production sources.
    blob = (SCRATCH / "consumer").read_bytes()
    for needle in (b"scanner_cold_mixed_and_reuse", b"claude_row1", b"split_parity_loop"):
        if needle in blob:
            print(f"check: test symbol {needle!r} leaked into production consumer binary")
            FAILURES.append("test-leak-probe")

    # Test-isolation audit: every *_test.odin carries #+test on line 1 and
    # no production file imports core:testing, so test symbols and the
    # testing package never leak into production builds.
    for tf in sorted(PKG.glob("*_test.odin")):
        first = tf.read_text(errors="replace").splitlines()[0] if tf else ""
        if first != "#+test":
            print(f"check: {tf} lacks #+test on line 1")
            FAILURES.append("test-tag-audit")
    for pf in sorted(PKG.glob("*.odin")):
        if pf.name.endswith("_test.odin"):
            continue
        if "core:testing" in pf.read_text(errors="replace"):
            print(f"check: production file {pf} imports core:testing")
            FAILURES.append("test-tag-audit")

    deps = ROOT / ".agents/skills/odin-package-design/scripts/deps.py"
    if deps.exists():
        run("deps", ["mise", "exec", "--", "python3", str(deps),
                     "odin/usage_sources/consumer", "--require", "odin/usage_sources"])
    else:
        FAILURES.append("deps-missing")

    # Negative control: tamper one fixture counter; the consumer must reject it.
    bad_fix = SCRATCH / "fixture-bad"
    shutil.copytree(fixture, bad_fix)
    for src in sorted((PKG / "consumer" / "fixtures").glob("*.jsonl")):
        shutil.copy(src, bad_fix / src.name)
    claude = bad_fix / "claude.jsonl"
    claude.write_text(claude.read_text().replace('"input_tokens":4', '"input_tokens":9'))
    run("consumer-tampered", [str(SCRATCH / "consumer"), str(bad_fix)], expect=1)

    # Production-code mutant control: pristine passed above; a mutant in the
    # production uncached_input must fail tests and the differential table,
    # and the restored (actual) tree must pass again afterwards.
    mutant_pkg = SCRATCH / "mutant" / "usage_sources"
    shutil.copytree(PKG, mutant_pkg, ignore=shutil.ignore_patterns("__pycache__"))
    trans = mutant_pkg / "transitions.odin"
    body = trans.read_text()
    needle = "return input - cached"
    if body.count(needle) != 1:
        print(f"check: mutant needle count {body.count(needle)} != 1")
        FAILURES.append("mutant-setup")
    else:
        trans.write_text(body.replace(needle, "return input - cached + 1"))
        for mode in check_modes.modes():
            run(f"mutant-tests-{mode}", ["odin", "test", str(mutant_pkg), "-vet", f"-o:{mode}",
                                        "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                                        "-define:ODIN_TEST_THREADS=1",
                                        f"-out:{SCRATCH}/mutant-{mode}"], expect="nonzero")
        run("mutant-replay-build", ["odin", "build", str(mutant_pkg / "replay"), "-vet",
                                    "-o:none", f"-out:{SCRATCH}/mutant-replay"])
        # Exercise trace replay (not only directed checks) on the mutant.
        run("mutant-replay", [str(SCRATCH / "mutant-replay")] + [str(t) for t in multi],
            expect="nonzero")
        run("mutant-consumer-build", ["odin", "build", str(mutant_pkg / "consumer"), "-vet",
                                      "-o:none", f"-out:{SCRATCH}/mutant-consumer"])
        # The pristine consumer above appends a correction row to `fixture`
        # in place, so the mutant must run against a fresh pristine copy;
        # reuse of the dirty fixture fails on identity for any binary.
        mutant_fixture = SCRATCH / "mutant-fixture"
        mutant_fixture.mkdir()
        for src in sorted((PKG / "consumer" / "fixtures").glob("*.jsonl")):
            shutil.copy(src, mutant_fixture / src.name)
        run("mutant-consumer", [str(SCRATCH / "mutant-consumer"), str(mutant_fixture)], expect=1)
        mclog = (SCRATCH / "mutant-consumer.log").read_text(errors="replace")
        if "FAIL codex counters" not in mclog:
            print("check: mutant-consumer did not fail on the mutated counter check")
            FAILURES.append("mutant-consumer")
        mlog = SCRATCH / "mutant-table.log"
        mproc = subprocess.run([str(SCRATCH / "mutant-replay"), "--table"], cwd=ROOT,
                               stdout=mlog.open("w"), stderr=subprocess.STDOUT)
        mtable = parse_table(mlog.read_text(errors="replace")) if mproc.returncode == 0 else {}
        if mtable == oracle:
            print("check: mutant differential table unexpectedly matches oracle")
            FAILURES.append("mutant-table")
        for mode in check_modes.modes():
            run(f"test-restored-{mode}", ["odin", "test", str(PKG), "-vet", f"-o:{mode}",
                                          "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                                          "-define:ODIN_TEST_THREADS=1",
                                          f"-out:{SCRATCH}/restored-{mode}"])

    if FAILURES:
        print(f"check: FAIL stages={','.join(sorted(set(FAILURES)))} scratch={SCRATCH}")
        return 1
    print(f"check: ok scratch={SCRATCH}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
