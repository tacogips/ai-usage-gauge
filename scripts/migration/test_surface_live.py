import unittest
from surface_live import accepted, REQUIRED


def ended(attempt, count):
    return (f"SURFACE_EVIDENCE ended attempt={attempt} appearance_blur=true gpu_ok=true "
            f"counts_ok=true close_match=true submitted={count} finished={count} "
            f"completed={count} failed=0\n")


BANNER = "Metal API Validation Enabled\n"
SUMMARY = "Finished 1 test in 1s. The test was successful.\n"
PROOF = "GAUGE_SURFACE_OK\n"
RESULT = ("SURFACE_EVIDENCE result severity=Clean first=None/None terminal=None "
          "opens=2 ended=2 releases=2 cleanup=true serial=2 released=2 bad=0 stage=8\n")
CHECKS = "".join(f"SURFACE_CHECK {key} ok=true\n" for key in sorted(REQUIRED))
LABELS = "SURFACE_EVIDENCE s2 labels_diff=11626 text_with=488 text_without=0\n"
GOOD = BANNER + LABELS + CHECKS + ended(1, 10) + ended(2, 2) + RESULT + PROOF + SUMMARY


NEW_GATES = {
    "s1_unsupported_sticky", "s1_reduced_page_sticky", "s1_blur_page_sticky",
    "s2_swatch_agent_a_region", "s2_swatch_ink", "s2_focus_ring",
    "s2_focus_inner_stroke", "s2_hover_highlight", "s2_click_unchanged",
    "s2_settings_solid_fallback", "s2_settings_gap_2x",
    "s3_range_default", "s3_mouse_range", "s3_nav_focus",
    "s2_swatch_range30", "s3_focus_inactive", "s3_focus_active",
    "s2_capture_focus", "s2_capture_hover", "s2_capture_click",
    "s3_settings_clear_blur", "s3_settings_return_redraw",
    "s3_settings_return_clear", "s3_settings_return_range",
    "s3_resize_refocus_send", "s3_resize_focus_established",
    "s3_resize_focus_kept", "s3_click_wheel", "s3_click_wheel_restore",
    "s3_pick_day_resized", "s3_day_point", "s3_day_held", "s3_day_click",
    "s3_click_released", "s3_day_click_unchanged",
}


class SurfaceEvidence(unittest.TestCase):
    def test_new_gates_are_required(self):
        self.assertTrue(NEW_GATES <= REQUIRED)
        for key in sorted(NEW_GATES):
            with self.subTest(key=key):
                self.assertFalse(accepted(0, GOOD.replace(f"SURFACE_CHECK {key} ok=true\n", "")))

    def test_failed_gates_are_not_masked(self):
        for key in sorted(NEW_GATES):
            with self.subTest(key=key):
                passed = f"SURFACE_CHECK {key} ok=true\n"
                failed = f"SURFACE_CHECK {key} ok=false\n"
                self.assertIn(passed, GOOD)
                self.assertFalse(accepted(0, GOOD.replace(passed, failed)))
                self.assertFalse(accepted(0, GOOD.replace(passed, failed + passed)))

    def test_requires_one_real_test(self):
        self.assertTrue(accepted(0, GOOD))
        self.assertFalse(accepted(1, GOOD))
        for text in (BANNER + PROOF + SUMMARY, GOOD + PROOF, GOOD + SUMMARY,
                     GOOD + "GPU Address Fault", GOOD + "command buffer execution failed",
                     GOOD + "bad free", GOOD.replace("1 test", "2 tests"),
                     GOOD + "[FATAL] Bounds check failed", GOOD + "SURFACE_CHECK other ok=false"):
            self.assertFalse(accepted(0, text))

    def test_missing_observations(self):
        for required in (BANNER, SUMMARY, PROOF, RESULT, LABELS, ended(1, 10), ended(2, 2),
                         *CHECKS.splitlines(keepends=True)):
            with self.subTest(required=required):
                self.assertFalse(accepted(0, GOOD.replace(required, "")))

    def test_contradictory_observations(self):
        for old, new in (("labels_diff=11626", "labels_diff=0"),
                         ("labels_diff=11626", "labels_diff=101"),
                         ("text_without=0", "text_without=488"),
                         ("text_with=488", "text_with=700000"),
                         ("finished=10", "finished=1"), ("completed=2", "completed=1"),
                         ("failed=0", "failed=1"), ("close_match=true", "close_match=false"),
                         ("attempt=2", "attempt=1"), ("bad=0", "bad=1"), ("released=2", "released=1"),
                         ("cleanup=true", "cleanup=false"), (ended(1, 10), ended(1, 0)),
                         (ended(2, 2), ended(2, 2) * 2), (RESULT, RESULT * 2),
                         (ended(1, 10) + ended(2, 2), ended(2, 2) + ended(1, 10))):
            with self.subTest(old=old):
                self.assertIn(old, GOOD)
                self.assertFalse(accepted(0, GOOD.replace(old, new)))


if __name__ == "__main__":
    unittest.main()
