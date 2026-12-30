"""The helper's values, and controls that the static check must reject. Compiles nothing.

Expected values come from the rule: unoptimized by default, both modes with
ODIN_CHECK_RELEASE=1, an error for anything else.
"""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.append(str(Path(__file__).resolve().parent))
import check  # noqa: E402


def environment(value):
    env = {k: v for k, v in os.environ.items() if k != "ODIN_CHECK_RELEASE"}
    return env if value is None else {**env, "ODIN_CHECK_RELEASE": value}


class Helper(unittest.TestCase):
    def test_command_line(self):
        def run(value):
            return subprocess.run([sys.executable, "-I", "-B", str(ROOT / check.HELPER), "modes"],
                                  env=environment(value), capture_output=True, text=True)

        for value, line in ((None, "none\n"), ("", "none\n"), ("1", "none speed\n")):
            done = run(value)
            self.assertEqual((done.returncode, done.stdout), (0, line), value)
        for value in ("0", "2", "true", " 1"):
            done = run(value)
            self.assertEqual((done.returncode, done.stdout), (2, ""), value)


class Controls(unittest.TestCase):
    """Each control edits one place in a passing copy and names the rule that must reject it."""

    @classmethod
    def setUpClass(cls):
        temporary = tempfile.TemporaryDirectory(prefix="check-modes-")
        cls.addClassCleanup(temporary.cleanup)
        cls.tree = Path(temporary.name)
        for name in check.files(ROOT):
            if name == "mise.toml" or name.endswith((".py", ".sh")):
                (cls.tree / name).parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / name, cls.tree / name)

    def test_unchanged_copy_passes(self):
        self.assertEqual(check.check(self.tree)[0], [])

    def rejects(self, rule, name, old, new, after=""):
        """Replace the first `old` that follows `after` and require a failure of `rule`."""
        path = self.tree / name
        original = path.read_text()
        start = original.index(after)
        self.assertIn(old, original[start:], (name, old))
        path.write_text(original[:start] + original[start:].replace(old, new, 1))
        try:
            failures, _ = check.check(self.tree)
        finally:
            path.write_text(original)
        self.assertTrue(any(f.startswith(rule + " ") for f in failures), (rule, failures))

    def test_c1_literal_shell_loop(self):
        self.rejects("C1", "mise.toml", "for mode in $modes", "for mode in none speed", '[tasks."verify:menu-usage"]')

    def test_c1_literal_tuple(self):
        self.rejects("C1", "odin/usage_sources/check.py", "check_modes.modes()", '("none", "speed")')

    def test_c1_speed_index(self):
        self.rejects("C1", "odin/dashboard_paint/check.py", "replay_ok = {}\n", 'replay_ok = {}\n    replay_ok["speed"]\n')

    def test_c2_unchecked_assignment(self):
        self.rejects("C2", "mise.toml", " || exit 2", "", '[tasks."verify:codex-quota"]')

    def test_c3_helper_call_removed(self):
        self.rejects("C3", "scripts/migration/verify.py", "check_modes.modes()", '("none",)')

    def test_c4_second_reader(self):
        self.rejects("C4", "scripts/migration/verify.py", "import check_modes",
                     'import check_modes\nimport os\nos.environ.get("ODIN_CHECK_RELEASE")')

    def test_c5_check_left_out_of_test(self):
        self.rejects("C5", "mise.toml", '  "verify:check-modes",\n', "", "[tasks.test]")

    def test_c6_changed_helper(self):
        self.rejects("C6", check.HELPER, "release", "Release")

    def test_c8_gate_left_out(self):
        self.rejects("C8", "odin/tray_host/check.py", "fault_controls.gate(", "skipped_gate(")

    def test_c8_direct_control_switch(self):
        self.rejects("C8", "odin/tray_host/check.py", "if not failures:",
                     "if check_modes.controls() and not failures:")

    def test_c7_empty_scan(self):
        with tempfile.TemporaryDirectory() as temporary:
            (Path(temporary) / "mise.toml").write_text("[tasks.test]\n")
            failures, _ = check.check(Path(temporary))
        self.assertTrue(any(f.startswith("C7 ") for f in failures), failures)


if __name__ == "__main__":
    unittest.main()
