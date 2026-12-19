"""Verify Raven output selection without touching the developer's configuration."""
from contextlib import ExitStack
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import gauge_bundle as build


class OutputTest(unittest.TestCase):
    def setUp(self):
        self.stack = ExitStack()
        self.addCleanup(self.stack.close)
        lab = Path(self.stack.enter_context(tempfile.TemporaryDirectory(dir=ROOT / ".raven"))).resolve()
        self.project = lab / "Gauge checkout"
        self.project.mkdir(mode=0o700)
        self.link = self.project / ".raven"
        config = lab / "config/raven/config.toml"
        config.parent.mkdir(parents=True)
        self.base = lab / "Raven output"
        config.write_text(f'[build]\nbuild-dir = "{self.base}/{{workspace-name}}-{{workspace-path-hash}}"\n')
        self.stack.enter_context(patch.dict(os.environ, {
            "HOME": str(lab), "XDG_CONFIG_HOME": str(lab / "config"),
        }, clear=True))
        self.stack.enter_context(patch.object(build, "PROJECT", self.project))
        self.fd = build.held(self.stack, os.open(self.project, build.DIR_FLAGS))
        self.target = build.configured_dir(self.project)
        self.assertEqual(self.target.parent, self.base)

    def check_output(self, expected):
        fd = build.output(self.stack, self.fd)
        self.assertTrue(os.path.samestat(os.fstat(fd), expected.stat()))

    def test_xdg(self):
        self.check_output(self.target)
        self.assertEqual(self.link.readlink(), self.target)

    def test_local_directory(self):
        self.link.mkdir(mode=0o700)
        self.check_output(self.link)
        self.assertFalse(self.link.is_symlink())
        self.assertFalse(self.base.exists())

    def race(self, winner):
        create = os.symlink

        def compete(src, dst, **kwargs):
            create(winner, dst, **kwargs)
            create(src, dst, **kwargs)

        return patch.object(os, "symlink", side_effect=compete)

    def test_matching_winner(self):
        with self.race(self.target) as create:
            self.check_output(self.target)
            create.assert_called_once()

    def test_conflicting_winner(self):
        other = self.project / "other"
        other.mkdir(mode=0o700)
        sentinel = other / "keep"
        sentinel.write_bytes(b"unchanged")
        with self.race(other), self.assertRaisesRegex(ValueError, "Raven link changed"):
            build.output(self.stack, self.fd)
        self.assertEqual(self.link.readlink(), other)
        self.assertEqual(list(other.iterdir()), [sentinel])
        self.assertEqual(sentinel.read_bytes(), b"unchanged")


if __name__ == "__main__":
    unittest.main()
