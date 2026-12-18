from pathlib import Path
import unittest
from unittest.mock import patch

import check


CLEAN = """Model checking completed. No error has been found.
6921 states generated, 173 distinct states found, 0 states left on queue.
The depth of the complete state graph search is 5.
[ok] No violation found (3358ms).
"""
BAD = """Error: Invariant q_inv is violated by the initial state:
st = [ last |-> "Invalid", prior |-> "Invalid", op |-> "Init",
 sample |-> "Invalid", page |-> "Dashboard", accepted |-> FALSE,
 alpha |-> 0, fault |-> FALSE, open |-> TRUE, wasOpen |-> TRUE ]
[violation] Found an issue (4817ms).
error: found a counterexample
"""


class Evidence(unittest.TestCase):
    def test_truncated_or_contradictory(self):
        self.assertEqual(check.tlc_summary(CLEAN), (6921, 173, 5))
        for text in ("", CLEAN + BAD, CLEAN + CLEAN, CLEAN.replace("0 states left", "2 states left"),
                     CLEAN.replace("is 5", "is 0"), CLEAN.replace("173 distinct", "9999 distinct")):
            self.assertIsNone(check.tlc_summary(text))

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
        for text in ("", BAD + CLEAN, BAD + BAD, "Failed to bind", BAD.replace("alpha |-> 0", "alpha |-> 82"),
                     BAD.replace("Init", "Step"), BAD.replace("q_inv", "other")):
            self.assertFalse(check.initial_violation(text))

    def test_baseline_failure_stops_control(self):
        for result in [(True, ""), (False, CLEAN), (True, CLEAN + BAD)]:
            with patch.object(check, "FAILURES", []) as failures, patch.object(check, "stage", return_value=result) as stage, \
                 patch.object(Path, "mkdir"), patch.object(Path, "write_text"):
                check.verify_tlc(Path("unused"), Path("unused"))
                self.assertEqual(stage.call_count, 1)
                if result[0]:
                    self.assertEqual(failures, ["quint-tlc-incomplete"])


if __name__ == "__main__":
    unittest.main()
