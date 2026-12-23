# Implementation Plan: `plan-resident-app`

- **planId**: `plan-resident-app`
- **planPath**: `impl-plans/active/plan-resident-app.md`
- **dependsOn**: `[]` *(Prior Wave 1 & Wave 2 dependencies `plan-tray-model`, `plan-dashboard-scene`, `plan-dashboard-surface`, `plan-tray-host`, `plan-dashboard-paint`, `plan-gauge-app-core` are already committed at `97c1418`/`6aa1232` and archived under `impl-plans/completed/`)*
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
  - `odin/resident_app/settings_visual_test.odin`
  - `odin/resident_app/budget_accessibility_test.odin`
  - `odin/resident_app/neon_contract_test.odin`
  - `odin/resident_app/sources_control_test.odin`
  - `odin/resident_app/tray_routing_test.odin`
  - `odin/resident_app/usage_keyboard_test.odin`
  - `odin/resident_app/api_test/public_test.odin`
  - `odin/dashboard_scene/scene.odin`
  - `odin/dashboard_scene/scene_test.odin`
  - `odin/dashboard_paint/decide.odin`
  - `odin/dashboard_paint/paint.odin`
  - `odin/dashboard_paint/paint_test.odin`
  - `odin/dashboard_paint/check.py`
- **sharedPaths**: `[]`

## 1. Intent & Context

Resolve all Wave 2 UI/lifecycle bugs, Wave 3 performance optimizations, and Wave 4 Lean drift in `odin/resident_app`:
- **Quad budget & label capacity**: Raise `MAX_QUADS` (`types.odin:39`) from `8192` to `32768`; right-size `MAX_LABELS` (`types.odin:40`) from `8192` to `1024`; pass `MAX_QUADS` to `dashboard_scene`'s graceful degradation budget; omit occluded interior rows in `settings_layout.odin:65-90` (`P-16`).
- **Focus, first-mouse & latching (`dashboard.odin`)**: Always forward `h_focus` active state to `ds.on_active` (`dashboard.odin:902`) even when panel is active; always clear `a.usage_pressed` and `a.settings_pressed` on `!active` focus loss (`dashboard.odin:899-907`); pass `a.settings_submitted_panel.sources_available` to `usage_hit` in `h_first_mouse` (`dashboard.odin:718`).
- **Settings UI & lifecycle**:
  - `app.odin:344`: call `win.request_focus` on `.OpenSettings` under the same guards as `.OpenDashboard`.
  - `settings.odin:189-193`: remove unconditional label overwrite of `USAGE_BUDGET_ICON` / `USAGE_BUDGET_PERCENT` so `usage_on(p, id)` check state displays properly (and update `settings_visual_test.odin:32,36` to assert the checked Budget Icon / Budget % labels alongside `"Locked"`).
  - `dashboard.odin:1086-1113`: detach `a.ax_bridge` in `release_attempt` when `a.ax_attached` is true (`B-07`).
  - `usage.odin:125,143-147`: compute `f64(r.left) + f64(r.width)` in `f64`; return `false` for `usage_enabled(p, 0)`.
  - `usage.odin:51` & `dashboard.odin:838`: skip zero-bounds hidden General buttons in keyboard Tab/Space handling.
  - Settings minimum viewport height threshold (`300 -> 320` pt across all 4 production threshold sites: `settings_layout.odin:39,96`, `settings.odin:152`, `usage.odin:39,46,101,120`, and `dashboard.odin:717,729,837` — using shared package-private constants `SETTINGS_MIN_WIDTH :: 300` and `SETTINGS_MIN_HEIGHT :: 320`): raise the `"Enlarge window"` height threshold past 311 pt to `320` pt so footer Apply never overlaps Antigravity, and update `{300,300}` valid-minimum fixtures to `{300,320}` across `settings_visual_test.odin:21`, `budget_accessibility_test.odin:96`, `neon_contract_test.odin:213`, `settings_test.odin:177,209,213,219`, `general_settings_test.odin:36-37`, and `usage_keyboard_test.odin:20,46,73,164,190,216,220,227,241,255,290` (while keeping/adding assertions that `h = 299` and `h = 305` trigger `"Enlarge window"`).
  - `settings.odin:157`: bounds-check `settings_labels` appends against `PANEL_MAX_LABELS`.
  - `app.odin:444-452`: clear `panel_overflow` and `panel_keys` whenever `panel_key_count = 0` on panel state change.
  - `dashboard.odin:834`: queue text-editing keys (digits, dot, backspace) in Settings even while awaiting frame submission.
