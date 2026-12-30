"""Test parallel Veil checks, model source integrity and scene paths."""
from __future__ import annotations

import importlib.util
import os
import signal
import subprocess
import sys
import time
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import raven_paths

RAVEN_CLI = raven_paths.RAVEN
SCRATCH = raven_paths.run_dir("parallel-quint-test")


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
SUCCESS = ("exit", 0, "")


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


class VerifierPaths(unittest.TestCase):
    def test_scene_inputs_resolve_from_an_unrelated_cwd(self):
        elsewhere = SCRATCH / "elsewhere"
        elsewhere.mkdir()
        b = Boundary()
        scene_run = SCRATCH / "scene-run"
        scene_run.mkdir()
        cwd = os.getcwd()
        try:
            os.chdir(elsewhere)
            with mock.patch.object(raven_paths, "run_dir", return_value=scene_run), \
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
                command = [str(RAVEN_CLI), "quint", "verify", str(model),
                           "--main", name, "--init", "init", "--step", "step", "--invariant", "safe"]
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
                children.append((proc, log, work, top + 1, env))
            os.close(writer)
            writer = None
            deadline = time.monotonic() + 280
            for proc, log, _, _, _ in children:
                status = proc.wait(timeout=max(1, deadline - time.monotonic()))
                print(f"proof child exit {status} log {rel(log)}", flush=True)
                self.assertEqual(status, 0, log.read_text(errors="replace"))
        finally:
            if writer is not None:
                os.close(writer)
            os.close(reader)
            for proc, _, _, _, _ in children:
                if proc.poll() is None:
                    try:
                        os.killpg(proc.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    proc.wait()
        outputs = set()
        for _, log, work, states, env in children:
            self.assertRegex(log.read_text(errors="replace"), rf"(?m)^holds safe: veil, {states} states$")
            output = subprocess.check_output(
                [str(RAVEN_CLI), "home", "--project", str(work / "cwd")],
                env=env, text=True, timeout=30)
            directory = Path(output.strip()).resolve(strict=True)
            self.assertTrue(directory.is_relative_to(work / "build"))
            outputs.add(directory)
        self.assertEqual(len(outputs), 2)


if __name__ == "__main__":
    prog = unittest.main(exit=False, verbosity=2)
    print("scratch (coordinator-owned): %s" % rel(SCRATCH))
    sys.exit(0 if prog.result.wasSuccessful() else 1)
