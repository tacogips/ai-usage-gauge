"""Regression for false positives when both versions of a Lean proof fail."""

import contextlib
import io
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import bench
import verify


class MutationVerdict(unittest.TestCase):
    def test_real_raven_rejects_two_broken_proofs(self):
        """Exercise the actual CLI, its exit codes and Lean's diagnostic format."""
        with tempfile.TemporaryDirectory(dir=verify.raven_paths.output_dir()) as tmp, \
                contextlib.redirect_stdout(io.StringIO()):
            root = Path(tmp)
            clean, mutant = root / "Original.lean", root / "Mutant.lean"
            proof = ("theorem in_half_open_spec (x stop : Nat) : "
                     "x < stop ↔ x < stop := by\n  omega\n")
            clean.write_text(proof, encoding="utf-8")
            mutant.write_text(proof.replace("x < stop", "x ≤ stop", 1), encoding="utf-8")

            def prove(harness, source):
                bad = source == mutant
                ok, output = harness.run("mutant-lean" if bad else "lean-correspondence",
                                         [verify.RAVEN, "lean", "prove", str(source)], expect_fail=bad)
                if bad or not ok:
                    self.assertEqual(harness.results[-1]["status"], 1, output)
                    self.assertTrue(verify.boundary_failure(source, output), output)
                return ok

            run = verify.Harness(Path(tmp))
            self.assertTrue(prove(run, clean))
            self.assertTrue(prove(run, mutant))
            clean.write_bytes(mutant.read_bytes())
            self.assertFalse(prove(run, clean))
            self.assertFalse(prove(run, mutant))
            fresh_scratch = Path(tmp) / "fresh"
            fresh_scratch.mkdir()
            fresh = verify.Harness(fresh_scratch)
            self.assertFalse(prove(fresh, clean))
            self.assertFalse(prove(fresh, mutant))

    def test_only_target_failure_after_clean_success_counts(self):
        with tempfile.TemporaryDirectory(dir=verify.raven_paths.output_dir()) as tmp:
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
                        contextlib.redirect_stdout(io.StringIO()):
                    scratch = Path(tempfile.mkdtemp(dir=root))
                    harness = verify.Harness(scratch)
                    if clean is not None:
                        harness.results.append({"stage": "lean-correspondence", "ok": clean})
                    result = subprocess.CompletedProcess([], status, stdout=output)
                    with patch.object(subprocess, "run", return_value=result):
                        ok, _ = harness.run("mutant-lean", ["raven", "lean", "prove", str(source)],
                                            expect_fail=True)
                    self.assertEqual(ok, expected)
                    self.assertEqual(harness.results[-1]["ok"], expected)


class BenchmarkVerdict(unittest.TestCase):
    def test_full_matrix_requires_distinct_cells(self):
        lines = [json.dumps({"seed": 20261215, "days": 14})]
        for rows in (1000, 10000, 100000):
            for order in ("sorted", "shuffled"):
                for keys in ("dense", "sparse"):
                    for op in ("setup_aggregate", "scan_raw", "scan_sessions"):
                        for queries in ((0,) if op == "setup_aggregate" else (1, 100)):
                            lines.append(json.dumps(dict(rows=rows, order=order, keys=keys, op=op,
                                                         queries=queries, median_ns=1, result=0,
                                                         allocations=0, peak_bytes=0)))
        lines.append(json.dumps({"done": True}))
        self.assertEqual(len(bench.parse_matrix("\n".join(lines))[1]), 60)
        for broken in (lines[1:], lines[:-1], lines[:1] + lines[2:],
                       lines[:2] + lines[1:2] + lines[3:], lines + lines[-1:]):
            with self.assertRaises(ValueError):
                bench.parse_matrix("\n".join(broken))


if __name__ == "__main__":
    unittest.main()
