import unittest
from surface_live import accepted


class SurfaceEvidence(unittest.TestCase):
    def test_requires_one_real_test(self):
        banner = "Metal API Validation Enabled\n"
        summary = "Finished 1 test in 1s. The test was successful.\n"
        proof = "GAUGE_SURFACE_OK\n"
        good = banner + proof + summary
        self.assertTrue(accepted(0, good))
        self.assertFalse(accepted(1, good))
        for text in (proof + summary, banner + proof, banner + summary, good + proof,
                     good + "GPU Address Fault", good + "command buffer execution failed",
                     good + "bad free", good.replace("1 test", "2 tests")):
            self.assertFalse(accepted(0, text))


if __name__ == "__main__":
    unittest.main()
