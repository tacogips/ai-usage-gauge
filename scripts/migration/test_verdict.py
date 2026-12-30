"""Exercise CLI and workflow exit semantics without touching live evidence."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402


class Verdict(unittest.TestCase):
    def test_verifier(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            driver = root / "scripts/migration/verify.py"
            driver.parent.mkdir(parents=True)
            shutil.copyfile(Path(__file__).with_name("verify.py"), driver)
            helper = root / "scripts/check_modes.py"
            shutil.copyfile(check_modes.__file__, helper)
            shutil.copyfile(check_modes.__file__.replace("check_modes", "raven_paths"), root / "scripts/raven_paths.py")
            output = root / "Raven output"
            output.mkdir()
            raven = root / "bin/raven"
            raven.parent.mkdir()
            raven.write_text(f"#!/bin/sh\n[ \"$1 $2\" = 'home --create' ] && echo '{output}'\n")
            raven.chmod(0o700)
            mise = root / "mise"
            mise.write_text('#!/bin/sh\necho call >> calls\n[ "$*" != "$FAIL" ]\n')
            mise.chmod(0o700)

            def execute(strict, fail, passed, calls, setting):
                workflow = output / "gauge-usage_sources-check.log"
                workflow.write_text("reviewed")
                before = set(workflow.parent.glob("*/check.log"))
                counter = root / "calls"
                counter.write_text("")
                cmd = [sys.executable, "-B", str(driver), "usage_sources"]
                if strict:
                    cmd.append("--strict")
                result = subprocess.run(cmd, env={"PATH": d, "FAIL": fail, check_modes.VARIABLE: setting},
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, int(strict and not passed), result.stderr)
                self.assertEqual(json.loads(result.stdout), {"passed": passed})
                self.assertEqual(len(counter.read_text().splitlines()), calls)

                created = set(workflow.parent.glob("*/check.log")) - before
                if strict:
                    self.assertEqual(workflow.read_text(), "reviewed")
                    self.assertEqual(len(created), 1)
                    log = created.pop()
                    self.assertIn(str(log), result.stderr)
                else:
                    self.assertFalse(created)
                    log = workflow
                self.assertTrue(log.read_text().endswith(f"exit {int(not passed)}\n"))

            # (setting, calls on success, calls when check.py fails): the release check adds one test build.
            for setting, every, checked in (("", 4, 3), ("1", 5, 4)):
                for strict in (True, False):
                    execute(strict, "", True, every, setting)
                    execute(strict, "exec -- bin/raven quint test odin/usage_sources/model.qnt safe 1000 60 12345",
                            False, checked - 1, setting)
                    execute(strict, "exec -- python -B odin/usage_sources/check.py", False, checked, setting)

            counter = root / "calls"
            counter.write_text("")
            result = subprocess.run([sys.executable, "-B", str(driver), "usage_sources"],
                                    env={"PATH": d, "FAIL": "", check_modes.VARIABLE: "yes"},
                                    capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(counter.read_text(), "")


if __name__ == "__main__":
    unittest.main()
