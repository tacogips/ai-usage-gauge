# Implementation Plan: `plan-resident-app`

- **planId**: `plan-resident-app`
- **planPath**: `impl-plans/active/plan-resident-app.md`
- **dependsOn**: `["plan-tray-host", "plan-dashboard-paint"]` *(Wave 1 dependencies `plan-tray-model`, `plan-dashboard-scene`, `plan-dashboard-surface` already committed at `97c1418` and archived under `impl-plans/completed/`)*
- **designReference**: `design-docs/specs/design-odin-audit-resolution.md` (§3.1, §3.2, §3.4, §4, §5.1 item 4)
- **writePaths**:
  - `odin/resident_app/types.odin`
  - `odin/resident_app/app.odin`
  - `odin/resident_app/dashboard.odin`
  - `odin/resident_app/admit.odin`
  - `odin/resident_app/settings.odin`
  - `odin/resident_app/settings_layout.odin`
  - `odin/resident_app/usage.odin`
  - `odin/resident_app/policy/transition.odin`
  - `odin/resident_app/model/resident.qnt`
  - `odin/resident_app/replay/replay_test.odin`
  - `odin/resident_app/proofs/Verified.lean`
  - `odin/resident_app/proofs/Eval.lean`
  - `odin/resident_app/check.py`
  - `odin/resident_app/admit_test.odin`
  - `odin/resident_app/admit_ready_test.odin`
  - `odin/resident_app/content_test.odin`
  - `odin/resident_app/general_settings_test.odin`
  - `odin/resident_app/lifetime_test.odin`
  - `odin/resident_app/settings_test.odin`
  - `odin/resident_app/sources_control_test.odin`
  - `odin/resident_app/tray_routing_test.odin`
  - `odin/resident_app/usage_keyboard_test.odin`
  - `odin/resident_app/api_test/public_test.odin`
  - `odin/dashboard_scene/scene.odin`
  - `odin/dashboard_scene/scene_test.odin`
- **sharedPaths**: `[]`

## 1. Intent & Context

Resolve all Wave 2 UI/lifecycle bugs, Wave 3 performance optimizations, and Wave 4 Lean drift in `odin/resident_app`:
- **Quad budget & label capacity**: Raise `MAX_QUADS` (`types.odin:39`) from `8192` to `32768`; right-size `MAX_LABELS` (`types.odin:40`) from `8192` to `1024`; pass `MAX_QUADS` to `dashboard_scene`'s graceful degradation budget; omit occluded interior rows in `settings_layout.odin:65-90` (`P-16`).
- **Focus, first-mouse & latching (`dashboard.odin`)**: Always forward `h_focus` active state to `ds.on_active` (`dashboard.odin:902`) even when panel is active; always clear `a.usage_pressed` and `a.settings_pressed` on `!active` focus loss (`dashboard.odin:899-907`); pass `a.settings_submitted_panel.sources_available` to `usage_hit` in `h_first_mouse` (`dashboard.odin:718`).
- **Settings UI & lifecycle**:
  - `app.odin:344`: call `win.request_focus` on `.OpenSettings` under the same guards as `.OpenDashboard`.
  - `settings.odin:189-193`: remove unconditional label overwrite of `USAGE_BUDGET_ICON` / `USAGE_BUDGET_PERCENT` so `usage_on(p, id)` check state displays properly.
  - `dashboard.odin:1086-1113`: detach `a.ax_bridge` in `release_attempt` when `a.ax_attached` is true (`B-07`).
  - `usage.odin:125,143-147`: compute `f64(r.left) + f64(r.width)` in `f64`; return `false` for `usage_enabled(p, 0)`.
  - `usage.odin:51` & `dashboard.odin:838`: skip zero-bounds hidden General buttons in keyboard Tab/Space handling.
  - `settings_layout.odin:22`: raise "Enlarge window" height threshold past 311 pt (e.g., `320` pt) so footer Apply never overlaps Antigravity.
  - `settings.odin:157`: bounds-check `settings_labels` appends against `PANEL_MAX_LABELS`.
  - `app.odin:444-452`: clear `panel_overflow` and `panel_keys` whenever `panel_key_count = 0` on panel state change.
  - `dashboard.odin:834`: queue text-editing keys (digits, dot, backspace) in Settings even while awaiting frame submission.
