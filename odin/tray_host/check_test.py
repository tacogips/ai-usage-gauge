#!/usr/bin/env python3
"""Regression tests for the child environment built by check.py.

    python3 -B odin/tray_host/check_test.py -v

Children are real subprocesses. Raven's own path policy (vendor/raven/cli/build_paths.py)
runs against a synthetic checkout and home, so no user output is touched.
"""

import hashlib
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import check  # noqa: E402

BUILD_PATHS = os.path.join(check.ROOT, "vendor/raven/cli", "build_paths.py")
KEYS = ["RAVEN_BUILD_ROOT", "TMPDIR", "ODIN_BUILD_ROOT", "TRAY_HOST_PROBE"]
PRINT_ENV = "import json, os; print(json.dumps({k: os.environ.get(k) for k in %r}))" % KEYS


class RunEnvironmentTest(unittest.TestCase):
    def setUp(self):
        scratch = os.path.join(check.ROOT, ".raven")
        tmp = tempfile.TemporaryDirectory(prefix="tray host env ",
                                          dir=scratch if os.path.isdir(scratch) else None)
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.run_dir = self.base / "run"
        for sub in ("logs", "tmp"):
            (self.run_dir / sub).mkdir(parents=True)
        self.project = self.base / "project"
        self.project.mkdir()
        (self.base / "real root").mkdir()
        self.root = self.base / "linked root"
        self.root.symlink_to(self.base / "real root", target_is_directory=True)
        for patcher in (mock.patch.object(check, "RUN", str(self.run_dir)),
                        mock.patch.object(check, "records", []),
                        mock.patch.object(check, "failures", []),
                        mock.patch.dict(os.environ, {"HOME": str(self.base / "home"),
                                                     "XDG_CONFIG_HOME": str(self.base / "config"),
                                                     "TRAY_HOST_PROBE": "kept value"})):
            patcher.start()
            self.addCleanup(patcher.stop)
        os.environ.pop("RAVEN_BUILD_ROOT", None)

    def child(self, name, argv, **kwargs):
        rec, text = check.run(name, argv, **kwargs)
        self.assertEqual(rec["status"], "ok", text)
        return text

    def child_env(self, name, **kwargs):
        return json.loads(self.child(name, [sys.executable, "-B", "-c", PRINT_ENV], **kwargs))

    def effective_root(self, name, **kwargs):
        argv = [sys.executable, "-B", BUILD_PATHS, "--project", str(self.project), "--print-path"]
        return self.child(name, argv, **kwargs).strip()

    def output_under(self, root):
        digest = hashlib.sha256(os.fsencode(self.project)).hexdigest()[:16]
        return str(Path(root).resolve() / ("project-" + digest))

    def configure_other_default(self):
        config = self.base / "config" / "raven"
        config.mkdir(parents=True)
        (config / "config.toml").write_text(
            "[build]\nbuild-dir = %s\n" % json.dumps(str(self.base / "configured default")),
            encoding="utf-8")

    def test_inherited_root_is_effective(self):
        self.configure_other_default()
        os.environ["RAVEN_BUILD_ROOT"] = str(self.root)
        self.assertEqual(self.child_env("env")["RAVEN_BUILD_ROOT"], str(self.root))
        self.assertEqual(self.effective_root("root"), self.output_under(self.base / "real root"))

    def test_linked_checkout_is_accepted_under_inherited_root(self):
        # The relocated checkout: `.raven` was linked for the inherited root while
        # the user's configuration names another destination.
        self.configure_other_default()
        os.environ["RAVEN_BUILD_ROOT"] = str(self.root)
        prepare = [sys.executable, "-B", BUILD_PATHS, "--project", str(self.project)]
        self.child("prepare", prepare)
        self.child("prepare-again", prepare)
        self.assertEqual(os.path.realpath(self.project / ".raven"), self.output_under(self.root))
        # Without the inherited root the same link is a conflict.
        del os.environ["RAVEN_BUILD_ROOT"]
        rec, text = check.run("prepare-without-root", prepare, expect_rc=1)
        self.assertEqual(rec["status"], "ok", text)
        self.assertIn("conflicts with expected output", text)

    def test_explicit_root_overrides_inherited(self):
        os.environ["RAVEN_BUILD_ROOT"] = str(self.root)
        private = str(self.base / "private root")
        extra = {"RAVEN_BUILD_ROOT": private}
        self.assertEqual(self.child_env("env", env_extra=extra)["RAVEN_BUILD_ROOT"], private)
        self.assertEqual(self.effective_root("root", env_extra=extra), self.output_under(private))
        self.assertEqual(os.environ["RAVEN_BUILD_ROOT"], str(self.root))

    def test_tlc_keeps_its_private_root(self):
        os.environ["RAVEN_BUILD_ROOT"] = str(self.root)
        real_run = check.run
        seen = {}

        def probe(name, argv, **kwargs):
            rec, text = real_run(name, [sys.executable, "-B", "-c", PRINT_ENV], **kwargs)
            seen.update(json.loads(text))
            return rec, "No violation"

        with mock.patch.object(check, "run", probe):
            check.tlc("model.qnt")
        self.assertEqual(seen["RAVEN_BUILD_ROOT"], str(self.run_dir / "tlc" / "build"))
        self.assertEqual(seen["TMPDIR"], str(self.run_dir / "tlc" / "tmp"))
        self.assertEqual(check.failures, [])

    def test_default_root_stays_unset(self):
        self.assertIsNone(self.child_env("env")["RAVEN_BUILD_ROOT"])
        self.assertEqual(self.effective_root("root"),
                         self.output_under(self.base / "home" / ".builds" / "raven"))

    def test_other_environment_is_kept_and_scratch_is_run_local(self):
        os.environ["ODIN_BUILD_ROOT"] = str(self.base / "outer odin")
        env = self.child_env("env")
        self.assertEqual(env["TRAY_HOST_PROBE"], "kept value")
        self.assertEqual(env["TMPDIR"], str(self.run_dir / "tmp"))
        self.assertEqual(env["ODIN_BUILD_ROOT"], str(self.run_dir / "odin-build"))


if __name__ == "__main__":
    unittest.main()
