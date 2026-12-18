"""Run from the repository root via mise exec -- python -B odin/usage_snapshot/test_tlc_gate.py."""
import contextlib
import io
import unittest
from unittest.mock import patch

import check

CLEAN = "[ok] No violation found"
BROKEN = """Error: Invariant q_inv is violated by the initial state:
st = [next_serial |-> 0, pending |-> 0]
[violation] Found an issue"""


class GateTests(unittest.TestCase):
    def test_witness(self):
        self.assertTrue(check.initial_counterexample(BROKEN))
        for bad in ("Failed to bind", "syntax error", "[violation]",
                    BROKEN.replace("q_inv", "other"), BROKEN + CLEAN,
                    BROKEN.replace("|-> 0,", "|-> 1,")):
            with self.subTest(output=bad):
                self.assertFalse(check.initial_counterexample(bad))

    def test_baseline_required(self):
        # Exercise the normal driver through the TLC gate with controlled
        # subprocess results, stopping before replay or native consumers.
        class Stop(Exception):
            pass

        for rc, output in ((1, BROKEN), (0, "tool started"), (0, CLEAN)):
            calls = []

            def fake_run(name, *args, **kwargs):
                if name == "build-replay":
                    raise Stop
                if name == "quint-tlc":
                    if rc:
                        check.FAILURES.append(name)
                    return rc == 0, output
                if name == "quint-tlc-bad":
                    calls.append(name)
                    return True, "JVM failed to start"
                return False, ""

            with self.subTest(rc=rc, output=output), \
                    patch.object(check, "FAILURES", []) as failures, \
                    patch.object(check, "run", fake_run), \
                    patch.object(check, "raven_bin", return_value="raven"), \
                    patch.object(check.shutil, "which", side_effect=str), \
                    check.tempfile.TemporaryDirectory(dir=check.SCRATCH) as work, \
                    patch.object(check, "SCRATCH", check.Path(work)), \
                    contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaises(Stop):
                    check.main()
                self.assertEqual(len(calls), int(output == CLEAN))
                self.assertTrue(any(f.startswith("quint-tlc") for f in failures))


if __name__ == "__main__":
    unittest.main()
