"""Gate for parallel-safe bounded TLC in the four application checkers.

Run with `mise exec -- python -B tests/test_parallel_quint.py` after
`mise run --jobs 1 build:port-raven`. The checkers must route TLC through the
checkout Raven CLI (which alone assigns the endpoint), keep their original
bounds, scope scratch under .raven, and still reject every failed outcome.

Scratch lives under .raven and is left to the coordinator."""
from __future__ import annotations

import importlib.util
import os
import re
import secrets
import shutil
import signal
import subprocess
import sys
import textwrap
import time
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
RAVEN = ROOT / ".raven"
RAVEN_CLI = RAVEN / "raven"
RAVEN.mkdir(exist_ok=True)
SCRATCH = RAVEN / f"parallel-quint-test.{secrets.token_hex(6)}"
SCRATCH.mkdir()


def rel(p) -> str:
    return os.path.relpath(p, ROOT)


def load(name: str, path: str):
    spec = importlib.util.spec_from_file_location(name, ROOT / path)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


GUARDED = [ROOT / p for p in (
    "odin/dashboard_scene/model/dashboard_scene.qnt", "odin/dashboard_paint/model/dashboard_paint.qnt",
    "odin/tray_model/model/tray_model.qnt", "odin/tray_host/model/host.qnt", "mise.toml")]


def digest(paths):
    import hashlib
    return {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths if p.is_file()}


GUARD_BEFORE = digest(GUARDED)

SCENE = load("pq_scene", "odin/dashboard_scene/check.py")
PAINT = load("pq_paint", "odin/dashboard_paint/check.py")
TRAY_MODEL = load("pq_tray_model", "odin/tray_model/check.py")
TRAY_HOST = load("pq_tray_host", "odin/tray_host/check.py")

COMMON = ["--backend", "tlc"]
OK_TEXT = ("5 states generated, 4 distinct states found, 0 states left on queue.\n"
           "The depth of the complete state graph search is 7.\n"
           "Model checking completed. No error has been found.\n[ok] No violation found\n")
PAINT_OK = OK_TEXT


def tail(init, step, main, invariant="safe", backend_first=False):
    head = ["--backend", "tlc", "--main", main] if backend_first else ["--main", main, "--backend", "tlc"]
    return [*head, "--init", init, "--step", step,
            "--invariant", invariant, "--max-steps", "6"]


# (row, checker, expected argv after `raven quint verify SPEC`, spec, timeout)
SCENE_SPEC = ROOT / "odin/dashboard_scene/model/dashboard_scene.qnt"
ROWS = [
    ("tlc-nav", "scene", SCENE_SPEC, tail("t_init_ready", "t_nav", "dashboard_scene"), 3000),
    ("tlc-filter", "scene", SCENE_SPEC, tail("t_init", "t_filter", "dashboard_scene"), 3000),
    ("tlc-scroll", "scene", SCENE_SPEC, tail("t_init_ready", "t_scroll", "dashboard_scene"), 3000),
    ("quint-tlc", "paint", ROOT / "odin/dashboard_paint/model/dashboard_paint.qnt",
     tail("bounded_init", "bounded_step", "dashboard_paint_bounded"), 3000),
    ("quint-tlc", "tray_model", ROOT / "odin/tray_model/model/tray_model.qnt",
     tail("init", "stepSmall", "tray_model"), 1800),
    ("quint-verify-tlc", "host", ROOT / "odin/tray_host/model/host.qnt",
     tail("init", "tlcStep", "host", backend_first=True), 900),
]

# Controlled child outcomes: (kind, returncode, text)
SUCCESS = ("exit", 0, OK_TEXT)
FAILURES = [
    ("nonzero with success text", ("exit", 1, OK_TEXT)),
    ("launch failure", ("launch", None, "")),
    ("signal", ("exit", -signal.SIGKILL, "")),
    ("timeout", ("timeout", None, "partial")),
]


class Boundary:
    """Records the process-boundary call of one verifier stage and answers it."""

    def __init__(self):
        self.calls = []

    def answer(self, outcome, argv, kwargs, timeout):
        self.calls.append({"argv": [str(a) for a in argv], "cwd": kwargs.get("cwd"),
                           "env": kwargs.get("env"), "timeout": timeout})


