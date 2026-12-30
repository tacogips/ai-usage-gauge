"""Run from the repository root via mise exec -- python -B odin/usage_snapshot/test_tlc_gate.py."""
import contextlib
import io
import tempfile
import unittest
from unittest.mock import patch

import check

CLEAN = "holds safe: veil, 252815 states\n"
BROKEN = ('[State 0]\nst = Rec("next_serial", 0)\n'
          'violated safe: simulator, 1 state, seed 42\n')


class GateTests(unittest.TestCase):
    def test_witness(self):
        for text in (BROKEN, "Failed to bind", "syntax error", "[violation]",
                     BROKEN.replace("safe:", "other:"), BROKEN + CLEAN, BROKEN + BROKEN,
                     BROKEN.replace("State 0", "State 1"), BROKEN.replace(", 0", ", 1")):
            with self.subTest(output=text):
                self.assertEqual(check.raven_verdict.violates_initial(
                    text, "safe", '"next_serial", 0'), text == BROKEN)

    def test_baseline_required(self):
        # Exercise the normal driver through the Raven gate with controlled
        # subprocess results, stopping before replay or native consumers.
        class Stop(Exception):
            pass

        for rc, output in ((1, BROKEN), (3, CLEAN), (0, "tool started"), (0, CLEAN)):
            calls = []

            def fake_run(name, *args, **kwargs):
                if name == "build-replay":
                    raise Stop
                if name == "quint-verify":
                    if rc:
                        check.FAILURES.append(name)
                    return rc == 0, output
                if name == "quint-refute":
                    calls.append(name)
                    return False, BROKEN
                return False, ""

            with self.subTest(rc=rc, output=output), \
                    patch.object(check, "FAILURES", []) as failures, \
                    patch.object(check, "run", fake_run), \
                    patch.object(check, "raven_bin", return_value="raven"), \
                    patch.object(check.shutil, "which", side_effect=str), \
                    tempfile.TemporaryDirectory(dir=check.SCRATCH) as work, \
                    patch.object(check, "SCRATCH", check.Path(work)), \
                    contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaises(Stop):
                    check.main()
                self.assertEqual(len(calls), int(rc == 0 and output == CLEAN))
                self.assertTrue(any(f.startswith(("quint-verify", "quint-refute")) for f in failures))


if __name__ == "__main__":
    unittest.main()
