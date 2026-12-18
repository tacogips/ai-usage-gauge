"""Check resident verification through a relocated Raven output directory."""
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock


class ResidentMirror(unittest.TestCase):
    def test_mirror_rejects_both_replay_libraries(self):
        gate = runpy.run_path("odin/resident_app/check.py")
        with tempfile.TemporaryDirectory(dir=Path(".raven").resolve()) as tmp:
            run = Mock(R=Path(tmp))
            root = gate["mirror"](run, "closure")
            run.problem.assert_not_called()
            subprocess.run([sys.executable, "-B", "tests/ui_boundary.py"], cwd=root, check=True)
            probe = root / "probe"
            probe.mkdir()
            source = probe / "probe.odin"
            args = [sys.executable, "-B", ".agents/skills/odin-package-design/scripts/deps.py", "probe"]
            for path in gate["NEG_FORBID"]["resident_app"]:
                args.extend(["--forbid", path])
            clean = "package probe\nValue :: int\n"
            source.write_text(clean)
            subprocess.run(args, cwd=root, check=True)
            for path in ("quint-odin", "vendor/raven/quint-odin"):
                with self.subTest(path=path):
                    source.write_text(f'package probe\nimport q "../{path}"\nValue :: q.Trace\n')
                    result = subprocess.run(args, cwd=root, text=True, capture_output=True)
                    self.assertEqual(result.returncode, 1, result.stderr)
                    self.assertIn("forbidden " + path, result.stdout.splitlines(), result.stderr)
            source.write_text(clean)
            subprocess.run(args, cwd=root, check=True)

    def test_relocated_output_and_escaping_link(self):
        mirror = runpy.run_path("odin/resident_app/check.py")["mirror"]
        with tempfile.TemporaryDirectory(dir=Path(".raven").resolve()) as d:
            root = Path(d)
            output = root / "build output"
            output.mkdir()
            alias = root / ".raven"
            alias.symlink_to(output, target_is_directory=True)
            for name in ("odin/resident_app/check.py", "odin/resident_app/policy/transition.odin",
                         "scripts/odin-build.py", "bin/raven"):
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("fixture")
            (root / "bin/raven-ir").symlink_to("raven")
            (root / "bin/raven-lean").symlink_to("raven-ir")
            run = Mock(R=alias)
            mirror.__globals__["ROOT"] = root
            mirror(run, "valid")
            run.problem.assert_not_called()
            (root / "bin/escape").symlink_to(root / "bin/raven")
            (root / "bin/indirect").symlink_to("escape")
            mirror(run, "invalid")
            self.assertEqual(run.problem.call_count, 2)
            for call in run.problem.call_args_list:
                self.assertIn("mirror contains escaping link", call.args[0])


if __name__ == "__main__":
    unittest.main()
