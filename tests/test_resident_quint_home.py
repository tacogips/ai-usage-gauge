"""Resident Quint tool staging: private scratch ownership and cleanup.

    mise exec -- python -B tests/test_resident_quint_home.py

Run from the repository root. Uses the genuine installed Quint for the real
test; the other tests stage a small fake runtime source and fake children.
"""
from pathlib import Path
import importlib.util
import json
import os
import shutil
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path.cwd().resolve()
SPEC = importlib.util.spec_from_file_location("resident_check", ROOT / "odin" / "resident_app" / "check.py")
check = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(check)  # captures the installed Quint location before any HOME override
REAL_SOURCE = check.QUINT_SOURCE


def make_runtime(source: Path) -> None:
    ev = source / "rust-evaluator-v0.8.0"
    ev.mkdir(parents=True)
    (ev / "quint_evaluator").write_text("#!/bin/sh\n")
    (ev / "quint_evaluator").chmod(0o755)
    (ev / "readonly.txt").write_text("x")
    (ev / "readonly.txt").chmod(0o444)
    ap = source / "apalache-dist-0.62.4" / "apalache"
    (ap / "bin").mkdir(parents=True)
    (ap / "lib").mkdir()
    (ap / "bin" / "apalache-mc").write_text("#!/bin/sh\n")
    (ap / "bin" / "apalache-mc").chmod(0o755)
    (ap / "lib" / "apalache.jar").write_bytes(b"jar")
    (ap / "lib" / "alias.jar").symlink_to("apalache.jar")


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        tmp = Path(self.tmp.name)
        phys = tmp / "physical root"
        phys.mkdir()
        self.link = tmp / "build link"
        self.link.symlink_to(phys)
        patches = [
            mock.patch.dict(os.environ, {"ODIN_BUILD_ROOT": str(self.link), "DENO_DIR": "/inherited/deno",
                                         "QUINT_HOME": str(tmp / "ambient-quint"),
                                         "XDG_CACHE_HOME": "/inherited/cache", "TMPDIR": str(tmp / "ambient"),
                                         "JAVA_TOOL_OPTIONS": "-Duser.home=/inherited"}),
            mock.patch.object(check, "RAVEN", tmp / "raven"),
            mock.patch.object(check, "STATUS", tmp / "raven" / "status.log"),
        ]
        for p in patches:
            p.start()
            self.addCleanup(p.stop)
        self.paths = check._odin_paths()
        self.build = self.paths.build_dir(ROOT)
        self.source = tmp / "source .quint"
        make_runtime(self.source)
        self.before = self.snapshot(self.source)
        (self.build / "run.unrelated").mkdir()
        (self.build / "run.unrelated" / "keep").write_text("keep")

    @staticmethod
    def snapshot(tree: Path):
        return sorted((str(p.relative_to(tree)), p.stat().st_mode, p.is_symlink()) for p in tree.rglob("*"))

    def owned(self):
        return sorted(p.name for p in self.build.iterdir() if p.name.startswith("run.") and p.name != "run.unrelated")

    def assert_untouched(self):
        self.assertEqual(self.owned(), [])
        self.assertEqual((self.build / "run.unrelated" / "keep").read_text(), "keep")
        self.assertEqual(self.snapshot(self.source), self.before)

    def stage(self, run, name, code, env, cwd=None, **kw):
        return run.stage(name, [sys.executable, "-B", "-c", code], cwd=cwd, env=env, **kw)