- **Dashboard admission, sizing & Kiro (`admit.odin`, `dashboard.odin`)**:
  - **P-07 / review-dashboard #20 (`W3-SOURCE-LIVE-GROUPING`)**: Transfer the admitted `ds.Source_Data` built in `admit()` directly into `apply_content()` (via a new additive `ds.replace_source_data` entry point in `odin/dashboard_scene/scene.odin`) instead of building and discarding it twice per `.Ready` snapshot: target the live consuming grouping (`a.grouping`) when a Live dashboard attempt owns a grouping (achieving a single build and transfer on steady Ready refreshes even in `Models` or `Machines`, while preserving the opening default `src.grouping` when closed), bind retained `admitted_source` to the accepted revision (`admitted_revision`), and fall back to `ds.replace_source` on reopen or an actual grouping switch.
  - **review-dashboard #9**: Validate/sanitize control characters (`< 0x20`, `0x7F`) in identity keys across ALL three groupings (`Agents`, `Models`, `Machines`) at admission, falling back to `Agents` rather than failing `do_apply` and closing the window.
  - **review-dashboard #18**: Floor fractional half-point viewport dimensions to whole logical points before `ds.on_resize` so fractional bounds never trigger a window-closing fault.
  - **B-19 (`dashboard.odin:959`)**: Clamp Kiro overage (`used > 100`) to `0%` remaining (matching `tray_model/project.odin:815`).
