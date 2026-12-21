#!/usr/bin/env python3
"""Verification driver for odin/tray_model.

    mise exec -- python -B odin/tray_model/check.py

Run from the repository root. Never recurses into `mise run test`. Everything
is foreground. It fails on any missing stage, missing required artifact,
nonzero or unexpected exit, leak, incomplete log, uncovered trace behaviour or
ineffective negative control. All generated files live in a fresh
`.raven/tray-model.<random>/`. The driver never writes into the source tree:
`oracle_vectors.py --check` compares the checked-in vectors with a regeneration.

Order: harness self-checks -> static artifacts -> oracle vectors -> package
tests (debug, speed) -> consumer, dependency closure and linkage -> Lean ->
Quint (typecheck, directed, random, witnesses, bounded TLC) -> ITF replay
against the real Odin transitions -> tampered-trace controls -> mutation
controls (only after every clean stage above passed) -> clean recheck.

The masks and usage bars are checked against tests/tray_reference.
The Lean stage also runs the proved definitions through proofs/OracleDriver.lean
and requires production Odin to agree case by case. Outstanding evidence is
listed in implementation.md ("Missing evidence").
"""

import glob
import hashlib
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import time
from pathlib import Path

CHECKOUT = Path(__file__).resolve().parents[2]
PKG = Path("odin/tray_model")
UW = Path("odin/usage_windows")
RAVEN = CHECKOUT / ".raven"
DEPS_PY = Path(".agents/skills/odin-package-design/scripts/deps.py")
ATTRS = "-custom-attribute:raven_checked,raven_wrap"
BAD_MEM = "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
MIN_TESTS = 70  # package tests, Python oracle tests, edge tests and Lean oracle tests
MIN_DIRECTED = 10
SEED = "20261215"
LEAK_RE = r"leaks|bad frees|memory leak|bad free|incorrect free"
PARSER_DIAGNOSTIC = r"(?i:\bUnexpected_Token\b)"
READ_FAILURE = r"(?i:permission[_ ]denied|read[_ ](?:failure|error)|no such file|not found)"

REQUIRED_TOOLS = ["odin", "python3", "otool", "quint", "java"]
REQUIRED_ARTIFACTS = [
    PKG / "proofs" / "TrayModel.lean",
    PKG / "model" / "tray_model.qnt",
    PKG / "replay" / "main.odin",
    PKG / "tools" / "oracle_vectors.py",
    PKG / "tools" / "gen_masks.py",
    PKG / "tools" / "scan.py",
    PKG / "bar_reference_test.odin",
    PKG / "consumer" / "main.odin",
    PKG / "model_test.odin",
    PKG / "model_more_test.odin",
    PKG / "oracle_vectors_test.odin",
    PKG / "model_edge_test.odin",
    PKG / "oracle_lean_test.odin",
    PKG / "oracle_lean_seed.txt",
    PKG / "proofs" / "OracleDriver.lean",
    PKG / "tools" / "lean_oracle.py",
    DEPS_PY,
]
WITNESSES = [
    "noOk", "noNoChange", "noStale", "noForeign", "noDisabled", "noUnknown",
    "noExhausted", "noClosed", "noUnpublished", "noQuitOk", "noInvalidInstance", "noAlready", "noUninit", "noClickOk",
]
# Directed scenarios end with a marker state; every one must appear in the
# exported traces and be replayed.
REQUIRED_MARKERS = {
    "AcceptedToggle", "LastPie", "RejectedClicks", "TerminalQuit", "UnchangedInput", "ResetOnlyTick",
    "SameLabelFraction", "Approval", "CustomClear", "BudgetCoupled", "DashboardReopen",
}
DIRECTED_ENDINGS = {
    "acceptedToggleRun": "AcceptedToggle", "lastPieMarkerRun": "LastPie",
    "rejectedClicksRun": "RejectedClicks", "terminalQuitMarkerRun": "TerminalQuit",
    "equalUpdateKeepsGenerationRun": "UnchangedInput", "resetOnlyTickRun": "ResetOnlyTick",
    "sameLabelFractionRun": "SameLabelFraction", "approvalRun": "Approval",
    "customRefreshClearRun": "CustomClear", "budgetCoupledRun": "BudgetCoupled",
    "dashboardReopenRun": "DashboardReopen",
    "visibleCreditUpdateRun": "VisibleCreditUpdate",
    "hiddenCreditUpdateRun": "HiddenCreditUpdate",
}
TAMPERS = ("gen", "res", "pie", "token", "obs", "chg", "intent", "intent_unused_flag")
REQUIRED_RESULTS = {
    "Ok", "NoChange", "StaleGeneration", "ForeignInstance", "DisabledAction", "UnknownAction",
    "GenerationExhausted", "Closed", "Unpublished", "Uninitialized", "InvalidInstance", "AlreadyInitialized",
}
REQUIRED_TAGS = {"Init", "Update", "Toggle", "Quit", "Refresh", "Click"}

