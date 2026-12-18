"""Exercise CLI and workflow exit semantics without touching live evidence."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


class Verdict(unittest.TestCase):
    def test_verifier(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            driver = root / "scripts/migration/verify.py"
            driver.parent.mkdir(parents=True)
            shutil.copyfile(Path(__file__).with_name("verify.py"), driver)
            (root / ".raven").mkdir()
            mise = root / "mise"
            mise.write_text('#!/bin/sh\necho call >> calls\n[ "$*" != "$FAIL" ]\n')
            mise.chmod(0o700)

            def execute(strict, fail, passed, calls, pkg="usage_sources"):
                workflow = root / f".raven/gauge-{pkg}-check.log"
                workflow.write_text("reviewed")
                before = set(workflow.parent.glob("*/check.log"))
                counter = root / "calls"
                counter.write_text("")
                cmd = [sys.executable, "-B", str(driver), pkg]
                if strict:
                    cmd.append("--strict")
                result = subprocess.run(cmd, env={"PATH": d, "FAIL": fail},
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, int(strict and not passed), result.stderr)
                self.assertEqual(json.loads(result.stdout), {"passed": passed})
                self.assertEqual(len(counter.read_text().splitlines()), calls)

                created = set(workflow.parent.glob("*/check.log")) - before
                if strict:
                    self.assertEqual(workflow.read_text(), "reviewed")
                    self.assertEqual(len(created), 1)
                    log = created.pop()
                    self.assertIn(str(log.relative_to(root)), result.stderr)
                else:
                    self.assertFalse(created)
                    log = workflow
                self.assertTrue(log.read_text().endswith(f"exit {int(not passed)}\n"))
                return log.read_text()

            for strict in (True, False):
                report = execute(strict, "", True, 13, "usage_storage")
                for mode in ("none", "speed"):
                    for action in ("build", "test"):
                        self.assertIn(f"['odin', '{action}', 'odin/gauge_app/app', '-o:{mode}'", report)
                execute(strict, "", True, 9)
                execute(strict, "exec -- .raven/raven lean prove odin/usage_sources/proofs/Verified.lean", False, 1)
                execute(strict, "exec -- python -B odin/usage_sources/check.py", False, 7)


if __name__ == "__main__":
    unittest.main()