- **Dashboard admission, sizing & Kiro (`admit.odin`, `dashboard.odin`)**:
  - **P-07 / review-dashboard #20**: Transfer the admitted `ds.Source_Data` built in `admit()` directly into `apply_content()` (via a new additive `ds.replace_source_data` entry point in `odin/dashboard_scene/scene.odin`) instead of building and discarding it twice per `.Ready` snapshot, with an explicit fallback to `ds.replace_source` on reopen or grouping switch.
  - **review-dashboard #9**: Validate/sanitize control characters (`< 0x20`, `0x7F`) in identity keys across ALL three groupings (`Agents`, `Models`, `Machines`) at admission, falling back to `Agents` rather than failing `do_apply` and closing the window.
  - **review-dashboard #18**: Floor fractional half-point viewport dimensions to whole logical points before `ds.on_resize` so fractional bounds never trigger a window-closing fault.
  - **B-19 (`dashboard.odin:959`)**: Clamp Kiro overage (`used > 100`) to `0%` remaining (matching `tray_model/project.odin:815`).
- **Wave 3 adaptive idle pump & spurious repaint (`types.odin`, `app.odin`)**:
  - Keep `PUMP_TIMEOUT_MS :: 16` whenever `phase != .Idle` (i.e. `Opening`/`Live`/`Closing`/`Draining`) OR either background worker is active (signaled by caller returning `idle_timeout_ms == 0` or `<= PUMP_TIMEOUT_MS`). ONLY when `phase == .Idle` and the caller requests a longer sleep via `ra.Input.idle_timeout_ms`, clamp the timeout to `[PUMP_TIMEOUT_MS, MAX_IDLE_PUMP_TIMEOUT_MS]` (`MAX_IDLE_PUMP_TIMEOUT_MS :: 1000`, matching `vendor/gekko/status_item/state/state.odin:23` `MAX_TIMEOUT_MS :: 1000`) and pass it directly to existing `si.pump_once(timeout_ms)`. Because no worker runs during long idle sleeps, user status-item clicks wake `si.pump_once` immediately via native `NSEvent` and refresh/minute deadlines bound sleep duration.
  - `app.odin:438-459`: do not mark Settings dirty or request display when `in_flight` flips while the Settings panel is inactive (`review-dashboard` #21).
- **Wave 4 Drift #4 (`resident_app/proofs/Verified.lean`, `Eval.lean`)**:
  - Add `deferred_display : Bool` to `Intent` and `route` in `Verified.lean` and `Eval.lean` (matching `policy/transition.odin:21-29,706-707`), proving that a deferred display intent leaves `modelPrefsDirty` unchanged, and add differential vector coverage.

## 2. Explicit Non-Goals & Forbidden Edits

- Do NOT edit `odin/gauge_app/app/` (owned by Wave 3 `plan-gauge-app-host`), `odin/tray_host/`, `vendor/gekko/`, or `mise.toml`. Inside `odin/dashboard_scene/`, edit ONLY `odin/dashboard_scene/scene.odin` (solely to add `replace_source_data :: proc(s: ^Scene, fresh: ^Source_Data) -> Error` sharing the post-`source_build` commit path with `replace_source`) and `odin/dashboard_scene/scene_test.odin` (to add its unit test).
- Do NOT import `darwin/AppKit` (`tests/ui_boundary.py`), do NOT add local `foreign` declarations (`odin/resident_app/design.md:112`), and do NOT invent any wake API or return struct (keep `Config.next: proc(view: View, user: rawptr) -> Input`).
- Keep all new fields on `ra.Input` (`idle_timeout_ms: u32`) zero-value backward-compatible (`idle_timeout_ms == 0` falls back safely to `PUMP_TIMEOUT_MS :: 16` so existing tests and callers continue unchanged).
- Preserve `resident_app/ownership.md` attempt retirement, loan, and failure-precedence invariants.

## 3. Exact File-Level Changes & Contracts

1. **Additive Gekko-bounded idle-pump contract (`odin/resident_app/types.odin`, `app.odin`)**:
   - Update `MAX_QUADS :: 32768`, `MAX_LABELS :: 1024`, `MAX_IDLE_PUMP_TIMEOUT_MS :: 1000` (matching `vendor/gekko/status_item/state/state.odin:23` `MAX_TIMEOUT_MS :: 1000`).
   - Add `idle_timeout_ms: u32` to `ra.Input` (`odin/resident_app/types.odin:190-196`, zero-valued default = `PUMP_TIMEOUT_MS :: 16`).
   - Store `next_idle_timeout_ms: u32` on `Scope` (`app.odin:23-36`) from `do_next`'s `ra.Input` (resetting to `0` whenever `sc.s.phase != .Idle` or `inp.command != .None`). In `ordinary_turn` (`app.odin:560-576`), pass `timeout_ms := u32(PUMP_TIMEOUT_MS)` whenever `sc.s.phase != .Idle || sc.next_idle_timeout_ms <= u32(PUMP_TIMEOUT_MS)`, and `min(sc.next_idle_timeout_ms, u32(MAX_IDLE_PUMP_TIMEOUT_MS))` otherwise, directly into existing `si.pump_once(timeout_ms)`.
2. **Admitted `ds.Source_Data` handoff, `replace_source_data` adoption & control-char safety (`odin/dashboard_scene/scene.odin`, `odin/dashboard_scene/scene_test.odin`, `odin/resident_app/admit.odin`, `odin/resident_app/dashboard.odin`, `odin/resident_app/app.odin`)**:
   - In `odin/dashboard_scene/scene.odin`, refactor the post-`source_build` commit path of `replace_source` so it is shared with a new additive entry point `replace_source_data :: proc(s: ^Scene, fresh: ^Source_Data) -> Error`: on error/rejection, destroy `fresh` cleanly; on commit, move `fresh^` into `s.src` and zero `fresh^` so ownership transfers once without double-free. Add a unit test for `replace_source_data` (both commit and error/rejection cleanup) in `odin/dashboard_scene/scene_test.odin`.
   - In `resident_app`, `Scope` holds at most one `admitted_source: ds.Source_Data` (with `has_admitted_source: bool`) transferred across `admit()` -> `do_update()` -> `apply_content()`, always destroyed on offer rejection, supersession, or `Scope` teardown.
   - In `admit()`, validate/sanitize control characters (`< 0x20`, `0x7F`) across all 3 groupings (`Agents`, `Models`, `Machines`) into scratch-sanitized projection inputs and build/retain `admitted_source: ds.Source_Data` without mutating the caller-borrowed `s: ^Snapshot` in place.
   - In `apply_content()`, consume `admitted_source` via `ds.replace_source_data(a.scene, &sc.admitted_source)` (clearing `sc.has_admitted_source = false`) when `sc.has_admitted_source && sc.admitted_source.grouping == a.grouping`; when already consumed (e.g., window close + reopen in `prepare_attempt`) or after a grouping switch (`admitted_source.grouping != a.grouping`), fall back to `ds.replace_source` using scratch-sanitized `ready_projection` (never mutating the caller-borrowed `Snapshot`).
   - If switching grouping ever encounters an unadmitted key, fall back to `Agents` rather than returning a window-closing fault.
3. **Focus, Settings, Hit-Testing, & Cleanup (`dashboard.odin`, `settings.odin`, `settings_layout.odin`, `usage.odin`, `app.odin`)**:
   - Apply all fixes listed in §1 carefully, preserving `tests/settings_gesture.py` and `resident_app/proofs/SettingsGesture.lean` (all 726 gesture cases!).
   - Pass `MAX_QUADS` into `dashboard_scene` quad budget on attempt setup.
4. **Wave 4 Drift #4 (`odin/resident_app/proofs/Verified.lean`, `Eval.lean`, `check.py`)**:
   - Add `deferred_display : Bool` to `Intent` and update `route` to skip setting `modelPrefsDirty = true` when `deferred_display == true`.
   - Prove `deferred_display_preserves_dirty` and add differential vector(s) exercising committed `Poll` + `SetPieMask` with `deferred_display = true`.
   - Zero `sorry`, zero `admit`, zero custom axioms.

## 4. Existing Patterns to Imitate

- `odin/resident_app/dashboard.odin:493-496` (`h_close` `ax.detach`) for `release_attempt` cleanup.
- `odin/resident_app/dashboard.odin:734` for passing `sources_available` to `usage_hit`.
- `odin/resident_app/policy/transition.odin:706-707` for `deferred_display` guard semantics.

## 5. Key Pitfalls & Invariants

- **Do NOT break `SettingsGesture.lean` (726 cases)** or `verify:settings-gesture`: keep `Panel_Target` enum and gesture matrix semantics aligned when updating `settings.odin` / `settings_layout.odin` / `usage.odin`.
- **Single-transfer `ds.Source_Data` ownership & reopen/grouping-switch fallback (`admit` -> `apply_content`)**: `Scope` owns at most one `admitted_source: ds.Source_Data` (`has_admitted_source: bool`). If the offer is rejected, superseded, or `Scope` tears down before `apply_content()`, `admitted_source` MUST be destroyed via `ds.source_data_destroy` (zero memory leak!). When `apply_content()` runs after `admitted_source` was already consumed (e.g., close + reopen in `prepare_attempt`) or with a different grouping (`admitted_source.grouping != a.grouping`), it MUST fall back cleanly to `ds.replace_source` over scratch-sanitized `ready_projection` (never mutating the caller-borrowed `Snapshot` in place).
- **`h_focus` active sync**: Always forward `ds.on_active(a.scene, active)` regardless of `panel_active_now(a)`, AND always clear `a.usage_pressed` / `a.settings_pressed` when `!active`.

## 6. Test Cases to Add

- Unfocused dashboard -> open Settings -> focus window -> click Back -> dashboard toolbar/wheel/keys work immediately.
- Focus loss while button pressed on Settings panel -> `usage_pressed` & `settings_pressed` cleared.
- `h_first_mouse` on "Change Sources…" in unfocused Settings window with `sources_available = true` -> hits `SOURCES_CHANGE`.
- `settings.odin` Budget Icon / Budget % labels -> reflect `usage_on(p, id)` check state (no overwrite).
- `release_attempt` without prior `h_close` while `ax_attached = true` -> detaches `ax_bridge` cleanly.
- `usage_enabled(p, 0)` -> `false`; hidden General buttons at height < 354pt -> skipped by Tab/Space; height 305pt -> triggers "Enlarge window" with zero Apply/Antigravity overlap.
- `.OpenSettings` on already Live window -> calls `win.request_focus`.
- `odin/dashboard_scene/scene_test.odin`: `replace_source_data` commit moves `fresh` into `s.src` and zeroes `fresh^`; `replace_source_data` rejection destroys `fresh` cleanly with zero leaks under `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
- `admit()` -> `apply_content()` single-transfer + fallback: first live apply consumes `admitted_source` via `ds.replace_source_data`; window close + reopen (`prepare_attempt`) and grouping switch (`Agents -> Models -> Machines`) fall back cleanly to `ds.replace_source` over scratch-sanitized `ready_projection` without mutating caller-borrowed `Snapshot` or leaking memory.
- Model name containing `\n` -> admitted/sanitized without closing window when switching Agents -> Models -> Machines.
- Half-point resize `960 x 539.5` @ 2x -> floored to `960 x 539`, no window close.
- Kiro `used = 120%` -> dashboard displays `0%` remaining (not `-1`).
- `in_flight` flips while panel inactive -> does NOT request display repaint.
- Adaptive pump timeout helper/turn logic: `phase != .Idle` (Live/Closing/Draining) always uses `16 ms` regardless of `idle_timeout_ms`; `phase == .Idle` with `idle_timeout_ms = 0` uses `16 ms`, `idle_timeout_ms = 500` uses `500 ms`, `idle_timeout_ms = 5000` clamps to `1000 ms` (never exceeds Gekko `MAX_TIMEOUT_MS :: 1000`).
- `Verified.lean` & `Eval.lean`: `SetPieMask` with `deferred_display = true` -> `modelPrefsDirty` unchanged.

## 7. Verification Commands & Expected Evidence

Run in foreground from repository root:
1. `odin check odin/dashboard_scene -no-entry-point -vet -vet-shadowing -vet-cast -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` -> exit `0`, zero warnings.
2. `odin test odin/dashboard_scene -vet -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/ds-scene` -> exit `0`, zero leaks/bad frees.
3. `odin check odin/resident_app -no-entry-point -vet -vet-shadowing -vet-cast -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` -> exit `0`, zero warnings.
4. `mise run verify:resident-app` -> exit `0` (passes `verify:ui-boundary`, `verify:settings-gesture`, tray replay, `test_resident_mirror.py`, and `odin/resident_app/check.py` including Lean `Verified.lean` + `Eval.lean` differential and memory-checked Odin tests).

## 8. Completion Criteria & Progress Tracking

- All 4 commands exit `0`; `git diff` touches only `writePaths`; logs recorded in worker progress notes.

## Amendment 2026-12-22 (blocked-wave-scope-or-contract, round 1)

Additive contract alignment with Wave 1 `plan-gauge-app-core` (`gauge.MAX_CELLS = 1024`) and progress-gate verification reporting:
1. **Authorized extra writePath**: Added `odin/resident_app/api_test/public_test.odin` to `writePaths` (zero overlap across all 6 active plans).
2. **`MAX_SESSIONS` alignment**: Raise `MAX_SESSIONS :: 1024` in `odin/resident_app/types.odin:30` (matching `gauge.MAX_CELLS = 1024` so Wave 3 `odin/gauge_app/app/main.odin:29` `#assert(gauge.MAX_CELLS == ra.MAX_SESSIONS)` compiles and admitted snapshots up to 1024 cells succeed) and update `odin/resident_app/api_test/public_test.odin:85` (`testing.expect_value(t, ra.MAX_SESSIONS, 1024)`).
3. **Behavioral test reporting**: Report `"kind": "behavioral-test"`, `"exitStatus": 0`, `"testsRun": >0`, `"failureCount": 0` for `odin test odin/dashboard_scene` and `mise run verify:resident-app`, with `authorSelfCheck.verificationGaps: []` once all 4 verification commands pass.
