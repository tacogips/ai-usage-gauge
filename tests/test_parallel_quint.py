"""Gate for parallel-safe bounded verification in the application checkers.

Run with `mise exec -- python -B tests/test_parallel_quint.py` after
`mise run --jobs 1 build:port-raven`. The checkers must use the checkout
Raven CLI, keep their original bounds, scope scratch under .raven, and
reject failed outcomes.

Scratch lives under .raven and is left to the coordinator."""
from __future__ import annotations

import importlib.util
import os
import re
import secrets
import signal
import subprocess
import sys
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

VEIL_OK = "holds safe: veil, 4 states\n"


def tail(init, step, main):
    return ["--main", main, "--init", init, "--step", step, "--invariant", "safe"]


# (row, checker, expected argv after `raven quint verify SPEC`, spec, timeout)
SCENE_SPEC = ROOT / "odin/dashboard_scene/model/dashboard_scene.qnt"
ROWS = [
    ("quint-verify-nav", "scene", SCENE_SPEC, tail("t_init_ready", "t_nav", "dashboard_scene"), 3000),
    ("quint-verify-filter", "scene", SCENE_SPEC, tail("t_init", "t_filter", "dashboard_scene"), 3000),
    ("quint-verify-scroll", "scene", SCENE_SPEC, tail("t_init_ready", "t_scroll", "dashboard_scene"), 3000),
    ("quint-verify", "paint", ROOT / "odin/dashboard_paint/model/dashboard_paint.qnt",
     tail("bounded_init", "bounded_step", "dashboard_paint_bounded"), 3000),
    ("quint-verify", "tray_model", ROOT / "odin/tray_model/model/tray_model.qnt",
     tail("init", "stepSmall", "tray_model"), 1800),
    ("quint-verify", "host", ROOT / "odin/tray_host/model/host.qnt",
     tail("init", "tlcStep", "host"), 900),
]

# Controlled child outcomes: (kind, returncode, text)
SUCCESS = ("exit", 0, VEIL_OK)
FAILURES = [
    ("nonzero with success text", ("exit", 1, VEIL_OK)),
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
            ok, _ = SCENE.verify_stage(run, name, step, init)
        run.log.close()
        return ok, b.calls[-1], run.dir
    if checker == "paint":
        with mock.patch.object(PAINT, "INDEX", SCRATCH / "paint-index.log"), \
                mock.patch("subprocess.run", fake_run(b, outcome)):
            run = PAINT.Run()
            ok, _ = PAINT.verify_stage(run)
        run.log.close()
        return ok, b.calls[-1], run.dir
    if checker == "tray_model":
        with mock.patch("subprocess.run", fake_run(b, outcome)):
            run = TRAY_MODEL.Run()
            ok = TRAY_MODEL.verify_stage(run, str(spec))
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
            TRAY_HOST.verify_model("odin/tray_host/model/host.qnt")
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
        self.assertNotRegex(tm, r'quint\("quint-verify"')


class StatusHandling(unittest.TestCase):
    def test_failed_outcomes_are_rejected(self):
        for row in ROWS:
            for label, outcome in FAILURES:
                with self.subTest(checker=row[1], row=row[0], outcome=label):
                    ok, _, _ = drive(row, outcome)
                    self.assertFalse(ok)

    def test_exit_zero_without_required_evidence_is_rejected(self):
        for row in ROWS:
            with self.subTest(checker=row[1]):
                ok, _, _ = drive(row, ("exit", 0, ""))
                self.assertFalse(ok)

    def test_paint_requires_complete_veil_verdict(self):
        row = next(r for r in ROWS if r[1] == "paint")
        bad = {
            "zero distinct states": VEIL_OK.replace("4 states", "0 states"),
            "truncated report": "holds safe: veil,",
            "wrong invariant": VEIL_OK.replace("safe", "unrelated"),
            "wrong engine": VEIL_OK.replace("veil", "simulator"),
            "violation": VEIL_OK.replace("holds", "violated"),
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
        self.assertFalse(ok)
        ok, _, _ = drive(row, ("exit", 0, VEIL_OK))
        self.assertTrue(ok)


MODEL = """module {name} {{
  var n: int
  action init = n' = 0
  action step = n' = if (n < {top}) n + 1 else n
  val safe = n >= 0 and n <= {top}
}}
"""

class ConcurrentRaven(unittest.TestCase):
    def test_two_veil_checks_own_distinct_output_roots(self):
        self.assertTrue(RAVEN_CLI.is_file() and os.access(RAVEN_CLI, os.X_OK),
                        "build the checkout Raven first: mise run --jobs 1 build:port-raven")
        proof = SCRATCH / "concurrent"
        children = []
        reader, writer = os.pipe()
        try:
            for top in (2, 3):
                name = f"tiny{top}"
                work = proof / name
                for sub in ("cwd", "build", "tmp"):
                    (work / sub).mkdir(parents=True)
                model = work / f"{name}.qnt"
                model.write_text(MODEL.format(name=name, top=top))
                env = {**os.environ, "RAVEN_BUILD_ROOT": str(work / "build"),
                       "TMPDIR": str(work / "tmp")}
                log = work / "out.log"
                command = [str(RAVEN_CLI), "quint", "verify", str(model), *tail("init", "step", name)]
                # Hold both peers until the parent has launched them.
                barrier = """import os
import sys

fd = int(sys.argv[1])
os.read(fd, 1)
os.close(fd)
os.execv(sys.argv[2], sys.argv[2:])
"""
                with log.open("wb") as stream:
                    proc = subprocess.Popen([sys.executable, "-B", "-c", barrier, str(reader), *command],
                                            cwd=work / "cwd", env=env, stdout=stream,
                                            stderr=subprocess.STDOUT, pass_fds=(reader,), process_group=0)
                children.append((proc, log, work, top + 1))
            os.close(writer)
            writer = None
            deadline = time.monotonic() + 280
            for proc, log, _, _ in children:
                status = proc.wait(timeout=max(1, deadline - time.monotonic()))
                print(f"proof child exit {status} log {rel(log)}", flush=True)
                self.assertEqual(status, 0, log.read_text(errors="replace"))
        finally:
            if writer is not None:
                os.close(writer)
            os.close(reader)
            for proc, _, _, _ in children:
                if proc.poll() is None:
                    try:
                        os.killpg(proc.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    proc.wait()
        outputs = set()
        for _, log, work, states in children:
            self.assertRegex(log.read_text(errors="replace"), rf"(?m)^holds safe: veil, {states} states$")
            directory = (work / "cwd/.raven").resolve(strict=True)
            self.assertTrue(directory.is_relative_to(work / "build"))
            outputs.add(directory)
        self.assertEqual(len(outputs), 2)


if __name__ == "__main__":
    prog = unittest.main(exit=False, verbosity=2)
    print("scratch (coordinator-owned): %s" % rel(SCRATCH))
    sys.exit(0 if prog.result.wasSuccessful() else 1)