# (name, file, old, new, count, replayed). `old` must exist exactly `count`
# times, otherwise the control is ineffective and the run fails. `replayed`
# controls must additionally make the ITF replay fail.
MUTATIONS = [
    ("stale-accepted", "model.odin", "if generation != m.generation {", "if false {", 1, True),
    ("foreign-accepted", "model.odin", "if instance != m.instance {", "if false {", 1, True),
    ("exhaustion-wraps", "model.odin", "m.generation == max(u64)", "false", 2, True),
    ("last-pie-removable", "project.odin", "!(on && checked_pies <= 1)", "true", 1, True),
    ("bar-threshold", "pixels.odin", "if v <= 15 {", "if v < 15 {", 1, False),
    ("percent-round-away", "numeric.odin", "r := math.round(x)", "r := math.floor(x + 0.5)", 1, False),
    ("title-half-even", "numeric.odin", "if twice > p || (twice == p && q & 1 == 1) {", "if twice >= p {", 1, False),
    ("hours-drop-minutes", "timefmt.odin", "u64((secs % 3600) / 60)", "0", 1, False),
    ("glyph-corrupt", "pixels.odin", "case '.': index = 12", "case '.': index = 11", 1, False),
    ("downsample-channel", "pixels.odin", "out[c] = u8((sum + s / 2) / s)", "out[c] = u8((sum + s / 2) / s) ~ 1", 1, False),
]
# Production defects that only the Lean differential oracle may catch: the
# package tests are compiled with the full Lean case file for these.
ORACLE_MUTATIONS = [
    ("oracle-title-tie", "numeric.odin", "if twice > p || (twice == p && q & 1 == 1) {", "if twice > p {", 1),
    ("oracle-until-borrow", "timefmt.odin", "if reset.nanos < now.nanos {", "if false {", 1),
    ("oracle-cents", "numeric.odin", "cents = d.mag * 100 / pow10_u128(d.scale)",
     "cents = (d.mag * 100 + pow10_u128(d.scale) / 2) / pow10_u128(d.scale)", 1),
    ("oracle-reduce-round", "pixels.odin", "out[c] = u8((sum + s / 2) / s)", "out[c] = u8(sum / s)", 1),
    ("oracle-bar-class", "pixels.odin", "if v <= 35 {", "if v < 35 {", 1),
    ("oracle-last-pie", "project.odin", "!(on && checked_pies <= 1)", "true", 1),
    ("oracle-binary-tie", "numeric.odin", "if c > 0 || (c == 0 && mant & 1 == 1) {", "if c >= 0 {", 1),
]
# A proved boundary is falsified: the proof must stop checking.
LEAN_CONTROLS = [
    ("lean-strip-bound", "s + (n - 1) * 14 ≤ 3682", "s + (n - 1) * 14 ≤ 3681"),
    ("lean-alpha-bound", "a0 + a1 + a2 + a3 ≤ 1020 ∧", "a0 + a1 + a2 + a3 ≤ 1019 ∧"),
]


# ---------------------------------------------------------------- detectors
# Small pure functions so the harness can test its own failure detection.

def has_leak(text: str) -> bool:
    return re.search(LEAK_RE, text) is not None


def log_complete(path: Path) -> bool:
    try:
        return path.read_text(encoding="utf-8", errors="replace").rstrip().endswith("[ok]")
    except OSError:
        return False


def missing_stages(stages: list[dict], required: list[str]) -> list[str]:
    seen = {s["stage"] for s in stages}
    return [name for name in required if name not in seen]


def trace_problems(files: list[str]) -> list[str]:
    if not files:
        return ["no ITF traces were produced"]
    results, tags, _ = trace_coverage(files)
    out = [f"traces never produced result {m}" for m in sorted(REQUIRED_RESULTS - results)]
    out += [f"traces never exercised action {m}" for m in sorted(REQUIRED_TAGS - tags)]
    out += [f"traces never reached scenario marker {m}" for m in sorted(REQUIRED_MARKERS - trace_markers(files))]
    for name, marker in DIRECTED_ENDINGS.items():
        matches = [Path(f) for f in files if Path(f).name == f"directed_{name}.itf.json"]
        if len(matches) != 1:
            out.append(f"directed scenario {name}: expected one trace")
            continue
        states = json.loads(matches[0].read_text(encoding="utf-8"))["states"]
        if not states or states[-1]["last"]["tag"] != "End" or states[-1]["last"]["res"] != marker:
            out.append(f"directed scenario {name}: missing final marker {marker}")
    for name, tag, result, generation in (
        ("lastPieRun", "Toggle", "DisabledAction", 1),
        ("staleAfterAcceptRun", "Toggle", "StaleGeneration", 2),
        ("foreignInstanceRun", "Toggle", "ForeignInstance", 1),
        ("unknownChartRun", "Toggle", "UnknownAction", 1),
        ("quitTerminalRun", "Update", "Closed", 2),
        ("emptyUpdateIsBudgetRun", "Update", "Ok", 2),
        ("unpublishedRun", "Toggle", "Unpublished", 0),
        ("exhaustionRun", "Toggle", "GenerationExhausted", 5),
        ("refreshAtBoundRun", "Refresh", "Ok", 5),
        ("tickKeepsLabelRun", "Update", "NoChange", 1),
    ):
        matches = [Path(f) for f in files if Path(f).name == f"directed_{name}.itf.json"]
        if len(matches) != 1:
            out.append(f"directed scenario {name}: expected one trace")
            continue
        states = json.loads(matches[0].read_text(encoding="utf-8"))["states"]
        if not states:
            out.append(f"directed scenario {name}: incomplete trace")
            continue
        last = states[-1]
        gen = last.get("gen")
        if isinstance(gen, dict):
            gen = int(gen["#bigint"])
        if last["last"]["tag"] != tag or last["last"]["res"] != result or gen != generation:
            out.append(f"directed scenario {name}: incomplete terminal state")
    for name, tag in (("sparseToggleRun", "Toggle"), ("sparseRatioRun", "Click"),
                      ("creditMenuRun", "Update"), ("vendorMasksRun", "Update"),
                      ("invalidCustomHoursRun", "Update")):
        matches = [Path(f) for f in files if Path(f).name == f"directed_{name}.itf.json"]
        if len(matches) != 1:
            out.append(f"directed scenario {name}: expected one trace")
            continue
        states = json.loads(matches[0].read_text(encoding="utf-8"))["states"]
        if not states or states[-1]["last"]["tag"] != tag or states[-1]["last"]["res"] != "Ok":
            out.append(f"directed scenario {name}: missing final {tag} action")
    menu_files = [Path(f) for f in files if Path(f).name == "directed_vendorMasksRun.itf.json"]
    if len(menu_files) == 1:
        states = json.loads(menu_files[0].read_text(encoding="utf-8"))["states"]
        if not states or states[-1].get("inp", {}).get("menu") != {"#set": []}:
            out.append("directed scenario vendorMasksRun: missing final empty menu")
    return out


def trace_markers(files: list[str]) -> set:
    found = set()
    for f in files:
        for st in json.loads(Path(f).read_text(encoding="utf-8"))["states"]:
            if st["last"]["tag"] == "End":
                found.add(st["last"]["res"])
    return found


