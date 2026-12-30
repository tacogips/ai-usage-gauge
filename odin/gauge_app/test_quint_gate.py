"""Regression cases for the bounded coordinator gate, run from the repo root."""
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import check


class Gate(unittest.TestCase):
    clean = "holds boundedSafe: veil, 520234 states\n"
    witness = ('[State 0]\ndepth = 0\nst = Rec("accepted_data", 0)\n'
               'violated boundedSafe: simulator, 1 state, seed 42\n')

    def exercise(self, baseline, mutant, expected, count):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with patch.object(check, "FAILURES", []), patch.object(
                check, "run_stage", side_effect=[baseline, mutant]
            ) as run:
                self.assertEqual(check.verify_model(root, "raven"), expected)
                self.assertEqual(run.call_count, count)
                self.assertEqual(bool(check.FAILURES), not expected)
                if count == 2:
                    first, second = run.call_args_list
                    actions = ["--main", "bounded", "--init", "boundedInit", "--step", "boundedStep"]
                    self.assertEqual(first.args[2], ["raven", "quint", "verify", "bounded.qnt",
                                                     *actions, "--invariant", "boundedSafe"])
                    self.assertEqual(second.args[2], ["raven", "quint", "refute", "bounded.qnt",
                                                      "boundedSafe", *actions])
                    self.assertEqual(first.kwargs["expect_code"], 0)
                    self.assertEqual(second.kwargs["expect_code"], 0)
                    a, b = (call.kwargs["cwd"] for call in (first, second))
                    self.assertNotEqual(a, b)
                    self.assertEqual((a / "bounded.qnt").read_bytes(), (b / "bounded.qnt").read_bytes())
                    self.assertEqual((a / "model.qnt").read_text().replace(
                        "st.accepted_data >= 0", "st.accepted_data < 0", 1), (b / "model.qnt").read_text())

    def test_baseline_failure_stops_mutation(self):
        for result in [(False, "Failed to bind"), (True, ""), (True, self.clean + self.witness)]:
            self.exercise(result, (True, self.witness), False, 1)

    def test_only_initial_counterexample_counts(self):
        for text in ["Failed to bind", "parse error", self.witness + self.clean,
                     self.witness.replace("depth = 0", "depth = 1"),
                     self.witness.replace('"accepted_data", 0', '"accepted_data", 1'),
                     self.witness + self.witness, self.witness.replace("boundedSafe:", "other:"),
                     self.witness.replace("State 0", "State 1")]:
            self.exercise((True, self.clean), (True, text), False, 2)
        self.exercise((True, self.clean), (False, self.witness), False, 2)
        self.exercise((True, self.clean), (True, self.witness), True, 2)


if __name__ == "__main__":
    unittest.main()