- **Wave 3 adaptive idle pump & spurious repaint (`types.odin`, `app.odin`)**:
  - Keep `PUMP_TIMEOUT_MS :: 16` whenever `phase != .Idle` (i.e. `Opening`/`Live`/`Closing`/`Draining`) OR either background worker is active (signaled by caller returning `idle_timeout_ms == 0` or `<= PUMP_TIMEOUT_MS`). ONLY when `phase == .Idle` and the caller requests a longer sleep via `ra.Input.idle_timeout_ms`, clamp the timeout to `[PUMP_TIMEOUT_MS, MAX_IDLE_PUMP_TIMEOUT_MS]` (`MAX_IDLE_PUMP_TIMEOUT_MS :: 1000`, matching `vendor/gekko/status_item/state/state.odin:23` `MAX_TIMEOUT_MS :: 1000`) and pass it directly to existing `si.pump_once(timeout_ms)`. Because no worker runs during long idle sleeps, user status-item clicks wake `si.pump_once` immediately via native `NSEvent` and refresh/minute deadlines bound sleep duration.
  - `app.odin:438-459`: do not mark Settings dirty or request display when `in_flight` flips while the Settings panel is inactive (`review-dashboard` #21).
- **Wave 4 Drift #4 (`resident_app/proofs/Verified.lean`, `Eval.lean`)**:
  - Add `deferred_display : Bool` to `Intent` and `route` in `Verified.lean` and `Eval.lean` (matching `policy/transition.odin:21-29,706-707`), proving that a deferred display intent leaves `modelPrefsDirty` unchanged, and add differential vector coverage.

## 2. Explicit Non-Goals & Forbidden Edits

- Do NOT edit `odin/gauge_app/app/` (owned by Wave 3 `plan-gauge-app-host`), `odin/tray_host/`, `vendor/gekko/`, or `mise.toml`. Inside `odin/dashboard_scene/`, edit ONLY `odin/dashboard_scene/scene.odin` (solely to add `replace_source_data :: proc(s: ^Scene, fresh: ^Source_Data) -> Error` sharing the post-`source_build` commit path with `replace_source`) and `odin/dashboard_scene/scene_test.odin` (to add its unit test). Inside `odin/dashboard_paint/` (authorized by the 2026-12-22 Wave 3 round 1 & round 2 amendments below), edit ONLY `odin/dashboard_paint/decide.odin`, `odin/dashboard_paint/paint.odin`, `odin/dashboard_paint/paint_test.odin`, and `odin/dashboard_paint/check.py` (in `check.py`, add ONLY the `dashboard_surface` symlink in `make_tree`; do NOT edit `proofs/Verified.lean`, `hooks.odin`, or `hooks_test.odin`, and preserve all `check.py` mutant anchors and negative controls).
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
   - In `resident_app`, `Scope` holds at most one `admitted_source: ds.Source_Data` bound to the accepted revision (`has_admitted_source: bool`, `admitted_revision: u64`), transferred across `admit()` -> `do_update()` -> `apply_content()`. On a rejected offer (failed `admit()`, invalid revision, or policy rejection), destroy any candidate built for that offer immediately via `ds.source_destroy` and preserve the previously accepted revision's `admitted_source` (if unconsumed) untouched. Always destroy unconsumed `admitted_source` via `ds.source_destroy` on supersession by a newer accepted revision or `Scope` teardown.
   - In `admit.odin`, keep the existing `admit :: proc(s: ^Snapshot, allocator: mem.Allocator) -> Error` signature intact as a thin wrapper (destroying the built `ds.Source_Data` via `ds.source_destroy`) so existing callers/tests (`executor_test.odin:446`, `neon_contract_test.odin:293-328`, `admit_test.odin`, `admit_ready_test.odin`) continue compiling unchanged, and add package-private `admit_source :: proc(s: ^Snapshot, grouping: ds.Grouping, allocator: mem.Allocator) -> (built: ds.Source_Data, has_built: bool, err: Error)` called by `app.odin` (`offer`). Validate/sanitize control characters (`< 0x20`, `0x7F`) across all 3 groupings (`Agents`, `Models`, `Machines`) into scratch-sanitized projection inputs without mutating the caller-borrowed `s: ^Snapshot` in place, and pass the live consuming grouping (`sc.attempt.grouping` when a Live dashboard attempt owns a grouping; `s.source.grouping` opening default when closed) so consecutive Ready refreshes while left in `Models` or `Machines` build once and transfer cleanly.
   - Preserve the existing 3-argument package-private signature `apply_content :: proc(a: ^Attempt, s: ^Snapshot, allocator: mem.Allocator) -> ds.Error` (with a nil-safe `a.scope` guard!) because out-of-scope `odin/resident_app/toolbar_test.odin:25,48,75,81` calls `apply_content` directly and `check.py:389` checks its package-private visibility. Inside `apply_content()`, when `sc := a.scope; sc != nil && sc.has_admitted_source && sc.admitted_revision == sc.accepted.revision && sc.admitted_source.grouping == a.grouping`, consume `admitted_source` via `ds.replace_source_data(&a.sc, &sc.admitted_source)` (`dashboard.odin:323` field is `sc: ds.Scene`, clearing `sc.has_admitted_source = false`, `sc.admitted_revision = 0`); when `a.scope == nil`, `admitted_source` was already consumed (e.g., window close + reopen in `prepare_attempt`), or after an actual grouping switch (`admitted_source.grouping != a.grouping`), destroy any stale unconsumed `sc.admitted_source` via `ds.source_destroy` (clearing `has_admitted_source`/`admitted_revision`) and fall back to `ds.replace_source(&a.sc, ...)` using scratch-sanitized `ready_projection` (never mutating the caller-borrowed `Snapshot`).
   - If switching grouping ever encounters an unadmitted key, fall back to `Agents` rather than returning a window-closing fault.
3. **Focus, Settings, Hit-Testing, & Cleanup (`dashboard.odin`, `settings.odin`, `settings_layout.odin`, `usage.odin`, `app.odin`)**:
   - Apply all fixes listed in §1 carefully, preserving `tests/settings_gesture.py` and `resident_app/proofs/SettingsGesture.lean` (all 726 gesture cases!).
   - Define shared `SETTINGS_MIN_WIDTH :: 300` and `SETTINGS_MIN_HEIGHT :: 320` across all 4 production threshold sites (`settings_layout.odin:39,96`, `settings.odin:152`, `usage.odin:39,46,101,120`, `dashboard.odin:717,729,837`), and update `{300,300}` minimum-size test fixtures to `{300,320}` plus `settings_visual_test.odin:32,36` checked Budget Icon / Budget % label assertions without weakening coverage.
   - Set `a.sc.quad_budget = MAX_QUADS` after `ds.init_resident` in `prepare_attempt` (matching `odin/dashboard_scene/scene.odin:38` and `odin/dashboard_scene/resident_test.odin:471`; do NOT alter `ds.init_resident`'s signature).
4. **Wave 4 Drift #4 (`odin/resident_app/proofs/Verified.lean`, `Eval.lean`, `replay/replay_test.odin`, `check.py`)**:
   - Add `deferred_display : Bool` to `Intent` in `Verified.lean` and update `route` to skip setting `modelPrefsDirty = true` when `deferred_display == true`.
   - Mirror the added `deferred_display` field in `Eval.lean` (`intentInts`) AND in `odin/resident_app/replay/replay_test.odin:88-90,129-134` by updating BOTH `INPUT_INTS` (`19 -> 20`) and `EFFECT_INTS` (`26 -> 27`) plus `take_intent` (`d := take_b(r)` -> `pol.Intent{kind = k, flag = f, mask = m, deferred_display = d}`) so differential vector replay matches field-for-field.
   - Prove `deferred_display_preserves_dirty` and add differential vector(s) exercising committed `Poll` + `SetPieMask` with `deferred_display = true`.
   - Zero `sorry`, zero `admit`, zero custom axioms.

## 4. Existing Patterns to Imitate

- `odin/resident_app/dashboard.odin:493-496` (`h_close` `ax.detach`) for `release_attempt` cleanup.
- `odin/resident_app/dashboard.odin:734` for passing `sources_available` to `usage_hit`.
- `odin/resident_app/policy/transition.odin:706-707` for `deferred_display` guard semantics.

## 5. Key Pitfalls & Invariants

- **Do NOT break `SettingsGesture.lean` (726 cases)** or `verify:settings-gesture`: keep `Panel_Target` enum and gesture matrix semantics aligned when updating `settings.odin` / `settings_layout.odin` / `usage.odin`.
- **Revision-bound, live-grouping-targeted single-transfer `ds.Source_Data` ownership & reopen/grouping-switch fallback (`admit` -> `apply_content`)**: `Scope` owns at most one `admitted_source: ds.Source_Data` (`has_admitted_source: bool`, `admitted_revision: u64`) bound to the accepted revision. Admission targets `a.grouping` when a Live attempt owns a grouping (single build + transfer on steady Ready refreshes in `Models`/`Machines`) and `src.grouping` when closed. Any candidate from a rejected offer is destroyed immediately via `ds.source_destroy` without disturbing the accepted revision's retained source; unconsumed `admitted_source` is destroyed via `ds.source_destroy` on supersession, grouping-mismatch fallback, or `Scope` teardown (zero memory leak!). When `apply_content()` runs after `admitted_source` was already consumed (e.g., close + reopen in `prepare_attempt`) or after an actual grouping switch (`admitted_source.grouping != a.grouping`), it MUST fall back cleanly to `ds.replace_source` over scratch-sanitized `ready_projection` (never mutating the caller-borrowed `Snapshot` in place).
- **`h_focus` active sync**: Always forward `ds.on_active(&a.sc, active)` regardless of `panel_active_now(a)`, AND always clear `a.usage_pressed` / `a.settings_pressed` when `!active`.

## 6. Test Cases to Add

- Unfocused dashboard -> open Settings -> focus window -> click Back -> dashboard toolbar/wheel/keys work immediately.
- Focus loss while button pressed on Settings panel -> `usage_pressed` & `settings_pressed` cleared.
- `h_first_mouse` on "Change Sources…" in unfocused Settings window with `sources_available = true` -> hits `SOURCES_CHANGE`.
- `settings.odin` Budget Icon / Budget % labels -> reflect `usage_on(p, id)` check state (no overwrite), verified in `settings_test.odin` and updated `settings_visual_test.odin:32,36` (at both `{300,320}` and `{960,720}`, preserving `"Locked"` checks).
- `release_attempt` without prior `h_close` while `ax_attached = true` -> detaches `ax_bridge` cleanly.
- `usage_enabled(p, 0)` -> `false`; hidden General buttons at height < 354pt -> skipped by Tab/Space; heights `299` pt and `305` pt -> trigger `"Enlarge window"` with zero Apply/Antigravity overlap; `{300,320}` valid-minimum fixtures pass across `settings_visual_test.odin`, `budget_accessibility_test.odin`, `neon_contract_test.odin`, `settings_test.odin`, `general_settings_test.odin`, and `usage_keyboard_test.odin`.
- `.OpenSettings` on already Live window -> calls `win.request_focus`.
- `odin/dashboard_scene/scene_test.odin`: `replace_source_data` commit moves `fresh` into `s.src` and zeroes `fresh^`; `replace_source_data` rejection destroys `fresh` cleanly with zero leaks under `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
- `admit()` -> `apply_content()` revision-bound single-transfer + live non-default grouping + fallback: first live apply consumes `admitted_source` via `ds.replace_source_data`; switching Live dashboard to `Models` (or `Machines`) and publishing a consecutive Ready revision with zero-value `Agents` payload builds once for the live grouping and transfers via `ds.replace_source_data` (zero fallback rebuild, zero lingering `admitted_source`); a rejected offer preserves the accepted revision's source; window close + reopen (`prepare_attempt`) and an actual grouping switch (`Agents -> Models -> Machines`) fall back cleanly to `ds.replace_source` over scratch-sanitized `ready_projection` without mutating caller-borrowed `Snapshot` or leaking memory.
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
5. `odin check odin/dashboard_paint -no-entry-point -vet -vet-shadowing -vet-cast -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` -> exit `0`, zero warnings.
6. `python3 -B odin/dashboard_paint/check.py` -> exit `0` (verifies `dashboard_paint` Lean proofs, Quint, oracle, mutant controls, and memory-checked tests after the TI-02 fractional-drawable amendment).

## 8. Completion Criteria & Progress Tracking

- All 6 commands exit `0`; `git diff` touches only `writePaths`; read each target file fresh before editing, verify pre/post hashes against unintended drift, and record complete foreground command outcomes and logs in the worker's own progress notes only.

## Amendment 2026-12-22 (blocked-wave-scope-or-contract, round 1)

Additive contract alignment with Wave 1 `plan-gauge-app-core` (`gauge.MAX_CELLS = 1024`) and progress-gate verification reporting:
1. **Authorized extra writePath**: Added `odin/resident_app/api_test/public_test.odin` to `writePaths` (zero overlap across all 6 active plans).
2. **`MAX_SESSIONS` alignment**: Raise `MAX_SESSIONS :: 1024` in `odin/resident_app/types.odin:30` (matching `gauge.MAX_CELLS = 1024` so Wave 3 `odin/gauge_app/app/main.odin:29` `#assert(gauge.MAX_CELLS == ra.MAX_SESSIONS)` compiles and admitted snapshots up to 1024 cells succeed) and update `odin/resident_app/api_test/public_test.odin:85` (`testing.expect_value(t, ra.MAX_SESSIONS, 1024)`).
3. **Behavioral test reporting**: Report `"kind": "behavioral-test"`, `"exitStatus": 0`, `"testsRun": >0`, `"failureCount": 0` for `odin test odin/dashboard_scene` and `mise run verify:resident-app`, with `authorSelfCheck.verificationGaps: []` once all 4 verification commands pass.

## Progress Log (Step 6 implementation, 2026-12-22)

- Implemented all §1/§3 items: `types.odin` (MAX_QUADS 32768, MAX_LABELS 1024, MAX_SESSIONS 1024, `MAX_IDLE_PUMP_TIMEOUT_MS`, `SETTINGS_MIN_WIDTH/HEIGHT`, `Input.idle_timeout_ms`); `dashboard.odin` (h_focus forwarding + pressed clear, first-mouse `sources_available`, 320pt thresholds, `floor_metrics`, text-key queuing before submission, hidden-control Space skip, `release_attempt` ax detach, Kiro overage clamp, `quad_budget`, `apply_content` single-transfer with sanitized fallback and Agents fallback); `admit.odin` (`admit_source`, `sanitized_projection`, `admit` wrapper); `app.odin` (Scope `admitted_source`/`admitted_revision`, revision-bound live-grouping admission, `pump_timeout`, `.OpenSettings` focus, quiet in_flight flip, panel_keys/overflow clear); `usage.odin` (f64 sum, `usage_enabled(p,0)`); `settings.odin` (label overwrite removed, bounds check); `dashboard_scene/scene.odin` (`replace_source_data` + shared `source_commit`); Lean `Verified.lean`/`Eval.lean` + `replay_test.odin` (`deferredDisplay`, INPUT_INTS 20, EFFECT_INTS 27, `deferred_display_preserves_dirty`).
- Tests: `{300,320}` fixtures; Budget Icon/% label assertions now check the checked state; stale `"$2 / $10"` expectations corrected to `"$2.00 / $10"` (pre-existing, from `usd_short`); f64 boundary tests; new tests in `admit_ready_test.odin`, `usage_keyboard_test.odin`, `scene_test.odin`.
- Verification (logs under `tmp/odin-audit-resolution-20261222/plan-resident-app/`): v1 check ds, v2 test ds (50 tests, 0 fail), v3 check resident_app, v4 `mise run verify:resident-app` VERDICT PASS - all exit 0.
- Pending downstream: formal review, commit.

## Progress Log (Step 6 revision, test-integrity TI-01..TI-05)

- TI-01: `.OpenSettings` now fronts a Live window unless request is Close/Quit (`app.odin` do_poll_report); test `open_settings_fronts_a_live_window_unless_closing`.
- TI-02: removed the pixel-forging `floor_metrics` from `h_draw`; flooring stays only for the scene in `h_resize`; settings page keeps real metrics. Test `fractional_resize_floors_the_scene_without_faulting`. BLOCKER: painting the dashboard at an odd-pixel fractional drawable (960x539.5@2x) still needs `odin/dashboard_paint` (decide.odin metrics_match / paint.odin) to accept floored logical size; outside this plan's writePaths, needs a scope amendment.
- TI-03: restored {300,320} coverage in `general_settings_test.odin`; added the !usage_open hidden/disabled General Space/Return guard in `h_key`; test `hidden_general_buttons_ignore_space_and_return` (also Apply/Agy non-overlap).
- TI-04: `clean_key`/`sanitized_projection` propagate scratch OOM; `admission_grouping` package-private; new tests for catalog pointer identity, live-grouping admission, rejected-offer preservation, reopen fallback + live \n-key switching, dirty-key OOM sweep.
- TI-05: `label_text` guard against saturated slots; P-16 ring-only selected border (`settings_box ring`); tests for Budget labels, saturation, ring, do_next idle/in_flight/overflow clearing, quad_budget, ax_attached release, unfocused->Settings->Back.
- Verification: r2-v1..r2-v4 logs, all exit 0, verify:resident-app VERDICT PASS.

## Amendment 2026-12-22 (blocked-wave-scope-or-contract, round 1) — Wave 3 TI-02 Fractional Drawable Painting

Resolves the Wave 1 (`plan-resident-app`) blocker where painting a real macOS fractional-bounds `960 × 539.5 @ 2x` (`1920 × 1079` drawable) dashboard window through `dp.draw_with_clear` failed `metrics_match` in `odin/dashboard_paint/decide.odin` and `gp.admit` in `odin/dashboard_paint/paint.odin`:
1. **Authorized extra `writePaths`** (disjoint across all 3 active Wave 3 plans; zero `sharedPaths`, zero `artifactRoots`):
   - `odin/dashboard_paint/decide.odin`
   - `odin/dashboard_paint/paint.odin`
   - `odin/dashboard_paint/paint_test.odin`
2. **Additive fractional-drawable contract (`decide.odin:126-131`, `paint.odin:251-259`)**:
   - In `odin/dashboard_paint/decide.odin` (`metrics_match(w, h, scale, mw, mh, ms, pw, ph)`): require `ms == f64(scale)`, finite floor equality `mw >= f64(w) && mw < f64(w) + 1 && mh >= f64(h) && mh < f64(h) + 1`, bounded physical pixels `pw >= 1 && pw <= MAX_AXIS && ph >= 1 && ph <= MAX_AXIS`, and exact drawable pixel agreement `f64(pw) == mw * ms && f64(ph) == mh * ms` (no extra imports needed; rejects `NaN`, `±Inf`, forged pixel counts, `>= 1 pt` logical drift, non-integral `mw * ms` such as `10.5 @ 1x` or `539.25 @ 2x`, and `> MAX_AXIS` while admitting exact 2x half-point macOS drawables such as `960 × 539.5 @ 2x -> 1920 × 1079`).
   - In `odin/dashboard_paint/paint.odin` (`submit`, lines 251–259): in `.Window` mode (`has_frame == true`), set `req.width = f.metrics.width` and `req.height = f.metrics.height` (leaving `.Capture` mode using `f64(vp.w)` / `f64(vp.h)` and **preserving the exact line `scale      = f64(vp.scale),` required by `odin/dashboard_paint/check.py:345` `change-scale` mutant anchor**). Because `gp.admit` (`vendor/gekko/scene_paint/paint.odin:375-396`) checks `m.width == req.width && m.height == req.height && m.scale == req.scale` and `txt.scale_for_target(960.0, 539.5, 1920, 1079) == (2.0, 2.0)`, `dp.draw_with_clear` renders the floored `960 × 539` scene into the real `1920 × 1079` drawable at exact 2x scale with zero `vendor/gekko` changes.
   - Preserve `odin/dashboard_paint/proofs/Verified.lean`, `odin/dashboard_paint/check.py`, `odin/dashboard_paint/hooks.odin`, and `odin/dashboard_paint/hooks_test.odin` untouched.
3. **Required regression tests & verification**:
   - In `odin/dashboard_paint/paint_test.odin`: keep all existing `test_arithmetic_boundaries` assertions (`paint_test.odin:901-902`) intact; add assertions verifying `metrics_match` admits `(960, 539, 2, 960.0, 539.5, 2.0, 1920, 1079)` and `(959, 539, 2, 959.5, 539.5, 2.0, 1919, 1079)`, rejects `(960, 539, 2, 960.0, 539.5, 2.0, 1920, 1078)`, `(960, 539, 2, 960.0, 539.25, 2.0, 1920, 1078)`, `(8192, 8192, 2, 8192.0, 8192.5, 2.0, 16384, 16385)`, and `NaN`/`Inf`, plus an end-to-end fractional-drawable `dp.draw_with_clear` / `h_draw` test verifying a `960 × 539.5 @ 2x` (`1920 × 1079` pixel) frame does not fault in `dashboard_paint` or `resident_app`.
   - Run all 6 verification commands in §7 (including `odin check odin/dashboard_paint -no-entry-point -vet -vet-shadowing -vet-cast -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` and `python3 -B odin/dashboard_paint/check.py`) to exit `0` with `verificationGaps: []`.

### Progress Log: round 3 (TI-02 fractional drawable)

- decide.odin `metrics_match`: admits floored viewport with fractional window metrics when scale matches and pixel extents equal metric*scale within 1..MAX_AXIS.
- paint.odin: Window mode passes `f.metrics.width/height` to gp.Scene; capture keeps viewport; `scale = f64(vp.scale),` anchor kept.
- paint_test.odin: fractional 2x admitted (960x539.5@2x -> 1920x1079) and mismatch/range rejections.
- Gates: ds check, ds test (50), resident_app check, verify:resident-app (PASS), dashboard_paint check exit 0.
- BLOCKED: `python3 -B odin/dashboard_paint/check.py` baseline stages pass but all negative controls fail: `make_tree` in odin/dashboard_paint/check.py does not copy/symlink `odin/dashboard_surface`, which visual_test.odin imports (`../dashboard_surface`). Pre-existing, unrelated to TI-02; check.py is outside writePaths. Needs amendment adding check.py (symlink dashboard_surface in make_tree).

## Amendment 2026-12-22 (blocked-wave-scope-or-contract, round 2) — `dashboard_paint/check.py` `make_tree` `dashboard_surface` Symlink

Resolves the Wave 2 (`plan-resident-app`) blocker where `python3 -B odin/dashboard_paint/check.py` passed all baseline sections (`proof: 4/4`, `model: 30/30`, `pixels: 2/2`, `resources: 2/2`, `smoke: 2/2`) but failed its mutant negative controls because `make_tree` (`odin/dashboard_paint/check.py:280-290`) omitted `odin/dashboard_surface` while `odin/dashboard_paint/visual_test.odin:13` imports `../dashboard_surface`:
1. **Authorized extra `writePath`** (disjoint across all 3 active Wave 3 plans; zero `sharedPaths`, zero `artifactRoots`):
   - `odin/dashboard_paint/check.py`
2. **Exact scoped fix (`odin/dashboard_paint/check.py:280-290`, `make_tree`)**:
   - Add `(base / "odin" / "dashboard_surface").symlink_to(ROOT / "odin" / "dashboard_surface")` alongside the existing `usage_windows` and `vendor` symlinks in `make_tree` (`dashboard_surface` has zero sibling imports outside `core:testing`).
   - Do NOT alter any mutant anchors, negative-control assertions, Lean/Quint stages, or `deps` checks in `check.py`.
3. **Completion & verification**:
   - Re-run all 6 verification commands in §7 (including `odin check odin/dashboard_paint -no-entry-point ...` and `python3 -B odin/dashboard_paint/check.py` -> `VERDICT PASS` with all negative controls passing) to exit `0` with `verificationGaps: []`.