def trace_coverage(files: list[str]) -> tuple[set, set, int]:
    results, tags, states = set(), set(), 0
    for f in files:
        doc = json.loads(Path(f).read_text(encoding="utf-8"))
        for st in doc["states"]:
            states += 1
            results.add(st["last"]["res"])
            if st["last"]["tag"] != "Start":
                tags.add(st["last"]["tag"])
    return results, tags, states


def tree_digest(root: Path) -> str:
    h = hashlib.sha256()
    # Coordinator and author notes (*.md, *.txt) and interpreter/OS litter are
    # not behavior; they may be rewritten while the run is in progress.
    def counted(p: Path) -> bool:
        return (p.is_file() and p.suffix not in (".md", ".txt", ".pyc", ".log")
                and p.name != ".DS_Store" and "__pycache__" not in p.parts)

    for f in sorted(p for p in root.rglob("*") if counted(p)):
        h.update(str(f).encode())
        h.update(f.read_bytes())
    return h.hexdigest()


def harness_selftest(scratch: Path) -> list[str]:
    """Each detector must fire on a synthetic defect. Returns problems."""
    bad: list[str] = []
    if not missing_stages([{"stage": "a"}], ["a", "b"]):
        bad.append("harness: a missing stage is not detected")
    if not trace_problems([]):
        bad.append("harness: an empty trace set is not detected")
    sparse = scratch / "directed_sparseToggleRun.itf.json"
    sparse.write_text(json.dumps({"states": [{"last": {"tag": "Start", "res": "Ok"}},
                                                {"last": {"tag": "Toggle", "res": "Ok"}}]}), encoding="utf-8")
    doc = json.loads(sparse.read_text(encoding="utf-8"))
    doc["states"].pop()
    sparse.write_text(json.dumps(doc), encoding="utf-8")
    if not any("sparseToggleRun: missing final" in p for p in trace_problems([str(sparse)])):
        bad.append("harness: dropped sparse terminal is not detected")
    menu = scratch / "directed_vendorMasksRun.itf.json"
    menu.write_text(json.dumps({"states": [{"last": {"tag": "Update", "res": "Ok"},
                                              "inp": {"menu": {"#set": [7, 10, 11]}}}]}), encoding="utf-8")
    if not any("vendorMasksRun: missing final empty menu" in p for p in trace_problems([str(menu)])):
        bad.append("harness: truncated vendor menu scenario is accepted")
    # The exclusion expression is composed at the malformed replay stage.
    if not re.search(LEAK_RE + "|" + READ_FAILURE, "Permission_Denied"):
        bad.append("harness: composed read failure exclusion rejected")
    # An unrelated read failure must never count as a JSON parser diagnostic.
    if re.search(PARSER_DIAGNOSTIC, "malformed-partial-json.itf.json Permission_Denied"):
        bad.append("harness: unrelated JSON read failure accepted as parse error")
    try:
        json.loads('{"allocated": "string", "states": [')
        bad.append("harness: malformed JSON parsed successfully")
    except json.JSONDecodeError:
        pass
    if not re.search(PARSER_DIAGNOSTIC, "Unexpected_Token"):
        bad.append("harness: parser diagnostic rejected")
    if not has_leak("leaks: 1") or not has_leak("bad frees: 2"):
        bad.append("harness: a leak or bad free is not detected")
    if has_leak("replay ok: 3 traces"):
        bad.append("harness: a clean output is reported as a leak")
    truncated = scratch / "truncated.log"
    truncated.write_text("$ cmd\npartial output", encoding="utf-8")
    if log_complete(truncated):
        bad.append("harness: a truncated log is accepted")
    complete = scratch / "complete.log"
    complete.write_text("$ cmd\nout\nexit 0\n[ok]\n", encoding="utf-8")
    if not log_complete(complete):
        bad.append("harness: a complete log is rejected")
    return bad


def tool_version(cmd: list[str], required: bool = False) -> str:
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
        text = (p.stdout + p.stderr).strip()
        first = text.splitlines()[0] if text else "unknown"
        if required and (p.returncode != 0 or not re.search(r"\d+\.\d+", first) or "error" in first.lower()):
            raise SystemExit(f"cannot resolve {cmd[0]} version (run under mise exec --): {first}")
        return first
    except (OSError, subprocess.TimeoutExpired) as e:
        if required:
            raise SystemExit(f"required tool {cmd[0]} unavailable: {e}") from e
        return f"unavailable: {e}"


