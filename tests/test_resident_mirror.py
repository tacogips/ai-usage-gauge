"""Check resident verification through a relocated Raven output directory."""
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock


class ResidentMirror(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        subprocess.run([sys.executable, "-B", "cli/build_paths.py"], check=True)

    def test_compiled_panel_dependency(self):
        gate = runpy.run_path("odin/resident_app/check.py")
        required = gate["APP_DIRS"] | gate["TRANSITIVE_DIRS"]
        panel = "odin/dashboard_scene/panel_order"
        with tempfile.TemporaryDirectory(dir=Path(".raven").resolve()) as tmp:
            report = Path(tmp) / "resident.json"
            subprocess.run([
                "odin", "build", "odin/resident_app", gate["COLLECTION"], gate["ATTRS"],
                "-build-mode:obj", "-no-entry-point", f"-out:{tmp}/entry.o",
                "-export-dependencies:json", f"-export-dependencies-file:{report}",
            ], check=True)
            actual = gate["deps_set"](report)
            self.assertIn(panel, actual)
            for got, expected in ((actual, None), (actual - {panel}, "missing directories"),
                                  (actual | {panel + "/replay"}, "unexpected directories")):
                result = Mock()
                gate["check_closure"](result, "resident_app", got, required, exact=False)
                if expected is None:
                    result.problem.assert_not_called()
                else:
                    result.problem.assert_called_once()
                    self.assertIn(expected, result.problem.call_args.args[0])

    def test_mirror_rejects_both_replay_libraries(self):
        gate = runpy.run_path("odin/resident_app/check.py")
        with tempfile.TemporaryDirectory(dir=Path(".raven").resolve()) as tmp:
            run = Mock(R=Path(tmp))
            root = gate["mirror"](run, "closure")
            run.problem.assert_not_called()
            self.assertTrue((root / "odin/dashboard_scene/example/main.odin").is_file())
            subprocess.run([sys.executable, "-B", "tests/ui_boundary.py"], cwd=root, check=True)
            pkg = gate["PKG"]
            args = gate["dependency_command"](pkg, gate["NEG_FORBID"]["resident_app"])
            source = root / pkg / "forbidden_replay_probe.odin"
            self.assertFalse(source.exists())
            subprocess.run(args, cwd=root, check=True)
            for path in ("quint-odin", "vendor/raven/quint-odin"):
                with self.subTest(path=path):
                    source.write_text(f'package resident_app\nimport q "../../{path}"\nReplay_Probe :: q.Trace\n')
                    try:
                        result = subprocess.run(args, cwd=root, text=True, capture_output=True)
                        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                        self.assertIn("forbidden " + path, result.stdout.splitlines(), result.stdout + result.stderr)
                    finally:
                        source.unlink()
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