def fake_run(boundary, outcome):
    kind, rc, text = outcome

    def run(argv, *a, **kw):
        boundary.answer(outcome, argv, kw, kw.get("timeout"))
        if kind == "launch":
            raise FileNotFoundError(2, "no such file", str(argv[0]))
        if kind == "timeout":
            raise subprocess.TimeoutExpired(argv, kw.get("timeout"), output=text)
        return subprocess.CompletedProcess(argv, rc, stdout=text, stderr="")
    return run


class FakePopen:
    boundary = None
    outcome = None

    def __init__(self, argv, **kw):
        kind, rc, text = self.outcome
        self.boundary.answer(self.outcome, argv, kw, None)
        self.pid = 2 ** 22 + 7  # never a real process group; killpg is patched
        self.returncode = None
        if kind == "launch":
            raise FileNotFoundError(2, "no such file", str(argv[0]))
        kw["stdout"].write(text.encode())
        kw["stdout"].flush()
        self._rc = rc

    def wait(self, timeout=None):
        kind = self.outcome[0]
        if self.boundary.calls[-1]["timeout"] is None:
            self.boundary.calls[-1]["timeout"] = timeout
        if kind == "timeout" and not getattr(self, "_expired", False):
            self._expired = True
            raise subprocess.TimeoutExpired("fake", timeout)
        self.returncode = self._rc if kind != "timeout" else -9
        return self.returncode

    def kill(self):
        self._killed = True


def drive(row, outcome):
    """Run the production stage for `row`; return (accepted, captured call, run dir)."""
    name, checker, spec, args, timeout = row
    b = Boundary()
    if checker == "scene":
        scene_status = SCRATCH / "scene-status.log"
        with mock.patch.object(SCENE, "STATUS", scene_status), mock.patch("subprocess.run", fake_run(b, outcome)):
            run = SCENE.Run()
            step = args[args.index("--step") + 1]
            init = args[args.index("--init") + 1]
            ok, _ = SCENE.tlc_stage(run, name, step, init)
        run.log.close()
        return ok, b.calls[-1], run.dir
    if checker == "paint":
        with mock.patch.object(PAINT, "INDEX", SCRATCH / "paint-index.log"), \
                mock.patch("subprocess.run", fake_run(b, outcome)):
            run = PAINT.Run()
            ok, _ = PAINT.tlc_stage(run)
        run.log.close()
        return ok, b.calls[-1], run.dir
    if checker == "tray_model":
        with mock.patch("subprocess.run", fake_run(b, outcome)):
            run = TRAY_MODEL.Run()
            ok = TRAY_MODEL.tlc_stage(run, str(spec))
        run.log.close()
        return ok, b.calls[-1], run.dir
    host_run = SCRATCH / f"host.{secrets.token_hex(4)}"
    (host_run / "logs").mkdir(parents=True)
    FakePopen.boundary, FakePopen.outcome = b, outcome
    saved = (list(TRAY_HOST.records), list(TRAY_HOST.failures))
    TRAY_HOST.records.clear()
    TRAY_HOST.failures.clear()
    try:
        with mock.patch.object(TRAY_HOST, "RUN", str(host_run)), mock.patch("subprocess.Popen", FakePopen), \
                mock.patch("os.killpg"):
            TRAY_HOST.tlc("odin/tray_host/model/host.qnt")
        accepted = not TRAY_HOST.failures
    finally:
        TRAY_HOST.records[:] = saved[0]
        TRAY_HOST.failures[:] = saved[1]
    return accepted, b.calls[-1], host_run


def inside(path, parent) -> bool:
    return Path(os.path.realpath(path)).is_relative_to(Path(os.path.realpath(parent)))