class Staging(Base):
    def test_fresh_isolated_spaced_symlinked_root(self):
        run = check.Run()
        seen = []
        code = ("import json,os;from pathlib import Path;h=Path(os.environ['HOME']);"
                "print(json.dumps({k:os.environ[k] for k in ('HOME','QUINT_HOME','TMPDIR','TMP','TEMP','DENO_DIR','XDG_CACHE_HOME','JAVA_TOOL_OPTIONS')}"
                "|{'cwd':os.getcwd(),'marker':(h/'marker').exists()}));(h/'marker').write_text('1')")
        for _ in range(2):
            with check.quint_scratch(run, source=self.source) as (env, work):
                work_dir = work / "w"
                work_dir.mkdir()
                ok, out = self.stage(run, f"probe-{len(seen)}", code, env, cwd=work_dir)
                self.assertTrue(ok, out)
                info = json.loads(out.strip().splitlines()[-1])
                self.assertFalse(info["marker"])
                home = Path(info["HOME"])
                self.assertEqual(Path(info["QUINT_HOME"]), home / ".quint")
                self.assertTrue(str(home).startswith(str(self.link) + os.sep))
                self.assertEqual(home.resolve().parent.parent, self.build.resolve())
                self.assertTrue(home.parent.name.startswith("run."))
                self.assertEqual(oct(home.parent.stat().st_mode & 0o777), "0o700")
                for k in ("TMPDIR", "TMP", "TEMP", "DENO_DIR", "XDG_CACHE_HOME"):
                    self.assertEqual(Path(info[k]).resolve().parent, home.resolve().parent, k)
                self.assertIn(f'-Duser.home="{home}"', info["JAVA_TOOL_OPTIONS"])
                self.assertIn(f'-Djava.io.tmpdir="{home.parent}', info["JAVA_TOOL_OPTIONS"])
                self.assertEqual(Path(info["cwd"]).resolve(), work_dir.resolve())
                self.assertTrue((home / ".quint" / "rust-evaluator-v0.8.0" / "quint_evaluator").is_file())
                self.assertTrue(os.access(home / ".quint" / "rust-evaluator-v0.8.0" / "quint_evaluator", os.X_OK))
                self.assertFalse((home / ".quint" / "apalache-dist-0.62.4" / "apalache" / "lib" / "alias.jar").resolve()
                                 .is_relative_to(self.source.resolve()))
                seen.append(home.parent.name)
            self.assertEqual(self.owned(), [])
        self.assertEqual(len(set(seen)), 2)
        self.assert_untouched()
        for log in (run.R / "logs").glob("*.log"):
            self.assertTrue(log.read_text().rstrip().endswith("END-OF-LOG"))

    def test_missing_cli_runtime_partial_copy_fail_closed(self):
        def no_launch(*a, **k):
            raise AssertionError("Quint launched")
        with mock.patch.object(check.subprocess, "Popen", no_launch):
            run = check.Run()
            with mock.patch.object(check.shutil, "which", lambda name, *a, **k: None):
                with self.assertRaisesRegex(check.QuintScratchError, "missing tool"):
                    with check.quint_scratch(run, source=self.source):
                        self.fail("body must not run")
            self.assert_untouched()
            shutil.rmtree(self.source / "apalache-dist-0.62.4")
            self.before = self.snapshot(self.source)
            with self.assertRaisesRegex(check.QuintScratchError, "runtime missing"):
                with check.quint_scratch(run, source=self.source):
                    self.fail("body must not run")
            self.assert_untouched()
            make_runtime(Path(self.tmp.name) / "again")
            again = Path(self.tmp.name) / "again"
            (again / "apalache-dist-0.62.4" / "apalache" / "lib" / "apalache.jar").unlink()
            (again / "apalache-dist-0.62.4" / "apalache" / "lib" / "alias.jar").unlink()
            with self.assertRaisesRegex(check.QuintScratchError, "no jar"):
                with check.quint_scratch(run, source=again):
                    self.fail("body must not run")
            self.assertEqual(self.owned(), [])
            # escaping link
            make_runtime(Path(self.tmp.name) / "esc")
            esc = Path(self.tmp.name) / "esc"
            (esc / "rust-evaluator-v0.8.0" / "out").symlink_to(self.build)
            with self.assertRaisesRegex(check.QuintScratchError, "escapes"):
                with check.quint_scratch(run, source=esc):
                    self.fail("body must not run")
            self.assertEqual(self.owned(), [])
            # partial copy: the copy loses a file (fresh runtime; the one above was damaged on purpose)
            make_runtime(Path(self.tmp.name) / "fresh")
            fresh = Path(self.tmp.name) / "fresh"
            real_copytree = shutil.copytree

            def partial(src, dst, *a, **k):
                out = real_copytree(src, dst, *a, **k)
                for p in sorted(Path(dst).rglob("*")):
                    if p.is_file() and not p.is_symlink() and p.name == "readonly.txt":
                        p.chmod(0o600)
                        p.unlink()
                return out
            with mock.patch.object(check.shutil, "copytree", partial):
                with self.assertRaisesRegex(check.QuintScratchError, "copy incomplete"):
                    with check.quint_scratch(run, source=fresh):
                        self.fail("body must not run")
            # copy interrupted midway
            def broken(src, dst, *a, **k):
                Path(dst).mkdir(parents=True)
                (Path(dst) / "half").write_text("x")
                raise OSError("disk full")
            with mock.patch.object(check.shutil, "copytree", broken):
                with self.assertRaisesRegex(OSError, "disk full"):
                    with check.quint_scratch(run, source=fresh):
                        self.fail("body must not run")
            self.assertEqual(self.owned(), [])

    def test_body_exception_nonzero_stage_and_timeout_release_scratch(self):
        run = check.Run()
        with self.assertRaisesRegex(ValueError, "boom"):
            with check.quint_scratch(run, source=self.source):
                raise ValueError("boom")
        self.assertEqual(self.owned(), [])
        with check.quint_scratch(run, source=self.source) as (env, work):
            ok, _ = self.stage(run, "nonzero", "raise SystemExit(3)", env)
            self.assertFalse(ok)
            ok, _ = self.stage(run, "slow", "import time;time.sleep(60)", env, timeout=1)
            self.assertFalse(ok)
        self.assertEqual(self.owned(), [])
        by = {s["stage"]: s for s in run.stages}
        self.assertEqual(by["nonzero"]["exit"], 3)
        self.assertTrue(by["slow"]["timeout"])
        self.assertTrue(Path(by["slow"]["log"]).read_text().rstrip().endswith("END-OF-LOG"))
        self.assert_untouched()

    def test_gate_exception_is_recorded_and_reraised(self):
        run = check.Run()
        with mock.patch.object(check, "quint_stages", side_effect=RuntimeError("stage crash")):
            with mock.patch.object(check, "QUINT_SOURCE", self.source):
                with self.assertRaisesRegex(RuntimeError, "stage crash"):
                    check.quint_gate(run, ROOT / "model.qnt")
        self.assertTrue(any("stage crash" in p for p in run.problems))
        self.assertEqual(self.owned(), [])

    def test_cleanup_failure_never_passes(self):
        def fail_cleanup(owned):
            raise OSError("cannot release")
        run = check.Run()
        with mock.patch.object(check, "_force_rmtree", fail_cleanup):
            with self.assertRaisesRegex(check.QuintScratchError, "cleanup failed"):
                with check.quint_scratch(run, source=self.source):
                    pass
            self.assertEqual(len(self.owned()), 1)
        # through the gate: recorded as a problem, so the verdict cannot be PASS
        run2 = check.Run()
        with mock.patch.object(check, "_force_rmtree", fail_cleanup), \
                mock.patch.object(check, "quint_stages", lambda *a: None), \
                mock.patch.object(check, "QUINT_SOURCE", self.source):
            check.quint_gate(run2, ROOT / "model.qnt")
        self.assertTrue(any("cleanup failed" in p for p in run2.problems))
        # with a body exception active: the body exception stays primary, both reported
        run3 = check.Run()
        with mock.patch.object(check, "_force_rmtree", fail_cleanup):
            with self.assertRaises(ValueError) as cm:
                with check.quint_scratch(run3, source=self.source):
                    raise ValueError("primary")
        self.assertEqual(str(cm.exception), "primary")
        self.assertTrue(any("cannot release" in n for n in cm.exception.__notes__))
        self.assertTrue(any("cleanup failed" in p for p in run3.problems))
        self.assertEqual((self.build / "run.unrelated" / "keep").read_text(), "keep")


