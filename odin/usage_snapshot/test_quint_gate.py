"""Run via mise exec -- python -B odin/usage_snapshot/test_quint_gate.py."""
import contextlib
import io
import unittest
from unittest.mock import patch

import check

CLEAN = "holds safe: veil, 252815 states"
BROKEN = '''[State 0]
st = Rec("next_serial", 0, "pending", 0)
violated safe: simulator, 1 state, seed 42'''


class GateTests(unittest.TestCase):
    def test_witness(self):
        self.assertTrue(check.initial_counterexample(BROKEN))
        for bad in ("raven: no verdict: translation failed", "syntax error", "violated safe",
                    BROKEN.replace("safe", "other"), BROKEN + "\n" + CLEAN,
                    BROKEN.replace("[State 0]", "[State 1]"),
                    BROKEN.replace('"next_serial", 0', '"next_serial", 1')):
            with self.subTest(output=bad):
                self.assertFalse(check.initial_counterexample(bad))

    def test_baseline_required(self):
        # Exercise the normal driver through the Quint gate with controlled
        # subprocess results, stopping before replay or native consumers.
        class Stop(Exception):
            pass

        for rc, output in ((1, BROKEN), (0, "tool started"), (0, CLEAN)):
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
                    return True, "tool returned no witness"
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
                self.assertTrue(any(f.startswith(("quint-verify", "quint-refute")) for f in failures))


if __name__ == "__main__":
    unittest.main()
