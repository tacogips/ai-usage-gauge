from pathlib import Path
import unittest

from odin.dashboard_paint.check import lean_failure_matches


class DashboardProofFailure(unittest.TestCase):
    source = Path("odin/dashboard_paint/proofs/Verified.lean")

    def diagnostic(self, theorem, message):
        lines = self.source.read_text(encoding="utf-8").splitlines()
        line = next(i for i, text in enumerate(lines, 1) if text.startswith(f"theorem {theorem} "))
        return f"{self.source.resolve()}:{line}:1: error: {message}\n"

    def test_requires_both_ordered_admission_failures(self):
        expected = {"ff_fail": "unsolved goals", "ff_bounds": "omega could not prove the goal:"}
        first, second = [self.diagnostic(name, msg) for name, msg in expected.items()]
        self.assertTrue(lean_failure_matches(self.source, first + second, expected))
        for partial in ("", first, second, first + first):
            with self.subTest(output=partial):
                self.assertFalse(lean_failure_matches(self.source, partial, expected))

    def test_rejects_unrelated_failures(self):
        message = "omega could not prove the goal:"
        expected = {"view_products": message}
        actual = self.diagnostic("view_products", message)
        self.assertTrue(lean_failure_matches(self.source, actual, expected))
        for wrong in (self.diagnostic("metrics_exact", message),
                      self.diagnostic("view_products", "unknown identifier"),
                      actual.replace("Verified.lean", "Other.lean"),
                      actual + "error: failed to import\n",
                      actual + self.diagnostic("ff_bounds", message)):
            with self.subTest(output=wrong):
                self.assertFalse(lean_failure_matches(self.source, wrong, expected))


if __name__ == "__main__":
    unittest.main()