class Run:
    def __init__(self) -> None:
        self.dir = (RAVEN / f"tray-model.{secrets.token_hex(6)}").resolve()
        self.dir.mkdir(parents=True, exist_ok=False)
        (self.dir / "logs").mkdir()
        (self.dir / "traces").mkdir()
        (self.dir / "tmp").mkdir()
        self.stages: list[dict] = []
        self.counts: dict = {}
        self.versions: dict = {}
        self.log = open(self.dir / "check.log", "w", encoding="utf-8")

    def say(self, msg: str) -> None:
        print(msg, flush=True)
        self.log.write(msg + "\n")
        self.log.flush()

    def record(self, name: str, ok: bool, detail: str) -> bool:
        """A check done in this process, logged like a command stage."""
        path = self.dir / "logs" / f"{name}.log"
        path.write_text(f"$ (in process) {name}\n{detail}\nexit {0 if ok else 1}\n[{'ok' if ok else 'FAIL'}]\n", encoding="utf-8")
        self.stages.append({"stage": name, "cmd": ["(in process)"], "exit": 0 if ok else 1, "ok": ok, "log": str(path),
                            "secs": 0.0, "expect_fail": False})
        self.say(f"[{'ok' if ok else 'FAIL'}] {name} {path}")
        return ok

    def stage(self, name, cmd, expect=0, must_match=None, must_not_match=None, expect_fail=False,
              env=None, cwd=None, stdin_path=None, stdout_path=None) -> bool:
        """One foreground command with complete stdout/stderr logging.

        expect_fail: a positive error status is the expected outcome (a control), and
        must_match then has to appear in the output.
        stdin_path feeds a file to the command. stdout_path stores stdout in a
        file (the log then holds stderr and the file name).
        """
        path = self.dir / "logs" / f"{name}.log"
        t0 = time.time()
        full_env = None
        if env:
            full_env = dict(os.environ)
            full_env.update(env)
        try:
            stdin_f = open(stdin_path, "rb") if stdin_path else None
            try:
                proc = subprocess.run(cmd, capture_output=True, text=True, errors="replace", timeout=1800,
                                      env=full_env, cwd=cwd or CHECKOUT, stdin=stdin_f)
            finally:
                if stdin_f:
                    stdin_f.close()
            rc = proc.returncode
            if stdout_path:
                Path(stdout_path).write_text(proc.stdout, encoding="utf-8")
                out = f"[stdout written to {stdout_path}: {len(proc.stdout)} bytes]\n{proc.stderr}"
            else:
                out = proc.stdout + proc.stderr
        except subprocess.TimeoutExpired:
            rc, out = -1, "TIMEOUT"
        except OSError as e:
            rc, out = -2, f"cannot execute: {e}"
        ok = rc > 0 if expect_fail else rc == expect
        if ok and must_match and not re.search(must_match, out):
            ok = False
            out += f"\n[missing expected output /{must_match}/]"
        if ok and must_not_match and re.search(must_not_match, out):
            ok = False
            out += f"\n[unexpected output /{must_not_match}/]"
        path.write_text(f"$ {' '.join(map(str, cmd))}\n{out}\nexit {rc}\n[{'ok' if ok else 'FAIL'}]\n", encoding="utf-8")
        self.stages.append({"stage": name, "cmd": [str(c) for c in cmd], "exit": rc, "ok": ok, "log": str(path),
                            "secs": round(time.time() - t0, 1), "expect_fail": expect_fail})
        self.say(f"[{'ok' if ok else 'FAIL'}] {name} (exit {rc}) {path}")
        return ok

    def output(self, name: str) -> str:
        p = self.dir / "logs" / f"{name}.log"
        return p.read_text(encoding="utf-8", errors="replace") if p.exists() else ""

    def passed(self, name: str) -> bool:
        return any(s["stage"] == name and s["ok"] for s in self.stages)

    def finish(self, problems: list[str]) -> int:
        verdict = "PASS" if not problems and all(s["ok"] for s in self.stages) else "FAIL"
        (self.dir / "manifest.json").write_text(
            json.dumps({"verdict": verdict, "problems": problems, "seed": SEED, "versions": self.versions,
                        "counts": self.counts, "stages": self.stages}, indent=2), encoding="utf-8")
        for p in problems:
            self.say(f"  - {p}")
        self.say(f"VERDICT {verdict}; aggregate log {self.dir / 'check.log'}")
        self.log.close()
        return 0 if verdict == "PASS" else 1


def copy_sources(root: Path) -> None:
    """Self-contained copy: the package, its replay runner and usage_windows."""
    for src in (PKG, UW):
        dst = root / src
        dst.mkdir(parents=True, exist_ok=True)
        for f in list(src.glob("*.odin")) + list(src.glob("*.txt")):
            shutil.copy(f, dst / f.name)
    (root / PKG / "replay").mkdir(parents=True, exist_ok=True)
    for f in (PKG / "replay").glob("*.odin"):
        shutil.copy(f, root / PKG / "replay" / f.name)


def traces_of(run: Run) -> list[str]:
    return sorted(glob.glob(str(run.dir / "traces" / "*.itf.json")))


def tamper(src: str, dst: Path, how: str) -> bool:
    """A corrupted copy of a real trace. False if the trace has no site."""
    doc = json.loads(Path(src).read_text(encoding="utf-8"))
    states = doc["states"]

    def integer(v):
        return int(v["#bigint"]) if isinstance(v, dict) else v

    def bump(v):
        if isinstance(v, dict) and "#bigint" in v:
            return {"#bigint": str(int(v["#bigint"]) + 1)}
        return v + 1

    if how == "gen":
        for st in states[1:]:
            if integer(st["life"]) >= 2:
                st["gen"] = bump(st["gen"])
                break
        else:
            return False
    elif how == "res":
        for st in states[1:]:
            if st["last"]["res"] == "Ok" and st["last"]["tag"] in ("Toggle", "Update", "Quit"):
                st["last"]["res"] = "StaleGeneration"
                break
        else:
            return False
    elif how == "pie":
        for st in states[1:]:
            if integer(st["life"]) >= 2:
                items = st["pie"]["#set"]
                # Switch a single member without introducing duplicates or invalid chart IDs.
                if not items:
                    continue
                if len(items) > 1:
                    items.pop()
                else:
                    alternate = (integer(items[0]) + 1) % 4
                    items[0] = {"#bigint": str(alternate)} if isinstance(items[0], dict) else alternate
                break
        else:
            return False
    elif how == "token":
        for st in states[1:]:
            if st["last"]["tag"] == "Toggle" and st["last"]["res"] == "Ok":
                st["last"]["b"] = bump(st["last"]["b"])  # a stale token the model said was accepted
                break
        else:
            return False
    elif how == "obs":
        # A modelled menu observable the real view does not show.
        for st in states[1:]:
            if integer(st["life"]) >= 2:
                st["obs"]["cck"] = not st["obs"]["cck"]
                break
        else:
            return False
    elif how == "chg":
        # A dirty set the real update did not report.
        for st in states[1:]:
            if st["last"]["tag"] == "Update" and st["last"]["res"] == "Ok" and st["last"]["chg"]["#set"]:
                st["last"]["chg"]["#set"] = []
                break
        else:
            return False
    elif how == "intent":
        for st in states[1:]:
            if st["last"]["res"] == "Ok" and st["last"]["it"]["k"] == "SetPieMask":
                st["last"]["it"]["k"] = "SetRatioMask"
                break
        else:
            return False
    elif how == "intent_unused_flag":
        for st in states[1:]:
            if st["last"]["res"] == "Ok" and st["last"]["it"]["k"] in ("SetPieMask", "SetRatioMask"):
                st["last"]["it"]["flag"] = not st["last"]["it"]["flag"]
                break
        else:
            return False
    else:
        raise ValueError(how)
    dst.write_text(json.dumps(doc), encoding="utf-8")
    return True


