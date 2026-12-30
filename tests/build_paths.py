"""Exercise per-checkout output links and safe migration in disposable trees."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
RAVEN = ROOT / "bin/raven"


class BuildPaths(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="build paths ", dir=ROOT / ".raven")
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name).resolve()
        self.root = base / "external volume"
        self.project = base / "one" / "same"
        self.project.mkdir(parents=True)
        self.local = self.project / ".raven"
        self.target = self.configured(self.project, self.root)

    def call(self, action, project=None, root=None, expect=0):
        command = [RAVEN, "home"] if action == "home" else [RAVEN, "builds", action]
        env = dict(os.environ)
        if root is not None:
            env["RAVEN_BUILD_ROOT"] = str(root)
        result = subprocess.run([*command, "--project", project or self.project],
                                env=env, check=False, capture_output=True, text=True)
        self.assertEqual(result.returncode, expect, result.stdout + result.stderr)
        return result.stderr if expect else result.stdout.rstrip("\n")

    def configured(self, project=None, root=None):
        return Path(self.call("path", project, root))

    def active(self, project=None):
        return Path(self.call("home", project))

    def prepare(self, project=None, root=None, *, migrate=False, expect=0):
        return self.call("migrate" if migrate else "prepare", project, root, expect)

    def test_pinned_sources(self):
        """Raven comes only from the submodule: nothing of it is tracked, and the links lead there."""
        checkout = Path(__file__).resolve().parents[1]
        self.assertTrue((checkout / "vendor/raven/cli/main.odin").is_file())
        self.assertFalse(os.path.lexists(checkout / "cli"))
        links = {"ir": "vendor/raven/ir", "quint-odin": "vendor/raven/quint-odin"}
        links |= {f"lean-odin/{n}": f"../vendor/raven/lean-odin/{n}"
                  for n in ("Audit.lean", "runtime.c")}
        for link, target in links.items():
            with self.subTest(link=link):
                self.assertEqual(os.readlink(checkout / link), target)
                self.assertTrue((checkout / link).exists())
        tracked = subprocess.run(["git", "ls-files", "--", *links], cwd=checkout, check=True, capture_output=True, text=True)
        self.assertEqual(tracked.stdout, "")

    def test_unconfigured_local_output_is_preserved(self):
        self.local.mkdir()
        (self.local / "sentinel").write_text("keep")
        home = self.root / "home"
        with patch.dict(os.environ, {"HOME": str(home), "XDG_CONFIG_HOME": str(home / "config"),
                                     "RAVEN_BUILD_ROOT": ""}):
            target = self.configured(self.project)
            self.prepare(self.project)
            self.assertFalse(self.local.is_symlink())
            self.assertEqual(self.active(self.project), self.local)
            self.assertEqual((self.local / "sentinel").read_text(), "keep")
            self.assertFalse(target.exists())

    def test_checkout_identity(self):
        other = self.project.parents[1] / "two" / "same"
        other.mkdir(parents=True)
        alias = other.parent / "alias"
        alias.symlink_to(self.project)
        for project in (alias, other, self.project):
            self.prepare(project, self.root)
        digest = hashlib.sha256(os.fsencode(self.project)).hexdigest()[:16]
        self.assertEqual(self.local.resolve(), self.root / f"same-{digest}")
        self.assertEqual(self.configured(alias, self.root), self.target)
        self.assertNotEqual((other / ".raven").resolve(), self.target)
        self.assertEqual((alias / "_apalache-out").resolve(), self.target / "_apalache-out")

    def check_move(self):
        for name in (".raven", "_apalache-out"):
            p = self.project / name
            p.mkdir()
            (p / "old").write_text(name)
            (p / "ref").symlink_to("old")
            if hasattr(os, "mkfifo"):
                os.mkfifo(p / "fifo")
        self.prepare(self.project, self.root, expect=1)
        self.assertFalse(self.local.is_symlink())
        self.prepare(self.project, self.root, migrate=True)
        self.prepare(self.project, self.root, migrate=True)
        for name in (".raven", "_apalache-out"):
            p = self.project / name
            self.assertTrue(p.is_symlink())
            self.assertTrue((p / "ref").is_symlink())
            self.assertEqual((p / "ref").read_text(), name)
            if hasattr(os, "mkfifo"):
                self.assertTrue((p / "fifo").is_fifo())

    def test_explicit_config_rejects_local_output_without_mutation(self):
        config = self.root / "config/raven/config.toml"
        config.parent.mkdir(parents=True)
        config.write_text(f'[build]\nbuild-dir = "{self.root}/outputs"\n')
        self.local.mkdir()
        (self.local / "sentinel").write_text("keep")
        with patch.dict(os.environ, {"XDG_CONFIG_HOME": str(config.parent.parent),
                                      "RAVEN_BUILD_ROOT": ""}):
            target = self.configured(self.project)
            self.assertIn("conflicts", self.prepare(self.project, expect=1))
            self.assertEqual(self.active(self.project), self.local)
            self.assertFalse(target.exists())
            self.assertEqual((self.local / "sentinel").read_text(), "keep")

    def test_explicit_live_setup_is_idempotent(self):
        config = self.root / "config/raven/config.toml"
        config.parent.mkdir(parents=True)
        config.write_text(f'[build]\nbuild-dir = "{self.root}/outputs"\n')
        with patch.dict(os.environ, {"XDG_CONFIG_HOME": str(config.parent.parent),
                                     "RAVEN_BUILD_ROOT": ""}):
            target = self.configured(self.project)
            self.assertEqual(self.active(self.project), target)
            self.assertFalse(target.exists())
            self.assertFalse(self.local.exists())
            self.prepare(self.project)
            (self.local / "sentinel").write_text("keep")
            (self.project / "_apalache-out" / "sentinel").write_text("paired")
            self.prepare(self.project)
            self.assertEqual(self.active(self.project), target)
            self.assertEqual((self.local / "sentinel").read_text(), "keep")
            self.assertEqual((self.project / "_apalache-out" / "sentinel").read_text(), "paired")

    def test_move(self):
        self.check_move()

    def test_cross_volume(self):
        # Exercise Raven's injected EXDEV path with the same file, link and FIFO
        # coverage as test_move. Keep the added fixture in this disposable copy.
        raven = ROOT / "vendor/raven"
        staged = self.project / "raven"
        staged.mkdir()
        for entry in raven.iterdir():
            if entry.name not in {".git", ".raven", "cli"}:
                (staged / entry.name).symlink_to(entry, target_is_directory=entry.is_dir())
        shutil.copytree(raven / "cli", staged / "cli")
        test = staged / "cli/build_paths_test.odin"
        source = test.read_text()
        start = source.index("test_cross_volume ::")
        end = source.index("\n@(test)", start)
        fixture = source[start:end]
        if hasattr(os, "mkfifo"):
            create = '\t\tput(t, path_join(path, "old"), path_name(path))\n'
            check = '\t\ttesting.expect_value(t, content(path_join(path, "ref")), path_name(path))\n'
            self.assertEqual(fixture.count(create), 1)
            self.assertEqual(fixture.count(check), 1)
            fixture = fixture.replace(create, create +
                '\t\ttesting.expect_value(t, posix.mkfifo(cstr(path_join(path, "fifo")), {.IRUSR, .IWUSR}), .OK)\n')
            fixture = fixture.replace(check, check +
                '\t\ttesting.expect_value(t, kind_of_entry(path_join(path, "fifo")), Entry_Kind.Fifo)\n')
            test.write_text((source[:start] + fixture + source[end:]).replace(
                'import "core:testing"', 'import "core:testing"\nimport "core:sys/posix"', 1))
        # Use the vendored CLI unit test's allocator settings for its arena fixtures.
        env = dict(os.environ, TMPDIR=str(staged), TMP=str(staged), TEMP=str(staged))
        result = subprocess.run([
            "odin", "test", str(staged / "cli"), "-o:none",
            "-define:ODIN_TEST_NAMES=main.test_cross_volume",
            "-define:ODIN_TEST_TRACK_MEMORY=false", f"-out:{staged / 'cross-volume'}",
        ], cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertRegex(result.stdout, r"Finished 1 test in")

    def test_nonempty_destination(self):
        self.local.mkdir()
        self.target.mkdir(parents=True)
        for p in (self.local, self.target):
            (p / "old").write_text(str(p))
        self.prepare(self.project, self.root, migrate=True, expect=1)
        for p in (self.local, self.target):
            self.assertEqual((p / "old").read_text(), str(p))

    def test_custom_link_and_invalid_inputs(self):
        self.local.write_text("preserve")
        self.prepare(self.project, self.root, migrate=True, expect=1)
        self.assertEqual(self.local.read_text(), "preserve")
        self.local.unlink()
        self.prepare(self.project, self.local, expect=1)
        custom = self.root / "custom"
        self.local.symlink_to(custom)
        self.prepare(self.project, self.root, expect=1)
        custom.mkdir(parents=True)
        (custom / "sentinel").write_text("keep")
        self.prepare(self.project, self.root, expect=1)
        self.assertTrue(self.local.is_symlink())
        self.assertEqual(self.local.resolve(), custom)
        self.assertEqual((custom / "sentinel").read_text(), "keep")
        self.assertFalse(os.path.lexists(self.project / "_apalache-out"))
        self.assertFalse(self.target.exists())
        self.prepare(self.project, self.root, migrate=True, expect=1)
        self.assertEqual(self.local.resolve(), custom)


if __name__ == "__main__":
    unittest.main()
