#+test
#+build darwin
package main

import "core:os"
import "core:strings"
import "core:testing"
import "core:fmt"
import p "core:sys/posix"
import win "gekko:window"
import ra "../../resident_app"
import tm "../../tray_model"
import gauge ".."

 Budget_Host_Fixture :: struct { c: ^Ctx, t: ^testing.T, step: int, stage: string, fd: p.FD, epoch, interaction_epoch: u64, width: f64, submitted: u32, stale: ra.Budget_Fixture_AX_Id, menu: u32, height: f64, dispatched: int, baseline: int, click_tick: u64, click_ready: u64, click_phase: int, click_visible, click_active, click_dirty, click_fault: bool, closed_cleanup: bool }

 budget_fixture_host_next :: proc(v: ra.View, user: rawptr) -> ra.Input {
  f := (^Budget_Host_Fixture)(user)
  f.dispatched += int(v.panel_key_count)
  if v.closed_attempt != 0 { f.closed_cleanup = v.closed_attempt == v.attempt && v.panel_key_count == 0 }
  return app_next(v, f.c)
 }

 // Records the position first so a failure names both its message and state.
 budget_expect :: proc(f: ^Budget_Host_Fixture, condition: bool, stage, message: string, loc := #caller_location) -> bool {
  f.stage = stage
  if condition {return true}
  c := f.c
  return testing.expect(f.t, false, fmt.tprintf("%s: step=%d stage=%s dispatched=%d epoch=%d expected_epoch=%d feedback=%q frame=%v", message, f.step, f.stage, f.dispatched-f.baseline, c.state.settings_epoch, f.epoch, string(c.panel.feedback[:c.panel.feedback_len]), ra.budget_fixture_frame()), loc = loc)
 }

 budget_controls_absent :: proc() -> bool {
  return ra.budget_fixture_ax_control("Budget icon") == nil && ra.budget_fixture_ax_control("Budget percentage") == nil
 }

 budget_host_driver :: proc(event: ra.Budget_Fixture_Event, window: ^win.Window, panel: ^ra.Settings_Panel, user: rawptr) -> bool {
  f := (^Budget_Host_Fixture)(user)
  if event == .Timeout {
   ticks, ready, phase, visible, active, dirty, fault := ra.budget_fixture_tick_state()
   testing.expect(f.t, false, fmt.tprintf("fixture timeout: step=%d ticks=%d ready=%d phase=%d visible=%v active=%v dirty=%v fault=%v panel_mask=%v host_mask=%v epoch=%d interaction_epoch=%d dispatched=%d pending=%d gpu=%v", f.step, ticks, ready, phase, visible, active, dirty, fault, panel.usage[1], f.c.state.settings.pie_mask, f.c.state.settings_epoch, panel.interaction_epoch, f.dispatched-f.baseline, ra.budget_fixture_pending_keys(), win.gpu_snapshot(window)))
   return false
  }
  c := f.c
  if !testing.expect(f.t, c.state.settings.menu_mask == f.menu, "Budget journey must preserve menu selections") {return false}
  _, claude, _ := ra.usage_cell(3)
  switch f.step {
  case 0:
   if !testing.expect(f.t, ra.budget_fixture_has_submission(), "ordinary idle turn must publish the first Settings frame") {return false}
   icon := ra.budget_fixture_ax_control("Budget icon")
   percent := ra.budget_fixture_ax_control("Budget percentage")
   if !testing.expect(f.t, icon != nil && percent != nil && icon != percent, "first submitted frame must expose both native Budget controls") {return false}
   if !testing.expect(f.t, ra.budget_fixture_ax_matches(icon, ra.USAGE_BUDGET_ICON, true, false) && ra.budget_fixture_ax_matches(percent, ra.USAGE_BUDGET_PERCENT, true, true), "first frame must expose the locked sole icon and enabled percentage") {return false}
   if !testing.expect(f.t, ra.budget_fixture_set_next(budget_fixture_host_next, f)) {return false}
   f.submitted = win.gpu_snapshot(window).submitted
   f.baseline = f.dispatched
   f.click_tick, f.click_ready, f.click_phase, f.click_visible, f.click_active, f.click_dirty, f.click_fault = ra.budget_fixture_tick_state()
   if !testing.expect(f.t, ra.budget_fixture_click(3) && ra.budget_fixture_next()) {return false}
  case 1:
   ticks, ready, phase, visible, active, dirty, fault := ra.budget_fixture_tick_state()
   if win.gpu_snapshot(window).submitted <= f.submitted {return true}
   // An unrelated in-flight frame can submit after the click while the
   // Settings submission is still invalidated. Do not inspect cleared fields.
   if !ra.budget_fixture_has_submission() {return true}
   if !testing.expect(f.t, panel.usage[1] == (tm.BUDGET_BIT|claude), fmt.tprintf("step 1: click_tick=%d click_ready=%d click_phase=%d click_visible=%v click_active=%v click_dirty=%v click_fault=%v ticks=%d ready=%d phase=%d visible=%v active=%v dirty=%v fault=%v panel_mask=%v host_mask=%v epoch=%d interaction_epoch=%d dispatched=%d pending=%d gpu=%v", f.click_tick, f.click_ready, f.click_phase, f.click_visible, f.click_active, f.click_dirty, f.click_fault, ticks, ready, phase, visible, active, dirty, fault, panel.usage[1], c.state.settings.pie_mask, c.state.settings_epoch, panel.interaction_epoch, f.dispatched-f.baseline, ra.budget_fixture_pending_keys(), win.gpu_snapshot(window))) {return false}
   f.submitted = win.gpu_snapshot(window).submitted
   if !testing.expect(f.t, ra.budget_fixture_click(ra.USAGE_BUDGET_ICON) && ra.budget_fixture_next()) {return false}
  case 2:
   if f.stage == "await disabled repaint" {
    if !ra.budget_fixture_has_submission() {return true}
    f.stage = ""
    f.submitted = win.gpu_snapshot(window).submitted
    if !testing.expect(f.t, ra.budget_fixture_click(ra.USAGE_BUDGET_ICON) && ra.budget_fixture_next()) {return false}
    f.step += 1
    return true
   }
   if win.gpu_snapshot(window).submitted <= f.submitted || !ra.budget_fixture_has_submission() {return true}
   if !testing.expect(f.t, panel.usage[1] == claude) {return false}
   f.epoch = c.state.settings_epoch
   if !testing.expect(f.t, ra.budget_fixture_pending_keys() == 0, "mailbox must be empty before disabled click") {return false}
   if !testing.expect(f.t, ra.budget_fixture_click(3)) {return false}
   if !testing.expect(f.t, ra.budget_fixture_pending_keys() == 0, "disabled click must not dispatch a panel key") {return false}
   if !testing.expect(f.t, ra.budget_fixture_next()) {return false}
   if !testing.expect(f.t, c.state.settings_epoch == f.epoch && c.state.settings.pie_mask == claude) {return false}
   saved := gauge.default_settings(0)
   read_usage(f.fd, &saved)
   if !testing.expect(f.t, usage_masks(saved) == usage_masks(c.state.settings), "disabled click must preserve the private record") {return false}
   f.stage = "await disabled repaint"
   return true
  case 3:
   if win.gpu_snapshot(window).submitted <= f.submitted || !ra.budget_fixture_has_submission() {return true}
   if !testing.expect(f.t, panel.usage[1] == (tm.BUDGET_BIT|claude)) {return false}
   restored := gauge.default_settings(0)
   read_usage(f.fd, &restored)
   if !testing.expect(f.t, usage_masks(restored) == usage_masks(c.state.settings)) {return false}
   restarted := make_ctx(f.t)
   read_usage(f.fd, &restarted.state.settings)
   same := usage_masks(restarted.state.settings) == usage_masks(c.state.settings)
   free_ctx(restarted)
   if !testing.expect(f.t, same, "restarted host must restore the saved usage selections") {return false}
   icon := ra.budget_fixture_ax_control("Budget icon")
   percent := ra.budget_fixture_ax_control("Budget percentage")
   if !testing.expect(f.t, icon != nil && percent != nil && icon != percent, "native Budget controls must be discoverable") {return false}
   if !testing.expect(f.t, ra.budget_fixture_ax_matches(icon, ra.USAGE_BUDGET_ICON, true, true) && ra.budget_fixture_ax_matches(percent, ra.USAGE_BUDGET_PERCENT, true, true), "native checkbox values, enabled states and frames must match the submitted controls") {return false}
   f.stale = ra.budget_fixture_ax_retain(percent)
   if !testing.expect(f.t, ra.budget_fixture_ax_press(f.stale), "native press must queue before repaint") {return false}
   f.submitted = win.gpu_snapshot(window).submitted
   win.request_display(window)
  case 4:
   if win.gpu_snapshot(window).submitted <= f.submitted {return true}
   f.submitted = win.gpu_snapshot(window).submitted
   if !testing.expect(f.t, ra.budget_fixture_next(), "queued native percentage press must survive an identical submitted repaint and reach the host") {return false}
  case 5:
   if win.gpu_snapshot(window).submitted <= f.submitted || !ra.budget_fixture_has_submission() {return true}
   if !testing.expect(f.t, panel.usage[2] == 0 && c.state.settings.ratio_mask == 0) {return false}
   if !testing.expect(f.t, !ra.budget_fixture_ax_press(f.stale), "invalidated native element must reject presses") {return false}
   restored := gauge.default_settings(0)
   read_usage(f.fd, &restored)
   if !testing.expect(f.t, usage_masks(restored) == usage_masks(c.state.settings)) {return false}
   c.state_fd = -1
   f.epoch = c.state.settings_epoch
   f.submitted = win.gpu_snapshot(window).submitted
   if !testing.expect(f.t, ra.budget_fixture_click(ra.USAGE_BUDGET_PERCENT) && ra.budget_fixture_next()) {return false}
   c.state_fd = f.fd
   if !testing.expect(f.t, c.state.settings_epoch == f.epoch && c.panel.feedback_len > 0) {return false}
  case 6:
   if win.gpu_snapshot(window).submitted <= f.submitted || !ra.budget_fixture_has_submission() {return true}
   if ra.budget_fixture_ax_control("Budget percentage") == nil {return true}
   if !testing.expect(f.t, panel.usage == usage_masks(c.state.settings)) {return false}
   ra.budget_fixture_ax_release(f.stale)
   f.stale = ra.budget_fixture_ax_retain(ra.budget_fixture_ax_control("Budget percentage"))
   if !testing.expect(f.t, f.stale != nil, "percentage control must exist before resize") {return false}
   f.width = ra.budget_fixture_width()
   if !testing.expect(f.t, win.resize_content_by(window, 80, 40)) {return false}
  case 7:
   // The first stale observation hides the old frame before the new one
   // submits, which reads as a zero width.
   if width := ra.budget_fixture_width(); width == 0 || width == f.width {return true}
   replacement := ra.budget_fixture_ax_control("Budget percentage")
   if !testing.expect(f.t, replacement != nil && replacement != f.stale && !ra.budget_fixture_ax_press(f.stale), "resize must invalidate the old native element") {return false}
   if !testing.expect(f.t, ra.budget_fixture_ax_matches(replacement, ra.USAGE_BUDGET_PERCENT, false, true), "resized native frame must match the submitted control") {return false}
   f.submitted = win.gpu_snapshot(window).submitted
   if !testing.expect(f.t, ra.budget_fixture_click(ra.USAGE_BUDGET_PERCENT) && ra.budget_fixture_next(), "replacement frame must target Budget percentage") {return false}
  case 8:
   // The edit invalidates accessibility until its replacement frame submits.
   if win.gpu_snapshot(window).submitted <= f.submitted {return true}
   // A GPU submission can precede publication of its accessibility snapshot.
   // Keep waiting for the actual replacement control before queuing a press.
   if ra.budget_fixture_ax_control("Budget icon") == nil || ra.budget_fixture_ax_control("Budget percentage") == nil {return true}
   if !testing.expect(f.t, panel.usage[2] == tm.BUDGET_BIT && c.state.settings.ratio_mask == tm.BUDGET_BIT) {return false}
   f.step += 1
   return true
  case 9, 12:
   // AppKit may deliver the resize callback after setContentSize returns.
   // Keep waiting until the actual geometry changes.
   if f.stage == "await resize" {
    w, h := ra.budget_fixture_size()
    if (f.step == 9 && w == f.width) || (f.step == 12 && h == f.height) {return true}
    if !budget_expect(f, (f.step == 9 && w < 300) || (f.step == 12 && h < 300), "check invalidation", "native resize must cross the minimum") {return false}
    if !budget_expect(f, budget_controls_absent(), "check invalidation", "below minimum resize must clear native controls") {return false}
    f.stage = "resize complete"
    f.step += 1
    return true
   }
   // Queue a real native press, then invalidate its geometry before draining.
   f.stage = "measure"
   f.width, f.height = ra.budget_fixture_size()
   f.epoch = c.state.settings_epoch
   f.baseline = f.dispatched
   before := gauge.default_settings(0)
   read_usage(f.fd, &before)
   icon := ra.budget_fixture_ax_control("Budget icon")
   if !budget_expect(f, icon != nil && ra.budget_fixture_pending_keys() == 0 && ra.budget_fixture_ax_press(icon), "queue AX press", "accepted AX press must enter an empty mailbox") {return false}
   // AX presses remain in the accessibility bridge until the host drains them.
   if !budget_expect(f, ra.budget_fixture_pending_keys() == 0, "hold AX press", "native press must not bypass the accessibility bridge") {return false}
   f.submitted = win.gpu_snapshot(window).submitted
   resized := win.resize_content_by(window, 299 - f.width, 0) if f.step == 9 else win.resize_content_by(window, 0, 299 - f.height)
   if !budget_expect(f, resized, "resize below minimum", "resize request must be accepted") {return false}
   // Force the race on this tick. The bounds are new and no frame cycle has
   // published them, whatever the window server speed.
   w, h := ra.budget_fixture_size()
   if !budget_expect(f, (f.step == 9 && w < 300) || (f.step == 12 && h < 300), "bounds before publication", "native bounds must change before metrics are published") {return false}
   gauge.panel_set_feedback(&c.panel, "")
   c.state_fd = -1
   forced := ra.budget_fixture_next()
   c.state_fd = f.fd
   if !budget_expect(f, forced && f.dispatched == f.baseline && c.state.settings_epoch == f.epoch && c.panel.feedback_len == 0, "drain before publication", "stale geometry press must not reach the host") {return false}
   if !budget_expect(f, budget_controls_absent(), "drain before publication", "first stale observation must remove native controls") {return false}
   after := gauge.default_settings(0)
   read_usage(f.fd, &after)
   if !budget_expect(f, usage_masks(after) == usage_masks(before), "drain before publication", "stale geometry press must not change the saved record") {return false}
   f.stage = "await resize"
   return true
  case 10, 13:
   f.stage = "await small submission"
   if win.gpu_snapshot(window).submitted <= f.submitted {return true}
   // An older frame in flight can advance the counter. Wait for the small one.
   if frame := ra.budget_fixture_frame(); frame.submitted != frame.live {return true}
   if !budget_expect(f, budget_controls_absent(), "check small frame", "submitted small frame must expose no Budget controls") {return false}
   // An attempted save through this invalid descriptor must report failure.
   // Clear prior feedback so a discarded stale press cannot hide that attempt.
   gauge.panel_set_feedback(&c.panel, "")
   c.state_fd = -1
   drained := ra.budget_fixture_next()
   c.state_fd = f.fd
   if !budget_expect(f, drained && c.panel.feedback_len == 0, "drain small frame", "undersized queued press must not attempt a save") {return false}
   saved := gauge.default_settings(0)
   read_usage(f.fd, &saved)
   if !budget_expect(f, f.dispatched == f.baseline && c.state.settings_epoch == f.epoch && usage_masks(saved) == usage_masks(c.state.settings), "check small frame record", "undersized queued press must cause zero host dispatch and saves") {return false}
   f.submitted = win.gpu_snapshot(window).submitted
   w, h := ra.budget_fixture_size()
   if !budget_expect(f, win.resize_content_by(window, f.width - w, f.height - h), "restore size", "restore request must be accepted") {return false}
   if !budget_expect(f, budget_controls_absent(), "before recovery submission", "controls must remain absent until a supported frame submits") {return false}
  case 11, 14:
   f.stage = "await recovery submission"
   if win.gpu_snapshot(window).submitted <= f.submitted {return true}
   if ra.budget_fixture_ax_control("Budget icon") == nil || ra.budget_fixture_ax_control("Budget percentage") == nil {return true}
   if !budget_expect(f, ra.budget_fixture_ax_control("Budget icon") != nil && ra.budget_fixture_ax_control("Budget percentage") != nil, "check recovery", "supported Usage submission must restore native controls") {return false}
   if !budget_expect(f, ra.budget_fixture_next() && f.dispatched == f.baseline && c.state.settings_epoch == f.epoch, "drain after recovery", "recovery must not replay a revoked press") {return false}
   if f.step == 14 {
    // Retain the published pre-seed tree: a submission alone does not imply
    // that the replacement accessibility snapshot has been published.
    ra.budget_fixture_ax_release(f.stale)
    f.stale = ra.budget_fixture_ax_retain(ra.budget_fixture_ax_control("Budget percentage"))
    if !budget_expect(f, f.stale != nil, "retain before seed", "percentage control must be retained") {return false}
    // Seed a private flag-only starting point while retaining the Budget ratio bit.
    c.state.settings.cost_only = true
    if !budget_expect(f, save_usage(f.fd, c.state.settings), "seed record", "seeded record must be saved") {return false}
    // A changed displayed selection invalidates input captured against the
    // previous state, just as a committed host edit does.
    c.interaction_epoch += 1
    f.epoch = c.state.settings_epoch
    f.interaction_epoch = c.interaction_epoch
    f.submitted = win.gpu_snapshot(window).submitted
    if !budget_expect(f, ra.budget_fixture_next(), "publish seed", "seeded panel must reach the resident") {return false}
   }
  case 15:
   f.stage = "await seeded submission"
   if win.gpu_snapshot(window).submitted <= f.submitted {return true}
   if !ra.budget_fixture_has_submission() {return true}
   // A submission after the seed can still be an in-flight pre-seed frame.
   // Wait for the actual submitted panel to reflect the host's cost-only state.
   if panel.usage[2] & tm.BUDGET_BIT != 0 {return true}
   f.stage = "await seeded accessibility"
   percent := ra.budget_fixture_ax_control("Budget percentage")
   // Submission and accessibility publication can occur on different ticks.
   if percent == nil || percent == f.stale {return true}
   f.stage = "check seeded accessibility"
   if !testing.expect(f.t, ra.budget_fixture_ax_matches(percent, ra.USAGE_BUDGET_PERCENT, false, true), "seeded cost-only percentage must be unchecked") {return false}
   ra.budget_fixture_ax_release(f.stale)
   f.stale = ra.budget_fixture_ax_retain(percent)
   f.submitted = win.gpu_snapshot(window).submitted
   f.stage = "press seeded accessibility"
   if !testing.expect(f.t, ra.budget_fixture_ax_press(f.stale) && ra.budget_fixture_next(), "submitted percentage control must enable the flag-only selection") {return false}
   f.stage = "check flag-only decision"
   if !testing.expect(f.t, c.state.settings.ratio_mask == tm.BUDGET_BIT && !c.state.settings.cost_only && c.state.settings_epoch == f.epoch && c.interaction_epoch == f.interaction_epoch + 1, fmt.tprintf("flag-only decision: ratio=%v cost_only=%v query_epoch=%d expected=%d interaction_epoch=%d expected=%d dispatched=%d pending=%d", c.state.settings.ratio_mask, c.state.settings.cost_only, c.state.settings_epoch, f.epoch, c.interaction_epoch, f.interaction_epoch + 1, f.dispatched-f.baseline, ra.budget_fixture_pending_keys())) {return false}
   f.stage = "check flag-only persistence"
   saved := gauge.default_settings(0)
   read_usage(f.fd, &saved)
   if !testing.expect(f.t, usage_masks(saved) == usage_masks(c.state.settings) && !saved.cost_only, "flag-only edit must be saved") {return false}
   restarted := make_ctx(f.t)
   read_usage(f.fd, &restarted.state.settings)
   same := usage_masks(restarted.state.settings) == usage_masks(c.state.settings) && !restarted.state.settings.cost_only
   free_ctx(restarted)
   if !testing.expect(f.t, same, "restart must restore the flag-only edit") {return false}
  case 17:
   if !ra.budget_fixture_has_submission() {return true}
   if !c.usage_open {
    apply_panel_key(c, {kind=.Pointer, usage_id=ra.USAGE_TAB})
    if !testing.expect(f.t, c.usage_open && ra.budget_fixture_next(), "Usage tab command must open Usage on the new attempt") {return false}
    return true
   }
   fresh := ra.budget_fixture_ax_control("Budget percentage")
   if fresh == nil {return true}
   if !testing.expect(f.t, fresh != f.stale && !ra.budget_fixture_ax_press(f.stale), "retained child must refuse input during reopened window") {return false}
   if !testing.expect(f.t, ra.budget_fixture_set_next(budget_fixture_host_next, f)) {return false}
   f.submitted = win.gpu_snapshot(window).submitted
   if !testing.expect(f.t, ra.budget_fixture_ax_press(fresh) && ra.budget_fixture_next(), "fresh child must dispatch a real action") {return false}
  case 18:
   if win.gpu_snapshot(window).submitted <= f.submitted || !ra.budget_fixture_has_submission() {return true}
   if !testing.expect(f.t, c.state.settings.ratio_mask == 0 && panel.usage[2] == 0, "fresh action must reach the host") {return false}
   if !testing.expect(f.t, !ra.budget_fixture_ax_press(f.stale), "retained child must remain detached") {return false}
   f.step += 1
   return false
  case 16:
   if win.gpu_snapshot(window).submitted <= f.submitted {return true}
   replacement := ra.budget_fixture_ax_control("Budget percentage")
   // The submitted frame can precede publication of its accessibility tree.
   if replacement == nil || replacement == f.stale {return true}
   if !testing.expect(f.t, replacement != nil && replacement != f.stale && ra.budget_fixture_ax_matches(replacement, ra.USAGE_BUDGET_PERCENT, true, true), "replacement percentage control must be checked") {return false}
   ra.budget_fixture_ax_release(f.stale)
   f.stale = ra.budget_fixture_ax_retain(replacement)
   gauge.panel_set_feedback(&c.panel, "unsaved draft marker")
   c.panel.budget_edited = true
   c.panel.budget_text[0] = '7'
   c.usage_focus = ra.USAGE_TAB
   if !testing.expect(f.t, c.panel.active && c.panel.budget_edited && c.usage_open && c.usage_focus != 0, "close must begin with a draft and focus") {return false}
   if !testing.expect(f.t, ra.budget_fixture_ax_press(f.stale), "close must begin with a pending native input") {return false}
   if !testing.expect(f.t, ra.budget_fixture_pending_keys() == 0, "native input must remain in the accessibility bridge until drained") {return false}
   f.step += 1
   return false
  }
  f.step += 1
  return true
 }

 @(test)
 budget_native_host_fixture :: proc(t: ^testing.T) {
  when !#config(GAUGE_BUDGET_FIXTURE, false) { return }
  parent :: #config(USAGE_STATE_DIR, "")
  dir, err := os.make_directory_temp(parent, "gauge-native-budget-*", context.temp_allocator)
  if !testing.expect(t, err == nil) {return}
  defer os.remove_all(dir)
  fd := p.open(strings.clone_to_cstring(dir, context.temp_allocator), {.DIRECTORY, .CLOEXEC})
  if !testing.expect(t, fd >= 0) {return}
  defer p.close(fd)
  c := make_ctx(t)
  defer free_ctx(c)
  defer free_banks(c)
  apply_intent(c, {kind=.OpenSettings})
  // The fixture attaches to an already-live window; consume the launch
  // request and startup transition before exercising its production mailbox.
  c.open_requested = false
  c.start_sent = true
  c.usage_open = true
  c.state.settings.pie_mask = tm.BUDGET_BIT
  c.state.settings.ratio_mask = tm.BUDGET_BIT
  c.state.settings.cost_only = false
  if !testing.expect(t, save_usage(fd, c.state.settings)) {return}
  c.has_lock = true
  c.state_fd = fd
  panel := panel_to_resident(&c.panel, c.state.busy, c.configured_mask)
  // Match the production panel published by app_next after opening Settings.
  panel.interaction_epoch = c.interaction_epoch
  panel.usage_open = true
  panel.usage = usage_masks(c.state.settings)
  f := Budget_Host_Fixture{c=c, t=t, fd=fd, menu=c.state.settings.menu_mask}
  defer ra.budget_fixture_ax_release(f.stale)
  session: ra.Budget_Fixture_Session
  defer ra.budget_fixture_session_release(&session)
  if !testing.expect(t, ra.budget_fixture_session_init(&session, panel), "native fixture preparation failed") {return}
  result := ra.budget_fixture_attempt(&session, budget_host_driver, &f)
  testing.expect(t, result.closed_cleanup && result.closed_mailbox_empty && f.closed_cleanup, "production close must deliver the closed attempt with an empty mailbox")
  testing.expect(t, !c.panel.active && !c.panel.budget_edited && c.panel.feedback_len == 0 && !c.usage_open && c.usage_focus == 0 && c.panel_attempt == 0, "closed attempt must discard the draft and focus")
  testing.expect(t, f.stale != nil && !ra.budget_fixture_ax_press(f.stale), "native child retained across close must refuse presses after detach")
  saved_after_close := gauge.default_settings(0)
  read_usage(fd, &saved_after_close)
  testing.expect(t, usage_masks(saved_after_close) == usage_masks(c.state.settings) && !saved_after_close.cost_only, "closing with pending input must preserve saved settings")
  testing.expect(t, result.prepared, "native fixture preparation failed")
  testing.expect(t, result.submitted, fmt.tprintf("native fixture did not submit: failure=%v diagnostic=%s", result.window.failure, win.result_diag(&result.window)))
  testing.expect(t, !result.timed_out, fmt.tprintf("native fixture timed out: ticks=%d ready=%d phase=%d quitting=%v quit_tick=%d terminal=%d quit_source=%d active=%v usage_open=%v visible=%v dirty=%v fault=%v candidate=%d draws=%d gpu=%v", result.ticks, result.ready_ticks, result.phase, result.quitting, result.quit_tick, result.terminal, result.quit_source, result.panel_active, result.usage_open, result.visible, result.dirty, result.fault, result.candidate, result.draws, result.gpu))
  testing.expect(t, f.step == 17, fmt.tprintf("native fixture stopped at step %d stage=%s: ticks=%d ready=%d phase=%d quitting=%v quit_tick=%d terminal=%d quit_source=%d active=%v usage_open=%v visible=%v dirty=%v fault=%v candidate=%d draws=%d gpu=%v click_tick=%d click_ready=%d click_phase=%d click_visible=%v click_active=%v click_dirty=%v click_fault=%v window reason=%v failure=%v", f.step, f.stage, result.ticks, result.ready_ticks, result.phase, result.quitting, result.quit_tick, result.terminal, result.quit_source, result.panel_active, result.usage_open, result.visible, result.dirty, result.fault, result.candidate, result.draws, result.gpu, f.click_tick, f.click_ready, f.click_phase, f.click_visible, f.click_active, f.click_dirty, f.click_fault, result.window.reason, result.window.failure))
  if f.step != 17 || !result.closed_cleanup || !result.closed_mailbox_empty || !f.closed_cleanup {return}
  // Reopen through the same app intent, with a distinct resident attempt.
  app_action({kind=.OpenSettings}, c)
  f.closed_cleanup = false
  reopened := ra.budget_fixture_reopen(&session, budget_fixture_host_next, &f, budget_host_driver, &f)
  testing.expect(t, reopened.prepared && reopened.submitted && !reopened.timed_out && f.step == 19, fmt.tprintf("reopened Settings must submit and accept a fresh native action: prepared=%v submitted=%v timed_out=%v step=%d phase=%d quitting=%v terminal=%d quit_source=%d", reopened.prepared, reopened.submitted, reopened.timed_out, f.step, reopened.phase, reopened.quitting, reopened.terminal, reopened.quit_source))
  testing.expect(t, reopened.closed_cleanup && reopened.closed_mailbox_empty && f.closed_cleanup, "reopened attempt must close cleanly")

 }