def select_lean() -> None:
    # The shell can put an unconfigured elan shim before mise's binary.
    # Use the same pinned executable for version checks and Raven children.
    lean = Path(subprocess.check_output(
        ["mise", "which", "lean"], text=True, timeout=60,
    ).strip())
    if not lean.is_absolute() or not lean.is_file() or not os.access(lean, os.X_OK):
        raise SystemExit(f"invalid mise Lean executable: {lean}")
    os.environ["PATH"] = str(lean.parent) + os.pathsep + os.environ["PATH"]


def tlc_stage(run: Run, qnt: str) -> bool:
    """Bounded TLC through the checkout Raven CLI (Raven picks the endpoint)."""
    tlc_base = run.dir / "tlc" / "quint-tlc"
    for sub in ("cwd", "build", "tmp"):
        (tlc_base / sub).mkdir(parents=True, exist_ok=True)
    return run.stage("quint-tlc", [str(RAVEN / "raven"), "quint", "verify", qnt, "--main", "tray_model", "--backend", "tlc",
                                   "--init", "init", "--step", "stepSmall", "--invariant", "safe", "--max-steps", "6"],
                     env={"RAVEN_BUILD_ROOT": str(tlc_base / "build"), "TMPDIR": str(tlc_base / "tmp")}, cwd=tlc_base / "cwd")


