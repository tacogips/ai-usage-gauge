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
        self.assertEqual(check.verified_states(CLEAN), 177)
        for text in ("", CLEAN + BAD, CLEAN + CLEAN, CLEAN.replace("177", "0"),
                     "holds safe: veil, 1 state\n", CLEAN.replace("safe", "other"),
                     CLEAN + "raven: no verdict: failed"):
            self.assertIsNone(check.verified_states(text))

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
        self.assertTrue(check.initial_violation(BAD))
        for text in ("", BAD + CLEAN, BAD + BAD, "Failed to bind", BAD.replace('"alpha", 0', '"alpha", 44'),
                     BAD.replace("Init", "Step"), BAD.replace("safe", "other")):
            self.assertFalse(check.initial_violation(text))

    def test_baseline_failure_stops_control(self):
        for result in [(True, ""), (False, CLEAN), (True, CLEAN + BAD)]:
            with patch.object(check, "FAILURES", []) as failures, patch.object(check, "stage", return_value=result) as stage, \
                 patch.object(Path, "mkdir"), patch.object(Path, "write_text"):
                check.verify_model(Path("unused"), Path("unused"))
                self.assertEqual(stage.call_count, 1)
                if result[0]:
                    self.assertEqual(failures, ["quint-verify-incomplete"])


if __name__ == "__main__":
    unittest.main()
