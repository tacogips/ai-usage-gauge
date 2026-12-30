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
        self.target = build.raven_build_path(self.project)
        self.assertEqual(self.target.parent, self.base)

    def check_output(self, expected):
        fd = build.output(self.stack, self.fd)
        self.assertTrue(os.path.samestat(os.fstat(fd), expected.stat()))

    def test_xdg(self):
        self.check_output(self.target)
        self.assertEqual(self.link.readlink(), self.target)

    def override(self):
        root = self.project.parent / "Override root"
        self.stack.enter_context(patch.dict(os.environ, {"RAVEN_BUILD_ROOT": str(root)}))
        target = build.raven_build_path(self.project)
        self.assertEqual(target.parent, root.resolve())
        return target

    def implicit(self):
        # No Raven config: the isolated default under the private HOME applies.
        (self.project.parent / "config/raven/config.toml").unlink()
        return build.raven_build_path(self.project)

    def reject_local_directory(self, target):
        self.link.mkdir(mode=0o700)
        sentinel = self.link / "keep"
        sentinel.write_bytes(b"unchanged")
        before = self.link.lstat()
        with self.assertRaisesRegex(ValueError, "conflicts with expected output.*raven builds migrate"):
            build.output(self.stack, self.fd)
        self.assertTrue(os.path.samestat(before, self.link.lstat()))
        self.assertFalse(self.link.is_symlink())
        self.assertEqual(sentinel.read_bytes(), b"unchanged")
        self.assertEqual(list(self.link.iterdir()), [sentinel])
        self.assertFalse(target.exists())
        self.assertFalse(self.base.exists())

    def test_local_directory_conflicts_with_xdg(self):
        self.reject_local_directory(self.target)

    def test_local_directory_conflicts_with_override(self):
        self.reject_local_directory(self.override())

    def test_foreign_link_conflicts_when_explicit(self):
        other = self.project / "other"
        other.mkdir(mode=0o700)
        for resolve in (lambda: self.target, self.override):
            target = resolve()
            self.link.unlink(missing_ok=True)
            self.link.symlink_to(other)
            with self.assertRaisesRegex(ValueError, "symlink to .*conflicts"):
                build.output(self.stack, self.fd)
            self.assertEqual(self.link.readlink(), other)
            self.assertFalse(target.exists())

    def test_regular_file_conflicts_when_explicit(self):
        self.link.write_bytes(b"keep")
        for resolve in (lambda: self.target, self.override):
            target = resolve()
            with self.assertRaisesRegex(ValueError, r"\(file\) conflicts"):
                build.output(self.stack, self.fd)
            self.assertEqual(self.link.read_bytes(), b"keep")
            self.assertFalse(target.exists())

    def test_override_absent_and_matching(self):
        target = self.override()
        self.check_output(target)
        self.assertEqual(self.link.readlink(), target)
        self.assertFalse(self.target.exists())
        (target / "keep").write_bytes(b"x")
        self.check_output(target)
        self.assertEqual((target / "keep").read_bytes(), b"x")

    def test_implicit_local_directory(self):
        target = self.implicit()
        self.link.mkdir(mode=0o700)
        self.check_output(self.link)
        self.assertFalse(self.link.is_symlink())
        self.assertFalse(target.exists())

    def test_implicit_absent_and_foreign_link(self):
        target = self.implicit()
        self.check_output(target)
        self.assertEqual(self.link.readlink(), target)
        self.link.unlink()
        other = self.project / "other"
        other.mkdir(mode=0o700)
        self.link.symlink_to(other)
        with self.assertRaisesRegex(ValueError, "unexpected Raven link"):
            build.output(self.stack, self.fd)
        self.assertEqual(self.link.readlink(), other)

    def race(self, winner):
        run = build.raven_builds

        def compete(project, action):
            if action == "prepare":
                winner.mkdir(parents=True, exist_ok=True)
                self.link.symlink_to(winner)
            return run(project, action)

        return patch.object(build, "raven_builds", side_effect=compete)

    def test_matching_winner(self):
        with self.race(self.target) as run:
            self.check_output(self.target)
            self.assertEqual([args[1] for args, _ in run.call_args_list], ["path", "prepare"])

    def test_conflicting_winner(self):
        other = self.project / "other"
        other.mkdir(mode=0o700)
        sentinel = other / "keep"
        sentinel.write_bytes(b"unchanged")
        with self.race(other), self.assertRaisesRegex(ValueError, "conflicts with expected output"):
            build.output(self.stack, self.fd)
        self.assertEqual(self.link.readlink(), other)
        self.assertEqual(list(other.iterdir()), [sentinel])
        self.assertEqual(sentinel.read_bytes(), b"unchanged")


if __name__ == "__main__":
    unittest.main()
