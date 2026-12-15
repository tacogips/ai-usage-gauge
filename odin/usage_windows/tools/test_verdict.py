"""Regression for false positives when both versions of a Lean proof fail."""

import contextlib
import io
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import verify


class MutationVerdict(unittest.TestCase):
    def test_only_target_failure_after_clean_success_counts(self):
        verify.SCRATCH.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=verify.SCRATCH) as tmp:
            root = Path(tmp)
            source = root / "Checked.lean"
            source.write_text("theorem in_half_open_spec : True := by\n  omega\n"
                              "theorem another : True := by\n  omega\n", encoding="utf-8")
            hit = f"{source}:2:2: error: omega could not prove the goal:\n"
            other = hit.replace(":2:2:", ":4:2:")
            cases = [
                (True, 1, hit, True),
                (False, 1, hit, False),
                (None, 1, hit, False),
                (True, 0, "", False),
                (True, 127, "cannot start", False),
                (True, -9, hit, False),
                (True, 1, other, False),
                (True, 1, hit + other, False),
                (True, 1, hit + other.replace("Checked", "Unrelated"), False),
                (True, 1, hit + other.replace("error:", "error(lean.unknownIdentifier):"), False),
                (True, 1, hit.replace("omega could not prove the goal", "unknown identifier"), False),
                (True, 1, hit.replace("Checked", "Unrelated"), False),
            ]
            for clean, status, output, expected in cases:
                with self.subTest(clean=clean, status=status, output=output), \
                        patch.object(verify, "SCRATCH", root), contextlib.redirect_stdout(io.StringIO()):
                    harness = verify.Harness()
                    if clean is not None:
                        harness.results.append({"stage": "lean-correspondence", "ok": clean})
                    result = subprocess.CompletedProcess([], status, stdout=output)
                    with patch.object(subprocess, "run", return_value=result):
                        ok, _ = harness.run("mutant-lean", ["raven", "lean", "prove", str(source)],
                                            expect_fail=True)
                    self.assertEqual(ok, expected)
                    self.assertEqual(harness.results[-1]["ok"], expected)


if __name__ == "__main__":
    unittest.main()
