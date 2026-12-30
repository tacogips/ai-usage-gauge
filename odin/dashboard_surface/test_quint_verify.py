from pathlib import Path
import unittest
from unittest.mock import patch

import check


CLEAN = "holds safe: veil, 177 states\n"
BAD = (
    '[State 0]\n'
    'st = Rec("last", "Invalid", "prior", "Invalid", "op", "Init", '
    '"sample", "Invalid", "page", "Dashboard", "accepted", false, '
    '"alpha", 0, "fault", false, "open", true, "wasOpen", true)\n'
    'violated safe: simulator, 1 state, seed 42\n'
)


class Evidence(unittest.TestCase):
    def test_truncated_or_contradictory(self):
        self.assertTrue(check.raven_verdict.holds(CLEAN, "safe"))
        for text in ("", CLEAN + BAD, CLEAN + CLEAN, CLEAN.replace("177", "0"),
                     CLEAN.replace("states", "pending"), CLEAN.replace("veil", "tlc"),
                     CLEAN + "raven: no verdict: failed", "[State 0]\n" + CLEAN,
                     CLEAN + "unexpected trailing output\n"):
            self.assertFalse(check.raven_verdict.holds(text, "safe"))

    def test_mutant_must_fail_for_expected_reason(self):
        for name, (_, _, test, _) in check.MUTANT_TESTS.items():
            message = check.MUTANT_FAILURE[name]
            passed = "Finished 1 test in 20ms. The test was successful."
            killed = (f"[ERROR] --- [assertion] {message}\n"
                      f"Finished 1 test in 20ms. The test failed.\n - {test} \t{message}\n")
            self.assertTrue(check.targeted_result(name, passed, False))
            self.assertTrue(check.targeted_result(name, killed, True))
            for invalid in (killed, "[ERROR] wrong test\n" + passed, passed.replace("1 test", "0 tests")):
                self.assertFalse(check.targeted_result(name, invalid, False))
            for invalid in ("", "compile failed", passed, killed + passed, killed + "panic:",
                            killed.replace(test, "unrelated"), killed.replace(message, "unrelated")):
                self.assertFalse(check.targeted_result(name, invalid, True))

    def test_initial_witness_only(self):
        for text in (BAD, BAD.replace('"op", "Init"', '"op", "Step"'),
                     BAD.replace('"sample", "Invalid", ', ''), "", BAD + CLEAN, BAD + BAD, "Failed to bind",
                     BAD.replace('"alpha", 0', '"alpha", 44'),
                     BAD.replace("State 0", "State 1"), BAD.replace("safe:", "other:"),
                     BAD.replace("1 state", "2 states")):
            with self.subTest(text=text):
                with patch.object(check, "FAILURES", []) as failures, \
                        patch.object(check, "stage", side_effect=[(True, CLEAN), (True, text)]), \
                        patch.object(Path, "mkdir"), patch.object(Path, "write_text"):
                    check.verify_model(Path("unused"), Path("unused"))
                    self.assertEqual(failures, [] if text == BAD else ["quint-refute-wrong-counterexample"])

    def test_baseline_failure_stops_control(self):
        for result in [(True, ""), (False, CLEAN), (True, CLEAN + BAD)]:
            with patch.object(check, "FAILURES", []) as failures, patch.object(check, "stage", return_value=result) as stage, \
                 patch.object(Path, "mkdir"), patch.object(Path, "write_text"):
                check.verify_model(Path("unused"), Path("unused"))
                self.assertEqual(stage.call_count, 1)
                if result[0]:
                    self.assertEqual(failures, ["quint-verify-incomplete"])

    def test_no_verdict_cannot_kill_mutant(self):
        with patch.object(check, "stage", side_effect=[(True, CLEAN), (False, BAD)]) as stage, \
             patch.object(Path, "mkdir"), patch.object(Path, "write_text"):
            check.verify_model(Path("unused"), Path("unused"))
        self.assertEqual(stage.call_count, 2)
        self.assertEqual(stage.call_args.args[2][2], "refute")
        self.assertEqual(stage.call_args.kwargs.get("expect", 0), 0)


if __name__ == "__main__":
    unittest.main()
