"""Check resident verification through a relocated Raven output directory."""
from pathlib import Path

import sys
import os
import runpy
import subprocess
import tempfile
import unittest
from unittest.mock import Mock


sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import raven_paths


RAVEN = raven_paths.RAVEN


class ResidentMirror(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        subprocess.run([RAVEN, "home", "--create", "--project", "."], check=True)

    def test_api_closure_allows_only_approved_test_imports(self):
        gate = runpy.run_path("odin/resident_app/check.py")
        required = gate["APP_DIRS"] | gate["TRANSITIVE_DIRS"] | {"odin/resident_app/api_test"}
        test_dirs = ("vendor/gekko/vendor/raven/quint-odin", "vendor/gekko/window/fixture",
                     "vendor/gekko/window/fixture/policy", "odin/dashboard_scene/replay/decode",
                     "vendor/gekko/paths", "vendor/gekko/ime")
        self.assertEqual(gate["DEP_TEST_ONLY_DIRS"], set(test_dirs))
        for mode, _ in gate["MODES"]:
            result = Mock()
            gate["check_closure"](result, f"api_test-{mode}", required | set(test_dirs), required,
                                  exact=False, extra_ok=gate["DEP_TEST_ONLY_DIRS"])
            result.problem.assert_not_called()
        for directory in test_dirs:
            with self.subTest(directory=directory):
                for mode, _ in gate["MODES"]:
                    result = Mock()
                    gate["check_closure"](result, f"api_test-{mode}", required | {directory}, required,
                                          exact=False, extra_ok=gate["DEP_TEST_ONLY_DIRS"])
                    result.problem.assert_not_called()
                for label in ("policy", "resident_app", "consumer"):
                    result = Mock()
                    gate["check_closure"](result, label, {directory}, set(), exact=False, extra_ok={directory})
                    self.assertTrue(any("production closure includes" in call.args[0]
                                        for call in result.problem.call_args_list))
        for directory in ("vendor/gekko/window/optional", "vendor/gekko/window/fixture/invented",
                          "vendor/raven/quint-odin", "odin/dashboard_scene/replay/decode/invented",
                          "vendor/gekko/paths/invented", "vendor/gekko/ime/invented"):
            for mode, _ in gate["MODES"]:
                result = Mock()
                gate["check_closure"](result, f"api_test-{mode}", required | {directory}, required,
                                      exact=False, extra_ok=gate["DEP_TEST_ONLY_DIRS"])
                self.assertIn("unexpected directories", result.problem.call_args.args[0])

    def test_replay_state_shares_decode_quint_odin_package(self):
        # Two quint_odin copies in one build give "Duplicate declaration of package".
        import re
        imports = {}
        for name in ("decode/decode.odin", "state/main.odin"):
            text = Path("odin/dashboard_scene/replay", name).read_text()
            found = re.findall(r'(?m)^import\s+qo\s+"([^"]+)"', text)
            self.assertEqual(len(found), 1, name)
            imports[name] = found[0]
        self.assertEqual(len(set(imports.values())), 1, imports)
        self.assertTrue(next(iter(imports.values())).endswith("vendor/gekko/vendor/raven/quint-odin"))

    def test_real_api_test_shapes_pass_and_production_rejects_all_six(self):
        gate = runpy.run_path("odin/resident_app/check.py")
        required = gate["APP_DIRS"] | gate["TRANSITIVE_DIRS"] | {"odin/resident_app/api_test"}
        test_dirs = sorted(gate["DEP_TEST_ONLY_DIRS"])
        self.assertEqual(len(test_dirs), 6)
        for mode, _ in gate["MODES"]:
            result = Mock()
            gate["check_closure"](result, f"api_test-{mode}", required | set(test_dirs), required,
                                  exact=False, extra_ok=gate["DEP_TEST_ONLY_DIRS"])
            result.problem.assert_not_called()
            # A missing mandatory directory still fails next to the test-only ones.
            result = Mock()
            gate["check_closure"](result, f"api_test-{mode}", set(test_dirs), required,
                                  exact=False, extra_ok=gate["DEP_TEST_ONLY_DIRS"])
            self.assertIn("missing directories", result.problem.call_args_list[0].args[0])
        for directory in test_dirs:
            for label in ("policy", "resident_app", "consumer"):
                with self.subTest(directory=directory, label=label):
                    result = Mock()
                    gate["check_closure"](result, label, required | {directory}, required,
                                          exact=False, extra_ok={directory})
                    self.assertTrue(any("production closure includes" in call.args[0]
                                        for call in result.problem.call_args_list))
                    if label != "policy":
                        self.assertIn(directory, gate["NEG_FORBID"][label])

    def test_compiled_panel_dependency(self):
        gate = runpy.run_path("odin/resident_app/check.py")
        required = gate["APP_DIRS"] | gate["TRANSITIVE_DIRS"]
        panel = "odin/dashboard_scene/panel_order"
        nodes = "vendor/gekko/accessibility/nodes"
        press = "vendor/gekko/accessibility/press"
        with tempfile.TemporaryDirectory(dir=raven_paths.output_dir()) as tmp:
            report = Path(tmp) / "resident.json"
            subprocess.run([
                "odin", "build", "odin/resident_app", "-o:none", gate["COLLECTION"], gate["ATTRS"],
                "-build-mode:obj", "-no-entry-point", f"-out:{tmp}/entry.o",
                "-export-dependencies:json", f"-export-dependencies-file:{report}",
            ], check=True)
            actual = gate["deps_set"](report)
            self.assertIn(panel, actual)
            self.assertIn(nodes, actual)
            self.assertIn(press, actual)
            for got, expected in ((actual, None), (actual - {panel}, "missing directories"),
                                  (actual - {press}, "missing directories"),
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
        with tempfile.TemporaryDirectory(dir=raven_paths.output_dir()) as tmp:
            run = Mock(R=Path(tmp))
            root = gate["mirror"](run, "closure")
            run.problem.assert_not_called()
            self.assertTrue((root / "odin/dashboard_scene/example/main.odin").is_file())
            build_root = Path(tmp) / "non-default-build-root"
            env = dict(os.environ, RAVEN_BUILD_ROOT=str(build_root))
            project = ["--project", str(root)]
            expected = Path(subprocess.check_output([RAVEN, "builds", "path", *project],
                                                    cwd=root, env=env, text=True).strip())
            home = subprocess.check_output([RAVEN, "home", "--create", *project],
                                           cwd=root, env=env, text=True)
            self.assertEqual(Path(home.strip()), expected)
            self.assertFalse((root / ".raven").exists())

            def launch(_name, argv, *, cwd, env):
                self.assertEqual(env.get("RAVEN_BUILD_ROOT"), str(build_root))
                child_env = dict(os.environ, **env)
                subprocess.run(argv, cwd=cwd, env=child_env, check=True)
                return True, ""

            run.stage = Mock(side_effect=launch)
            gate["ui_boundary"](run, root, str(build_root))
            run.stage.assert_called_once()
            self.assertFalse((root / ".raven").exists())
            pkg = gate["PKG"]
            args = gate["dependency_command"](pkg, gate["NEG_FORBID"]["resident_app"])
            gate["dependency_stage"](run, "resident_app", pkg, gate["NEG_FORBID"]["resident_app"], root, str(build_root))
            self.assertEqual(run.stage.call_count, 2)
            source = root / pkg / "forbidden_replay_probe.odin"
            self.assertFalse(source.exists())
            subprocess.run(args, cwd=root, env=env, check=True)
            for path in ("quint-odin", "vendor/raven/quint-odin"):
                with self.subTest(path=path):
                    source.write_text(f'package resident_app\nimport q "../../{path}"\nReplay_Probe :: q.Trace\n')
                    try:
                        result = subprocess.run(args, cwd=root, env=env, text=True, capture_output=True)
                        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                        library = (root / path).resolve().relative_to(root)
                        self.assertIn(f"forbidden {library}", result.stdout.splitlines(), result.stdout + result.stderr)
                    finally:
                        source.unlink()
                    subprocess.run(args, cwd=root, env=env, check=True)

    def test_relocated_output_and_escaping_link(self):
        mirror = runpy.run_path("odin/resident_app/check.py")["mirror"]
        with tempfile.TemporaryDirectory(dir=raven_paths.output_dir()) as d:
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
