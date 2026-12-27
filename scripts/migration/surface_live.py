"""Require production dashboard observations from both Mac builds."""
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402


# These observations can be skipped by a conditional in the native test.
# Require them independently of its aggregate success marker.
REQUIRED = set("""
s1_downgrade_sticky s1_reopen_fresh s1_invalid_rejected s1_unsupported_first
s1_unsupported_sticky s1_reduced_page_sticky s1_unsupported_upgrade_rejected
s1_blur_page_sticky
s2_no_full_fill s2_capture_blur s2_gap_premul s2_gap_composite_black
s2_gap_composite_white s2_blur_separates s2_opaque_invariant s2_text_contrast
s2_data_contrast s2_swatch_contrast s2_capture_no_labels s2_labels_omitted_diff
s2_capture_solid s2_solid_independent s2_capture_blur_2x s2_gap_premul_2x
s2_agent_a_bars_2x s2_gap_composite_2x s2_capture_resized s2_gap_premul_resized
s2_panel_transmits s2_card_interior_resized s2_capture_settings s2_settings_gap_composite
s2_settings_gap_separates s2_settings_contrast s2_capture_swatch
s2_swatch_range30 s2_swatch_agent_a_region s2_swatch_ink s2_ring_focus_state s2_focus_ring
s2_focus_inner_stroke s2_focus_inner_contrast s2_focus_outer_contrast
s2_activate_clears_focus s2_capture_focus s2_capture_unfocused s2_capture_hover
s2_capture_click s2_chart_scroll s2_ring_day_point s2_hover_state s2_hover_highlight s2_plot_baseline
s2_click_released s2_click_unchanged s2_capture_settings_solid
s2_settings_solid_fallback s2_capture_settings_2x s2_settings_gap_2x
s2_settings_ink_2x s2_settings_gap_composite_2x
s3_refocus_live s3_range_default s3_live_blur s3_live_clear s3_scene_total s3_scene_output
s3_pick_range s3_pick_day s3_pick_gap s3_mouse_range s3_gap_miss s3_tab_focus
s3_nav_focus s3_focus_send s3_focus_inactive s3_focus_restore_send s3_focus_active
s3_resize_focus_kept s3_resize_refocus_send s3_resize_focus_established
s3_resize_range_kept s3_pick_day_resized s3_day_point s3_day_held s3_day_click
s3_day_click_unchanged
s3_click_released s3_click_wheel s3_click_wheel_restore s3_settings_isolation s3_settings_clear_blur s3_settings_focus_redraw
s3_settings_return_redraw s3_settings_return_clear s3_settings_return_range
s3_settings_return_pick_range s3_settings_return_pick_day
s3_idle_submitted_frozen s3_closed_idle s3_reopen_blur s3_reopen_clear
s3_reopen_total s3_grab_ready s3_live_chromeless s3_resize_kept_chromeless s3_command_w s3_reopen_chromeless
""".split())
ENDED = re.compile(
    r"SURFACE_EVIDENCE ended attempt=([12]) appearance_blur=true gpu_ok=true "
    r"counts_ok=true close_match=true submitted=([1-9][0-9]{0,19}) "
    r"finished=\2 completed=\2 failed=0"
)
RESULT = ("SURFACE_EVIDENCE result severity=Clean first=None/None terminal=None "
          "opens=2 ended=2 releases=2 cleanup=true serial=2 released=2 bad=0 stage=8")


def accepted(status, text):
    if status != 0 or re.search(
            r"failed assertion|\[FATAL\]|bounds check failed|panic:|GPU[^\n]*(?:Fault|Hang|Timeout|Error)|"
            r"command buffer[^\n]*(?:aborted|failed|error)|bad free|memory leak|validate[^\n]*error",
            text, re.I):
        return False
    checks = set()
    events = []
    for line in text.splitlines():
        if line.startswith("SURFACE_CHECK"):
            match = re.fullmatch(r"SURFACE_CHECK (s[123]_\w+) ok=true", line)
            if not match:
                return False
            if events and events[-1] in ("2", "result", "ok", "summary"):
                return False
            checks.add(match[1])
        elif line.startswith("SURFACE_EVIDENCE s2 labels_diff"):
            match = re.fullmatch(
                r"SURFACE_EVIDENCE s2 labels_diff=([0-9]{1,7}) "
                r"text_with=([0-9]{1,7}) text_without=([0-9]{1,7})", line)
            if not match:
                return False
            diff, ink, control = map(int, match.groups())
            if not (100 < diff <= 960 * 720 and control < ink <= 960 * 720
                    and ink - control <= diff):
                return False
            events.append("labels")
        elif line.startswith("SURFACE_EVIDENCE ended"):
            match = ENDED.fullmatch(line)
            if not match:
                return False
            events.append(match[1])
        elif line.startswith("SURFACE_EVIDENCE result"):
            if line != RESULT:
                return False
            events.append("result")
        elif line.startswith("GAUGE_SURFACE_OK"):
            if line != "GAUGE_SURFACE_OK":
                return False
            events.append("ok")
        elif line.startswith("Finished "):
            if not re.fullmatch(r"Finished 1 test in .+\. The test was successful\.", line):
                return False
            events.append("summary")
    return ("Metal API Validation Enabled" in text and REQUIRED <= checks
            and events == ["labels", "1", "2", "result", "ok", "summary"])


def main(directory):
    for mode in check_modes.modes():
        binary = directory / ("dashboard-live-" + mode)
        cmd = ["odin", "test", "odin/resident_app", "-vet", "-o:" + mode,
               "-collection:gekko=vendor/gekko", "-custom-attribute:raven_checked,raven_wrap",
               "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_THREADS=1",
               "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:ODIN_TEST_TRACK_MEMORY=true",
               "-define:ODIN_TEST_NAMES=resident_app.dashboard_surface_live", "-out:" + str(binary),
               "-keep-executable"]
        log = directory / ("dashboard-live-" + mode + ".log")
        with log.open("wb") as stream:
            with subprocess.Popen(cmd, stdout=stream, stderr=subprocess.STDOUT,
                                  env=dict(os.environ, MTL_DEBUG_LAYER="1"), start_new_session=True) as result:
                try:
                    result.wait(timeout=1200)
                except subprocess.TimeoutExpired:
                    try:
                        os.killpg(result.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    result.wait()
                    raise
        text = log.read_text(errors="replace")
        print(text, flush=True)
        if not accepted(result.returncode, text):
            raise SystemExit("missing validated live surface evidence for " + mode)


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve(strict=True))
