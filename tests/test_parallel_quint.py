"""Test parallel TLC processes, model source integrity and scene paths."""
from __future__ import annotations

import importlib.util
import os
import re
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
        self.assertNotRegex(tm, r'quint\("quint-tlc"')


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
