"""Exercise private staging and atomic replacement without touching the live output."""
import fcntl
import hashlib
import os
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import gauge_bundle as build
import gauge_native_stage as native


def snapshot(path):
    if not path.exists():
        return None
    return [(p.relative_to(path), p.lstat().st_ino, p.lstat().st_mode,
             hashlib.sha256(p.read_bytes()).digest() if p.is_file() else None)
            for p in [path, *sorted(path.rglob("*"))]]


def run_workers(command, cwd, timeout=1400, popen=subprocess.Popen):
    reader, writer = os.pipe()
    workers = []
    try:
        for _ in range(2):
            workers.append(popen([*command, str(reader)], cwd=cwd, pass_fds=(reader,)))
        os.close(reader)
        reader = None
        os.close(writer)
        writer = None
        return [worker.wait(timeout=timeout) for worker in workers]
    finally:
        if reader is not None:
            os.close(reader)
        if writer is not None:
            os.close(writer)
        for worker in workers:
            if worker.poll() is None:
                worker.terminate()
        for worker in workers:
            try:
                worker.wait(timeout=5)
            except subprocess.TimeoutExpired:
                worker.kill()
                worker.wait()


@unittest.skipUnless(sys.platform == "darwin", "macOS bundle")
class Publication(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory(dir=(ROOT / ".raven").resolve(), prefix="bundle lab ")
        self.addCleanup(scratch.cleanup)
        self.base = Path(scratch.name)
        self.repo = self.base / "Gauge checkout"
        self.repo.mkdir()
        (self.repo / "scripts").mkdir()
        for source in (ROOT / "scripts").glob("gauge*.py"):
            shutil.copy(source, self.repo / "scripts")
        for folder in ("bin", "odin", "vendor"):
            (self.repo / folder).symlink_to(ROOT / folder)
        shutil.copytree(ROOT / "Resources", self.repo / "Resources")
        self.enterContext(patch.object(build, "PROJECT", self.repo))
        self.enterContext(patch.dict(os.environ, RAVEN_BUILD_ROOT=str(self.base / "Raven output")))
        self.link = self.repo / ".raven"
        self.leaf = build.raven_build_path(self.repo)
        self.ns = self.leaf / "gauge-bundle"
        self.app = self.ns / "AI Usage Gauge.app"
        self.foreign = self.base / "foreign"
        self.foreign.mkdir()
        (self.foreign / "sentinel").write_text("preserve")
        self.icon = self.repo / "Resources/AppIcon.icns"

    def reject(self):
        before = snapshot(self.app)
        with self.assertRaises((OSError, ValueError, subprocess.CalledProcessError)):
            build.build()
        self.assertEqual(snapshot(self.app), before)
        self.assertFalse(list(self.ns.glob(".stage-*")))
        with (self.ns / "build.lock").open("rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_foreign_paths(self):
        self.leaf.parent.mkdir()
        self.leaf.mkdir()
        self.ns.mkdir(mode=0o700)
        before = snapshot(self.foreign)
        for target in (self.link, self.leaf, self.ns, self.ns / "build.lock", self.app):
            with self.subTest(target=target.name):
                saved = target.with_suffix(".saved")
                if target.exists():
                    target.rename(saved)
                target.symlink_to(self.foreign)
                with self.assertRaises((OSError, ValueError)):
                    build.build()
                self.assertEqual(os.readlink(target), str(self.foreign))
                target.unlink()
                if saved.exists():
                    saved.rename(target)
                self.assertEqual(snapshot(self.foreign), before)
        decoy = self.leaf.parent / "decoy"
        decoy.symlink_to(self.foreign / "inner")
        (self.foreign / "inner").mkdir()
        (self.foreign / self.leaf.name).mkdir()
        raw = f"{decoy}/../{self.leaf.name}"
        self.assertEqual(os.readlink(self.link), str(self.leaf))
        self.link.unlink()
        self.link.symlink_to(raw)
        before = snapshot(self.foreign)
        with self.assertRaises(ValueError):
            build.build()
        self.assertEqual(os.readlink(self.link), raw)
        self.assertEqual(before, snapshot(self.foreign))
        self.link.unlink()
        paired = self.repo / "_apalache-out"
        self.assertEqual(paired.readlink(), self.leaf / "_apalache-out")
        paired.unlink()
        for folder in (".raven", "_apalache-out"):
            with patch.dict(os.environ, RAVEN_BUILD_ROOT=str(self.repo / folder)):
                with self.assertRaises(ValueError):
                    build.build()
            self.assertFalse((self.repo / folder).exists())

    def test_pinned_namespace(self):
        def substitute(project, owner, stage, compiler):
            with native.relative_to_fd(stage):
                native.APP.mkdir()
            self.ns.rename(self.base / "saved")
            self.ns.symlink_to(self.foreign)

        before = snapshot(self.foreign)
        with patch.object(build, "assemble", substitute), self.assertRaises(ValueError):
            build.build()
        self.assertEqual(before, snapshot(self.foreign))
        self.assertEqual([p.name for p in (self.base / "saved").iterdir()], ["build.lock"])

    def failures(self):
        actual_run = subprocess.run
        for kind in ("partial", "absent", "empty", "no-mode", "script"):
            def simulate(args, **kw):
                if args[1] != "build" or Path(args[0]).name != "odin":
                    return actual_run(args, **kw)
                out = Path(args[-1].removeprefix("-out:"))
                if kind != "absent":
                    out.write_bytes(b"" if kind == "empty" else b"#!/bin/sh\nexit 2\n")
                    if kind != "no-mode":
                        out.chmod(0o755)
                if kind == "partial":
                    raise subprocess.CalledProcessError(1, args)
                return subprocess.CompletedProcess(args, 0)
            with self.subTest(kind=kind), patch.object(subprocess, "run", simulate):
                self.reject()
        # Simulate a valid compiler output without executing the substitute.
        fixture = self.base / "native-fixture"
        subprocess.run(["/usr/bin/cc", "-x", "c", "-", "-o", fixture], check=True,
                       input=b"int main(void) { return 42; }", timeout=120)
        for failure in ("sign", "verify"):
            calls = []
            def inject_failure(args, **kw):
                if args[1] == "build" and Path(args[0]).name == "odin":
                    shutil.copy2(fixture, Path(args[-1].removeprefix("-out:")))
                    return subprocess.CompletedProcess(args, 0)
                if args[0] == "/usr/bin/codesign" and args[1] == "--force":
                    calls.append("sign")
                    if failure == "sign":
                        raise subprocess.CalledProcessError(1, args)
                if args[0] == "/usr/bin/codesign" and args[1] == "--verify" and Path(args[-1]) == native.APP and Path.cwd().name.startswith(".stage-"):
                    calls.append("verify")
                    raise subprocess.CalledProcessError(1, args)
                if str(args[0]).startswith("./"):
                    self.fail("unexpected execution of substituted binary")
                return actual_run(args, **kw)
            with self.subTest(failure=failure), patch.object(subprocess, "run", inject_failure):
                self.reject()
                self.assertIn(failure, calls)

        icon = self.icon.read_bytes()
        self.icon.unlink()
        self.reject()
        self.icon.write_bytes(b"invalid")
        self.reject()
        self.icon.write_bytes(icon)

        def unsigned(project, owner, stage, compiler):
            with native.relative_to_fd(stage):
                native.APP.mkdir()
        with patch.object(build, "assemble", unsigned), patch.object(build, "exchange",
                                                                      side_effect=OSError("swap")):
            self.reject()

    def test_worker_start_failure_reaps_child(self):
        started = []
        def fail_second(*args, **kwargs):
            if started:
                raise OSError("injected startup failure")
            child = subprocess.Popen(*args, **kwargs)
            started.append(child)
            return child
        with self.assertRaises(OSError):
            run_workers([sys.executable, "-c", "import time; time.sleep(60)"],
                        self.repo, popen=fail_second)
        self.assertIsNotNone(started[0].returncode)

    def test_publication(self):
        start = ("import os,sys;os.read(int(sys.argv[1]),1);"
                 "sys.path.insert(0,'scripts');import gauge_bundle;gauge_bundle.build()")
        self.assertEqual(run_workers([sys.executable, "-B", "-c", start], self.repo), [0, 0])
        self.assertEqual(os.readlink(self.link), str(self.leaf))
        self.assertEqual(set(p.name for p in self.ns.iterdir()), {"build.lock", self.app.name})
        plist = self.app / "Contents/Info.plist"
        program = self.app / "Contents/MacOS/ai-usage-gauge-app"
        icon = self.app / "Contents/Resources/AppIcon.icns"
        subprocess.run(["plutil", "-lint", plist], check=True)
        meta = plistlib.loads(plist.read_bytes())
        self.assertEqual(meta["CFBundleIdentifier"], "com.tacogips.ai-usage-gauge.odin.dev")
        self.assertEqual(meta["CFBundleIconFile"], icon.name)
        self.assertEqual(meta["CFBundleExecutable"], program.name)
        self.assertIs(meta["LSUIElement"], True)
        self.assertIs(meta["NSHighResolutionCapable"], True)
        self.assertNotIn("CFBundleVersion", meta)
        self.assertNotIn("CFBundleShortVersionString", meta)
        self.assertNotIn(os.fsencode(self.repo), plist.read_bytes())
        self.assertEqual(meta["RavenBundleProvenance"]["CheckoutSHA256"],
                         hashlib.sha256(os.fsencode(self.repo)).hexdigest())
        self.assertEqual(icon.read_bytes(), self.icon.read_bytes())
        self.assertIn(platform.machine(), subprocess.check_output(["file", program], text=True))
        subprocess.run(["codesign", "--verify", "--strict", self.app], check=True)
        self.failures()
        old = self.app.stat().st_ino
        build.build()
        self.assertNotEqual(self.app.stat().st_ino, old)
        original = self.base / "published"
        self.app.rename(original)
        shutil.copytree(original, self.app)
        self.reject()
        del meta["RavenBundleProvenance"]
        plist.write_bytes(plistlib.dumps(meta))
        subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", self.app], check=True)
        self.reject()
        shutil.rmtree(self.app)
        original.rename(self.app)
        for item in (icon, program, plist):
            data = item.read_bytes()
            item.write_bytes(b"corrupt")
            self.reject()
            item.write_bytes(data)

    def test_first_build_failures(self):
        self.failures()
        self.assertFalse(self.app.exists())


if __name__ == "__main__":
    unittest.main()