def main() -> int:
    if not Path("mise.toml").exists():
        print("CHECK FAILED: run from the repository root", file=sys.stderr)
        return 2
    select_lean()
    run = Run()
    problems: list[str] = []
    problems += harness_selftest(run.dir)
    for tool in REQUIRED_TOOLS:
        if shutil.which(tool) is None:
            problems.append(f"missing tool on PATH: {tool} (run via mise exec --)")
    if not (RAVEN / "raven").exists():
        problems.append("missing .raven/raven (coordinator builds it)")
    for art in REQUIRED_ARTIFACTS:
        if not art.exists():
            problems.append(f"required evidence not written: {art}")
    if problems:
        return run.finish(problems)
    lean_src = (PKG / "proofs" / "TrayModel.lean").read_text(encoding="utf-8")
    if re.search(r"\b(sorry|admit|axiom)\b", re.sub(r"/-.*?-/", "", lean_src, flags=re.S)):
        problems.append("Lean file contains sorry, admit or axiom")
    run.versions = {
        "odin": tool_version(["odin", "version"]),
        "quint": tool_version(["quint", "--version"]),
        "lean": tool_version(["lean", "--version"], required=True),
        "java": tool_version(["java", "-version"]),
        "python": sys.version.split()[0],
    }
    source_digest = tree_digest(PKG)

    # ---- generated tables and vectors (read-only: nothing is rewritten) ----
    run.stage("masks-check", [sys.executable, "-B", str(PKG / "tools" / "gen_masks.py"), "--check"])
    run.stage("ratio-check", [sys.executable, "-B", str(PKG / "tools" / "gen_ratio.py"), "--check"])
    run.stage("bar-reference", [sys.executable, "-B", "tests/tray_reference/bars.py"],
              must_match=r"bar-100\.rgba maximum interior and edge deltas")
    run.stage("oracle-check", [sys.executable, "-B", str(PKG / "tools" / "oracle_vectors.py"), "--check"])

    # ---- package tests: -vet, bad memory fatal, both builds ---------------
    for mode, flag in (("debug", "-debug"), ("speed", "-o:speed")):
        name = f"test-{mode}"
        if run.stage(name, ["odin", "test", str(PKG), "-vet", flag, BAD_MEM, ATTRS, f"-out:{run.dir / ('tests-' + mode)}"],
                     must_match=r"successful", must_not_match=r"\bfailed\b|" + LEAK_RE):
            m = re.search(r"Finished (\d+) tests?", run.output(name))
            run.counts[f"tests_{mode}"] = int(m.group(1)) if m else 0
            if not m or int(m.group(1)) < MIN_TESTS:
                problems.append(f"{name}: expected at least {MIN_TESTS} tests, saw {m.group(1) if m else 'no count'}")

    # ---- external consumer, dependency closure, linkage -------------------
    root = CHECKOUT
    for mode, flag in (("debug", "-debug"), ("speed", "-o:speed")):
        exe = run.dir / f"consumer-{mode}"
        deps = run.dir / f"deps-{mode}.json"
        if run.stage(f"consumer-build-{mode}", ["odin", "build", str(PKG / "consumer"), "-vet", flag, ATTRS, f"-out:{exe}",
                                               "-export-dependencies:json", f"-export-dependencies-file:{deps}"]):
            run.stage(f"consumer-run-{mode}", [str(exe)], must_match=r"consumer ok", must_not_match=LEAK_RE)
            run.stage(f"consumer-otool-{mode}", ["otool", "-L", str(exe)])
            # Only dependency entries (tab-indented "<path> (compatibility ...)")
            # count: the "$ otool" command line and the executable header carry
            # the build directory and must not be pattern-matched.
            dep_lines = [ln.strip() for ln in run.output(f"consumer-otool-{mode}").splitlines()
                         if ln.startswith(("\t", " ")) and "(compatibility version" in ln]
            if not dep_lines:
                problems.append(f"{mode} consumer: otool listed no dependency entries")
            for ln in dep_lines:
                lib = ln.split(" (compatibility", 1)[0]
                if re.search(r"/(AppKit|Cocoa|UIKit|Foundation|CoreGraphics|QuartzCore|Metal|gekko)[^/]*(\.framework|\.dylib)?(/|$)",
                             lib, re.I):
                    problems.append(f"{mode} consumer links a native UI framework: {lib}")
            if deps.exists():
                allowed = [(root / PKG).resolve(), (root / UW).resolve()]
                seen = {p: False for p in allowed}
                for s in json.loads(deps.read_text(encoding="utf-8")).get("source_files", []):
                    p = Path(s).resolve()
                    if p.name.endswith("_test.odin") or p.parent.name == "testing":
                        problems.append(f"{mode} consumer includes a test source: {p}")
                    for a in allowed:
                        if a in p.parents:
                            seen[a] = True
                    if root in p.parents and not any(a in p.parents for a in allowed):
                        problems.append(f"consumer closure includes outside source {p}")
                for a, present in seen.items():
                    if not present:
                        problems.append(f"{mode} consumer closure does not include {a.relative_to(root)}")
            else:
                problems.append(f"missing compiler dependency JSON for {mode}")

    # Package-design dependency helper, executed in place and unmodified. It
    # verifies the configured Raven placement and owns a self-cleaning scratch
    # directory under it; this checker never copies or patches helper code.
    run.stage("deps-py", [sys.executable, "-B", str(DEPS_PY), str(PKG / "consumer"),
                          "--attribute", "raven_checked", "--attribute", "raven_wrap",
                          "--require", str(PKG), "--require", str(UW),
                          "--forbid", "vendor/gekko", "--forbid", "vendor/raven", "--forbid", "cli",
                          "--forbid", "ir", "--forbid", "lean-odin", "--forbid", "quint-odin", "--forbid", "vendor/raven/quint-odin"],
              must_match=r"odin/tray_model")

    # ---- Lean: run-local olean and output directories ----------------------
    lean_env = {"RAVEN_LEAN_OLEAN": str(run.dir / "lean" / "olean"), "RAVEN_LEAN_OUT": str(run.dir / "lean" / "out")}
    (run.dir / "lean" / "olean").mkdir(parents=True)
    (run.dir / "lean" / "out").mkdir(parents=True)
    run.stage("lean-prove", [str(RAVEN / "raven"), "lean", "prove", str(PKG / "proofs" / "TrayModel.lean")], env=lean_env)

    # ---- executable Lean oracle: proved definitions vs independent Python ---
    # The Lean driver runs the proved definitions themselves (the driver is
    # appended to the proof file in a run-local copy). Its output must equal
    # the independent Python expectation, and production Odin must then agree
    # with the Lean output case by case.
    odir = run.dir / "lean-oracle"
    odir.mkdir()
    oracle_py = str(PKG / "tools" / "lean_oracle.py")
    inputs, expected, fracbits = odir / "inputs.txt", odir / "expected.txt", odir / "frac-bits.txt"
    lean_out, merged = odir / "lean-output.txt", odir / "oracle-lean.txt"
    gen_ok = all([
        run.stage("lean-oracle-inputs", [sys.executable, "-B", oracle_py, "--inputs", str(inputs)]),
        run.stage("lean-oracle-expected", [sys.executable, "-B", oracle_py, "--expected", str(expected)]),
        run.stage("lean-oracle-frac-bits", [sys.executable, "-B", oracle_py, "--frac-bits", str(fracbits)]),
        run.stage("lean-oracle-counts", [sys.executable, "-B", oracle_py, "--counts"], must_match=r"title=\d+"),
    ])
    oracle_min = 0
    if gen_ok:
        counts_text = run.output("lean-oracle-counts").split("\n", 1)[1]
        kinds = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", counts_text)}
        want_kinds = {"title", "cents", "count", "until", "frac", "bar", "reduce", "norm", "pie"}
        if set(kinds) != want_kinds:
            problems.append(f"lean oracle case kinds {sorted(kinds)} != {sorted(want_kinds)}")
        oracle_min = min(kinds.values()) if kinds else 0
        run.counts["lean_oracle_cases"] = sum(kinds.values())
        driver = odir / "Driver.lean"
        driver_src = (PKG / "proofs" / "OracleDriver.lean").read_text(encoding="utf-8")
        if re.search(r"\b(sorry|admit|axiom)\b", re.sub(r"/-.*?-/", "", driver_src, flags=re.S)):
            problems.append("Lean oracle driver contains sorry, admit or axiom")
        driver.write_text(lean_src + "\n" + driver_src, encoding="utf-8")
        if run.stage("lean-oracle-run", ["lean", "--run", str(driver)], stdin_path=inputs, stdout_path=lean_out):
            got = lean_out.read_text(encoding="utf-8").splitlines()
            exp = expected.read_text(encoding="utf-8").splitlines()
            diffs = [(i, a, b) for i, (a, b) in enumerate(zip(got, exp)) if a != b]
            detail = f"lean lines {len(got)}, python lines {len(exp)}, differing {len(diffs)}"
            for i, a, b in diffs[:10]:
                detail += f"\n  line {i + 1}\n    lean:   {a}\n    python: {b}"
            if run.record("lean-oracle-compare", len(got) == len(exp) and not diffs and len(got) > 1000, detail):
                bits = {}
                for ln in fracbits.read_text(encoding="utf-8").splitlines():
                    k, v = ln.split(" => ")
                    bits[k] = v
                out_lines = []
                for ln in got:
                    key = ln.split(" => ")[0]
                    out_lines.append(f"{ln} | {bits[key]}" if key.startswith("frac ") and key in bits else ln)
                merged.write_text("\n".join(out_lines) + "\n", encoding="utf-8")
                for mode, flag in (("debug", "-debug"), ("speed", "-o:speed")):
                    name = f"lean-oracle-test-{mode}"
                    if run.stage(name, ["odin", "test", str(PKG), "-vet", flag, BAD_MEM, ATTRS,
                                        f"-define:LEAN_ORACLE={merged.resolve()}", f"-define:LEAN_ORACLE_MIN={oracle_min}",
                                        f"-out:{run.dir / ('lean-oracle-' + mode)}"],
                                 must_match=r"successful", must_not_match=r"\bfailed\b|" + LEAK_RE):
                        m = re.search(r"Finished (\d+) tests?", run.output(name))
                        if not m or int(m.group(1)) < MIN_TESTS:
                            problems.append(f"{name}: expected at least {MIN_TESTS} tests, saw {m.group(1) if m else 'no count'}")

    # ---- Quint: private working directory and temp root -------------------
    qdir = run.dir / "quint"
    qdir.mkdir()
    qenv = {"TMPDIR": str(run.dir / "tmp")}
    qnt = str((root / PKG / "model" / "tray_model.qnt"))
    traces = run.dir / "traces"

    def quint(name, args, **kw):
        return run.stage(name, ["quint", *args], env=qenv, cwd=qdir, **kw)

    quint("quint-typecheck", ["typecheck", qnt])
    if quint("quint-directed", ["test", qnt, "--main", "tray_model", "--backend", "rust", "--match", ".*Run",
                                "--seed", SEED, "--out-itf", f"{traces}/directed_{{test}}.itf.json"],
             must_match=r"[1-9]\d* passing", must_not_match=r"\bfailing\b"):
        m = re.search(r"(\d+) passing", run.output("quint-directed"))
        if not m or int(m.group(1)) < MIN_DIRECTED:
            problems.append(f"quint-directed: expected {MIN_DIRECTED} passing, saw {m.group(1) if m else 'none'}")
        elif len(list(traces.glob("directed_*.itf.json"))) != int(m.group(1)):
            problems.append("quint-directed: require one replayable ITF trace per passing example")
    quint("quint-run-safe", ["run", qnt, "--main", "tray_model", "--backend", "rust", "--invariant", "safe",
                             "--max-steps", "12", "--max-samples", "400", "--n-traces", "40", "--seed", SEED,
                             "--out-itf", f"{traces}/safe_{{seq}}.itf.json"])
    for w in WITNESSES:  # each outcome must be reachable: the witness invariant is violated
        quint(f"quint-witness-{w}", ["run", qnt, "--main", "tray_model", "--backend", "rust", "--invariant", w,
                                     "--max-steps", "12", "--max-samples", "3000", "--seed", SEED,
                                     "--out-itf", f"{traces}/w_{w}_{{seq}}.itf.json"],
              expect_fail=True, must_match=f"❌ {w}")
    # Bounded TLC on the reduced instance `stepSmall` (bounds are documented
    # next to BUNDLES in the model): generations 0..5, instances {0, 1}, three
    # input bundles, pie charts {0, 1, 2}, click rows {0, 1, 2, 3, 4, 9, 12},
    # tokens {current, next}. Each action scopes its own nondet choices.
    run.counts["tlc_bounds"] = "gen 0..5, instances {0,1}, 3 bundles, 7 click rows, depth 6"
    tlc_stage(run, qnt)

    files = traces_of(run)
    for p in trace_problems(files):
        problems.append(p)
    if files:
        results, tags, states = trace_coverage(files)
        run.counts.update({"traces": len(files), "states": states})
        run.say(f"coverage: {len(files)} traces, {states} states, results {sorted(results)}, tags {sorted(tags)}")

    # ---- replay against the real Odin transitions ---------------------------
    runner = run.dir / "replay-runner"
    built = run.stage("replay-build", ["odin", "build", str(PKG / "replay"), "-vet", "-debug", ATTRS, f"-out:{runner}"])
    clean_ok = False
    if built and files:
        clean_ok = run.stage("replay-clean", [str(runner), *files], must_match=r"replay ok: \d+ traces",
                             must_not_match=LEAK_RE)
    clean_ok = clean_ok and not problems and all(s["ok"] for s in run.stages)
    if clean_ok:
        missing_path = run.dir / "missing-path.itf.json"
        run.stage("replay-missing-path", [str(runner), str(missing_path)], expect=1,
                  must_match=r"(?i)(no such file|not found|not_exist)", must_not_match=LEAK_RE)
        malformed = run.dir / "malformed-partial-json.itf.json"
        malformed.write_text('{"allocated": "string", "states": [', encoding="utf-8")
        run.stage("replay-malformed-json", [str(runner), str(malformed)], expect=1,
                  must_match=PARSER_DIAGNOSTIC, must_not_match=LEAK_RE + "|" + READ_FAILURE)
        for how in TAMPERS:
            bad = run.dir / f"tampered-{how}.itf.json"
            src = next((f for f in files if tamper(f, bad, how)), None)
            if src is None:
                problems.append(f"no trace had a site to tamper with ({how})")
                continue
            expected = {
                "gen": r"state \d+ \w+: got life=",
                "pie": r"state \d+ \w+: got life=",
                "res": r'result got "Ok", model "StaleGeneration"',
                "token": r'Toggle: result got "StaleGeneration", model "Ok"',
                "obs": r"observable cck: got",
                "chg": r"changes got",
                "intent": r"intent got",
                "intent_unused_flag": r"intent got .*flag=",
            }
            run.stage(f"replay-tamper-{how}", [str(runner), str(bad)], expect=1, must_match=expected[how], must_not_match=LEAK_RE)

    # ---- negative controls: only after a clean baseline passed -----------------
    # Every stage recorded so far is part of the clean baseline, tamper
    # controls (which expect failure) included.
    baseline_ok = bool(run.stages) and not problems and all(s["ok"] for s in run.stages)
    controls_ran = False
    if not baseline_ok:
        bad = [s["stage"] for s in run.stages if not s["ok"]]
        problems.append(f"negative controls skipped: the clean baseline did not pass ({', '.join(bad)})")
    else:
        controls_ran = True
        credit_controls = [
            ("credit-source-swap", "project.odin",
             "case 10: pk, which = .Claude, 2\n\tcase 11: pk, which = .Codex, 2",
             "case 10: pk, which = .Codex, 2\n\tcase 11: pk, which = .Claude, 2",
             "hiddenCreditUpdateRun", r"observable strip (?:credit arc alpha area|ratio glyph)"),
            ("credit-visible-dirty", "model.odin", "c += {.VendorRows}", "c += {}",
             "visibleCreditUpdateRun", r'(?s)(?=.*changes got [01]+, model [01]+)(?=.*result got "NoChange", model "Ok")'),
        ]
        for name, fname, old, new, scenario, diagnostic in credit_controls:
            mroot = run.dir / "mut" / name
            copy_sources(mroot)
            target = mroot / PKG / fname
            pristine = target.read_text(encoding="utf-8")
            exe = mroot / "replay-runner"
            build = ["odin", "build", str(mroot / PKG / "replay"), "-debug", ATTRS, f"-out:{exe}"]
            trace = run.dir / "traces" / f"directed_{scenario}.itf.json"
            if pristine.count(old) != 1 or not trace.is_file():
                problems.append(f"control {name}: missing unique mutation anchor or directed trace")
                continue
            if not run.stage(f"control-{name}-pristine-build", build):
                continue
            if not run.stage(f"control-{name}-original-corpus", [str(exe), *files],
                             must_match=r"replay ok: \d+ traces", must_not_match=LEAK_RE):
                continue
            target.write_text(pristine.replace(old, new), encoding="utf-8")
            if run.stage(f"control-{name}-mutant-build", build):
                run.stage(f"control-{name}-directed", [str(exe), str(trace)], expect=1,
                          must_match=diagnostic, must_not_match=LEAK_RE)
            target.write_text(pristine, encoding="utf-8")
            if run.stage(f"control-{name}-restored-build", build):
                run.stage(f"control-{name}-restored-corpus", [str(exe), *files],
                          must_match=r"replay ok: \d+ traces", must_not_match=LEAK_RE)
        for name, fname, old, new, count, replayed in MUTATIONS:
            mroot = run.dir / "mut" / name
            copy_sources(mroot)
            target = mroot / PKG / fname
            text = target.read_text(encoding="utf-8")
            if text.count(old) != count:
                problems.append(f"control {name} is ineffective: anchor {old!r} found {text.count(old)}x, need {count}x")
                continue
            target.write_text(text.replace(old, new), encoding="utf-8")
            run.stage(f"control-{name}-test", ["odin", "test", str(mroot / PKG), "-debug", BAD_MEM, ATTRS,
                                               f"-out:{mroot / 'tests'}"],
                      expect_fail=True, must_match=r"failed", must_not_match=r"Error:")
            if replayed and files:
                exe = mroot / "replay-runner"
                if run.stage(f"control-{name}-build", ["odin", "build", str(mroot / PKG / "replay"), "-debug", ATTRS, f"-out:{exe}"]):
                    run.stage(f"control-{name}-replay", [str(exe), *files], expect_fail=True, must_match=r"state \d+")
        if merged.exists():
            for name, fname, old, new, count in ORACLE_MUTATIONS:
                mroot = run.dir / "mut" / name
                copy_sources(mroot)
                target = mroot / PKG / fname
                text = target.read_text(encoding="utf-8")
                if text.count(old) != count:
                    problems.append(f"control {name} is ineffective: anchor {old!r} found {text.count(old)}x, need {count}x")
                    continue
                target.write_text(text.replace(old, new), encoding="utf-8")
                run.stage(f"control-{name}", ["odin", "test", str(mroot / PKG), "-debug", BAD_MEM, ATTRS,
                                              f"-define:LEAN_ORACLE={merged.resolve()}", f"-define:LEAN_ORACLE_MIN={oracle_min}",
                                              f"-out:{mroot / 'tests'}"],
                          expect_fail=True, must_match=r"\bfailed\b", must_not_match=r"Error:")
        for name, old, new in LEAN_CONTROLS:
            if lean_src.count(old) != 1:
                problems.append(f"control {name} is ineffective: anchor {old!r} found {lean_src.count(old)}x, need 1x")
                continue
            ldir = run.dir / "mut" / name
            (ldir / "olean").mkdir(parents=True)
            (ldir / "out").mkdir(parents=True)
            falsified = ldir / "TrayModel.lean"
            falsified.write_text(lean_src.replace(old, new), encoding="utf-8")
            # These mutations change only a numeric bound, so the original
            # proof line must report the failed arithmetic obligation.
            proof_line = lean_src[:lean_src.index("\n  omega", lean_src.index(old))].count("\n") + 2
            diagnostic = rf"TrayModel\.lean:{proof_line}:\d+: error: omega could not prove the goal:"
            run.stage(f"control-{name}", [str(RAVEN / "raven"), "lean", "prove", str(falsified)],
                      expect=1, must_match=diagnostic,
                      env={"RAVEN_LEAN_OLEAN": str(ldir / "olean"), "RAVEN_LEAN_OUT": str(ldir / "out")})

        # Controls only touched copies. Prove the clean sources are intact and
        # still pass.
        if tree_digest(PKG) != source_digest:
            problems.append("source tree changed during the run")
        run.stage("recheck-clean-tests", ["odin", "test", str(PKG), "-vet", "-debug", BAD_MEM, ATTRS,
                                          f"-out:{run.dir / 'tests-recheck'}"],
                  must_match=r"successful", must_not_match=r"\bfailed\b|" + LEAK_RE)

    # ---- every required stage must exist -----------------------------------
    required = ["masks-check", "bar-reference", "oracle-check", "test-debug", "test-speed", "lean-prove",
                "lean-oracle-inputs", "lean-oracle-expected", "lean-oracle-frac-bits", "lean-oracle-counts", "lean-oracle-run",
                "lean-oracle-compare", "lean-oracle-test-debug", "lean-oracle-test-speed", "quint-typecheck",
                "quint-directed", "quint-run-safe", "quint-tlc", "replay-build", "replay-clean", "deps-py"]
    required += [f"consumer-{kind}-{mode}" for mode in ("debug", "speed") for kind in ("build", "run", "otool")]
    required += [f"quint-witness-{w}" for w in WITNESSES]
    required += ["replay-missing-path", "replay-malformed-json"]
    required += [f"replay-tamper-{how}" for how in TAMPERS]
    if controls_ran:
        for name in ("credit-source-swap", "credit-visible-dirty"):
            required += [f"control-{name}-{stage}" for stage in
                         ("pristine-build", "original-corpus", "mutant-build", "directed",
                          "restored-build", "restored-corpus")]
        for name, _, _, _, _, replayed in MUTATIONS:
            required.append(f"control-{name}-test")
            if replayed:
                required.append(f"control-{name}-replay")
        required += [f"control-{name}" for name, _, _ in LEAN_CONTROLS]
        required += [f"control-{name}" for name, _, _, _, _ in ORACLE_MUTATIONS]
        required.append("recheck-clean-tests")
    for name in missing_stages(run.stages, required):
        problems.append(f"required stage did not run: {name}")

    run.counts["stages"] = len(run.stages)
    run.counts["controls"] = sum(1 for s in run.stages if s["stage"].startswith("control-") and s["ok"])
    for s in run.stages:
        if not s["ok"]:
            problems.append(f"stage failed: {s['stage']} ({s['log']})")
        elif not log_complete(Path(s["log"])):
            problems.append(f"incomplete log: {s['log']}")
    return run.finish(sorted(set(problems)))


if __name__ == "__main__":
    sys.exit(main())