class RealQuint(Base):
    def test_installed_quint_typecheck_and_directed_itf(self):
        self.assertIsNotNone(shutil.which("quint"), "run via: mise exec -- python -B tests/test_resident_quint_home.py")
        model = ROOT / check.PKG / "model" / "resident.qnt"
        run = check.Run()
        traces = run.R / "traces" / "directed"
        traces.mkdir(parents=True)
        with check.quint_scratch(run, source=REAL_SOURCE) as (env, work):
            home = Path(env["HOME"])
            self.assertEqual(home.resolve().parent.parent, self.build.resolve())
            self.assertTrue((home / ".quint").is_dir())
            for d in ("tc", "dir"):
                (work / d).mkdir()
            ok, out = run.stage("quint-typecheck", ["quint", "typecheck", str(model)], cwd=work / "tc", env=env)
            self.assertTrue(ok, out)
            ok, out = run.stage("quint-directed", ["quint", "test", str(model), "--main", "resident_normal", "--backend", "rust",
                                                   "--match", ".*Test$", f"--out-itf={traces}/{{test}}.itf.json"],
                                cwd=work / "dir", env=env, match=r"[1-9]\d* passing")
            self.assertTrue(ok, out)
            real_home = Path.home().resolve()
            private_quint = (home / ".quint").resolve()
            self.assertNotEqual(home.resolve(), real_home)
            self.assertEqual(Path(env["QUINT_HOME"]).resolve(), private_quint)
            for original in (real_home / ".quint", REAL_SOURCE):
                self.assertFalse(private_quint.is_relative_to(original.resolve()))
        self.assertEqual(self.owned(), [])
        itfs = sorted(traces.glob("*.itf.json"))
        self.assertTrue(itfs)
        data = json.loads(itfs[0].read_text())
        self.assertGreaterEqual(len(data["states"]), 2)  # an initial state and a transition
        for s in run.stages:
            self.assertTrue(Path(s["log"]).read_text().rstrip().endswith("END-OF-LOG"))
        self.assertFalse((run.R / "quint-home").exists())
        self.assertEqual((self.build / "run.unrelated" / "keep").read_text(), "keep")


if __name__ == "__main__":
    unittest.main()