class VerifierPaths(unittest.TestCase):
    def test_all_rows_use_raven_with_original_parameters(self):
        seen_scratch = set()
        for row in ROWS:
            name, checker, spec, args, timeout = row
            with self.subTest(checker=checker, row=name):
                ok, call, run_dir = drive(row, SUCCESS)
                self.assertTrue(ok, "controlled success must be accepted")
                self.assertEqual(call["argv"], [str(RAVEN_CLI), "quint", "verify", str(spec), *args])
                self.assertTrue(spec.is_file())
                self.assertFalse({"--server-endpoint", "--serverEndpoint"} & set(call["argv"]))
                self.assertFalse(any(a.startswith(("--server-endpoint=", "--serverEndpoint=")) for a in call["argv"]))
                self.assertEqual(call["timeout"], timeout)
                self.assertTrue(inside(call["cwd"], run_dir), call["cwd"])
                self.assertTrue(inside(call["cwd"], RAVEN))
                env = call["env"]
                for var in ("RAVEN_BUILD_ROOT", "TMPDIR"):
                    self.assertTrue(inside(env[var], run_dir), (var, env[var]))
                    self.assertNotIn(env[var], seen_scratch)
                    seen_scratch.add(env[var])
                self.assertEqual(env.get("PATH"), os.environ.get("PATH"))

    def test_scene_inputs_resolve_from_an_unrelated_cwd(self):
        elsewhere = SCRATCH / "elsewhere"
        elsewhere.mkdir()
        b = Boundary()
        cwd = os.getcwd()
        try:
            os.chdir(elsewhere)
            with mock.patch.object(SCENE, "STATUS", SCRATCH / "scene-mode-status.log"), \
                    mock.patch("subprocess.run", fake_run(b, SUCCESS)):
                run = SCENE.Run()
                mode, opt = SCENE.MODES[-1]
                SCENE.odin_test(run, f"test-scene-{mode}", SCENE.PKG, opt, must_match=None)
            run.log.close()
        finally:
            os.chdir(cwd)
        call = b.calls[-1]
        package = Path(call["argv"][2])
        self.assertTrue(package.is_absolute())
        self.assertEqual(package, ROOT / "odin" / "dashboard_scene")
        self.assertTrue(package.is_dir())
        self.assertEqual(Path(call["cwd"]), ROOT)
        self.assertEqual(SCENE.ROOT, ROOT)

    def test_guarded_sources_unchanged(self):
        self.assertEqual(digest(GUARDED), GUARD_BEFORE)

    def test_checkers_have_no_raw_quint_verify(self):
        for path in ("dashboard_scene", "dashboard_paint", "tray_model", "tray_host"):
            src = (ROOT / "odin" / path / "check.py").read_text()
            self.assertNotRegex(src, r'\[\s*"quint"\s*,\s*"verify"', path)
        tm = (ROOT / "odin/tray_model/check.py").read_text()
        self.assertNotRegex(tm, r'quint\("quint-tlc"')


class StatusHandling(unittest.TestCase):
    def test_failed_outcomes_are_rejected(self):
        for row in ROWS:
            for label, outcome in FAILURES:
                with self.subTest(checker=row[1], row=row[0], outcome=label):
                    ok, _, _ = drive(row, outcome)
                    self.assertFalse(ok)

    def test_exit_zero_without_required_evidence_is_rejected(self):
        for row in ROWS:
            if row[1] not in ("paint", "host"):
                continue
            with self.subTest(checker=row[1]):
                ok, _, _ = drive(row, ("exit", 0, ""))
                self.assertFalse(ok)

    def test_paint_requires_distinct_states_empty_queue_depth_and_no_violation(self):
        row = next(r for r in ROWS if r[1] == "paint")
        bad = {
            "zero distinct states": OK_TEXT.replace("4 distinct", "0 distinct"),
            "pending queue": OK_TEXT.replace("0 states left", "3 states left"),
            "wrong depth": OK_TEXT.replace("search is 7", "search is 6"),
            "no violation line": OK_TEXT.replace("No violation found", "done"),
        }
        for label, text in bad.items():
            with self.subTest(label):
                ok, _, _ = drive(row, ("exit", 0, text))
                self.assertFalse(ok)

    def test_host_requires_completion_report(self):
        row = next(r for r in ROWS if r[1] == "host")
        ok, _, _ = drive(row, ("exit", 0, "something unrelated\n"))
        self.assertFalse(ok)
        ok, _, _ = drive(row, ("exit", 0, "[ok] No violation found\n"))
        self.assertTrue(ok)


MODEL = """module {name} {{
  var n: int
  action init = n' = 0
  action step = n' = if (n < {top}) n + 1 else n
  val safe = n >= 0 and n <= {top}
}}
"""

RECORDER = """\
import os, subprocess, sys, time
rec = os.environ["PQ_REC"]
me = os.environ["PQ_ME"]
arg = sys.argv[1:]
endpoint = arg[arg.index("--server-endpoint") + 1] if "--server-endpoint" in arg else ""
start = time.time()
open(os.path.join(rec, me + ".start"), "w").write("%r\\n%s\\n" % (start, endpoint))
deadline = start + 60
while time.time() < deadline:
    if len([f for f in os.listdir(rec) if f.endswith(".start")]) >= 2:
        break
    time.sleep(0.05)
else:
    sys.stderr.write("recorder: peer never started\\n")
    sys.exit(97)
rc = subprocess.run([os.environ["PQ_REAL"], *arg]).returncode
open(os.path.join(rec, me + ".end"), "w").write("%r\\n%d\\n" % (time.time(), rc))
sys.exit(rc)
"""


class ConcurrentRaven(unittest.TestCase):
    def test_two_bounded_tlc_runs_get_distinct_endpoints(self):
        self.assertTrue(RAVEN_CLI.is_file() and os.access(RAVEN_CLI, os.X_OK),
                        "build the checkout Raven first: mise run --jobs 1 build:port-raven")
        real = subprocess.run(["mise", "which", "quint"], capture_output=True, text=True, timeout=60, cwd=ROOT)
        self.assertEqual(real.returncode, 0, real.stderr)
        real_quint = real.stdout.strip()
        self.assertTrue(real_quint)
        proof = SCRATCH / "concurrent"
        rec = proof / "records"
        rec.mkdir(parents=True)
        recorder = proof / "recorder.py"
        recorder.write_text(RECORDER)
        wrapper = proof / "quint-recorder"
        wrapper.write_text('#!/bin/sh\nexec "%s" -B "%s" "$@"\n' % (sys.executable, recorder))
        wrapper.chmod(0o755)
        children = []
        try:
            for i, top in enumerate((2, 3)):
                name = f"tiny{i}"
                work = proof / name
                for sub in ("cwd", "build", "tmp"):
                    (work / sub).mkdir(parents=True)
                (work / "spec.qnt").write_text(MODEL.format(name=name, top=top))
                env = {k: v for k, v in os.environ.items() if not k.startswith("RAVEN_TOOL_")}
                env.update({"RAVEN_TOOL_QUINT": str(wrapper), "PQ_REC": str(rec), "PQ_ME": name,
                            "PQ_REAL": real_quint, "RAVEN_BUILD_ROOT": str(work / "build"),
                            "TMPDIR": str(work / "tmp")})
                log = work / "out.log"
                fh = open(log, "wb")
                proc = subprocess.Popen(
                    [str(RAVEN_CLI), "quint", "verify", str(work / "spec.qnt"), "--main", name, "--init", "init",
                     "--step", "step", "--invariant", "safe", "--max-steps", "4", "--backend", "tlc"],
                    cwd=work / "cwd", env=env, stdout=fh, stderr=subprocess.STDOUT, start_new_session=True)
                children.append((name, proc, log, fh))
            results = {}
            deadline = time.time() + 280
            for name, proc, log, fh in children:
                try:
                    results[name] = proc.wait(timeout=max(1, deadline - time.time()))
                except subprocess.TimeoutExpired:
                    results[name] = None
        finally:
            for name, proc, log, fh in children:
                if proc.poll() is None:
                    try:
                        os.killpg(proc.pid, signal.SIGKILL)
                    except OSError:
                        proc.kill()
                    proc.wait()
                fh.close()
        for name, proc, log, fh in children:
            print("proof child %s exit %s log %s" % (name, results[name], rel(log)), flush=True)
        ports = set()
        spans = []
        for name, proc, log, fh in children:
            text = log.read_text(errors="replace")
            self.assertEqual(results[name], 0, text[-2000:])
            self.assertRegex(text, r"\[ok\] No violation found|No violation found", name)
            self.assertRegex(text, r"distinct states found")
            start_f, end_f = rec / (name + ".start"), rec / (name + ".end")
            self.assertTrue(start_f.is_file() and end_f.is_file(), "missing recorder observations")
            start_lines = start_f.read_text().splitlines()
            end_lines = end_f.read_text().splitlines()
            self.assertEqual(end_lines[1], "0")
            m = re.fullmatch(r"(127\.0\.0\.1|localhost|\[::1\]):(\d+)", start_lines[1])
            self.assertIsNotNone(m, "no loopback endpoint observed: %r" % start_lines[1:])
            port = int(m.group(2))
            self.assertNotEqual(port, 8822)
            ports.add(port)
            spans.append((float(start_lines[0]), float(end_lines[0])))
        self.assertEqual(len(ports), 2, "children must use distinct ports")
        (a0, a1), (b0, b1) = spans
        self.assertTrue(a0 < b1 and b0 < a1, "runs did not overlap: %r" % spans)


if __name__ == "__main__":
    prog = unittest.main(exit=False, verbosity=2)
    print("scratch (coordinator-owned): %s" % rel(SCRATCH))
    sys.exit(0 if prog.result.wasSuccessful() else 1)
