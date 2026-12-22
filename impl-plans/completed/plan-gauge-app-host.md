# Implementation Plan: `plan-gauge-app-host`

- **planId**: `plan-gauge-app-host`
- **planPath**: `impl-plans/active/plan-gauge-app-host.md`
- **dependsOn**: `[]` *(Prior Wave 1, Wave 2, and Wave 3a dependencies `plan-onboarding`, `plan-login-and-build`, `plan-gauge-app-core`, and `plan-resident-app` are already committed at `97c1418`/`6aa1232`/`2b3e17c` and archived under `impl-plans/completed/`)*
- **designReference**: `design-docs/specs/design-odin-audit-resolution.md` (§2.5, §2.6, §3.2, §3.4, §3.5, §4)
- **writePaths**:
  - `odin/gauge_app/app/main.odin`
  - `odin/gauge_app/app/limits.odin`
  - `odin/gauge_app/app/order.odin`
  - `odin/gauge_app/app/prefs.odin`
  - `odin/gauge_app/app/sources.odin`
  - `odin/gauge_app/app/usage.odin`
  - `odin/gauge_app/app/finder.odin`
  - `odin/gauge_app/app/login_darwin.odin`
  - `odin/gauge_app/app/login_test.odin`
  - `odin/gauge_app/app/budget_fixture_test.odin`
  - `odin/gauge_app/app/budget_replay_test.odin`
  - `odin/gauge_app/app/finder_test.odin`
  - `odin/gauge_app/app/g2_smoke_test.odin`
  - `odin/gauge_app/app/general_test.odin`
  - `odin/gauge_app/app/intent_test.odin`
  - `odin/gauge_app/app/limits_test.odin`
  - `odin/gauge_app/app/observed_usage_test.odin`
  - `odin/gauge_app/app/prefs_test.odin`
  - `odin/gauge_app/app/settings_persist_native_test.odin`
  - `odin/gauge_app/app/usage_test.odin`
- **sharedPaths**:
  - `mise.toml` *(Amendment 2026-12-23 round 1: add `-define:ODIN_TEST_INLINE=true` to `mise.toml:377` inside `[tasks."verify:menu-usage"]` only; touch no other lines in `mise.toml`)*

## 1. Intent & Context

Integrate all Wave 1–3 host-level fixes, zero-copy 2-slot `Projection` consumption, off-UI I/O, independent provider quota publication, durability/security hardening, and Tray/Settings lifecycle fixes in `odin/gauge_app/app`:
- **B-01 / P-04 / P-11 (2-slot pointer integration, `W3-HOST-SLOT-SETTLE`)**: Update `app/main.odin` to consume `gauge.step_ptr` (stepping a local candidate copy `st := c.state` on `Edit_Query`/`Edit_Display` before `persist_candidate` and stepping `&c.state` in place for non-edit events), settle slot ownership via `gauge.worker_settle(&c.worker, eff)` (which promotes `eff.retain_slot` `Pending_Completion -> Retained` via `worker_retain_slot` and releases `eff.release_slot -> Free` via `worker_release_slot`, strictly before any queued `eff.dispatch`), and read `c.state.last_projection` via pointer (zero ~640 KiB copies on `do_step`).
- **P-05 & QUOTA-INDEPENDENT-PUBLICATION (Zero main-thread disk I/O + independent quota channel + committed Codex log quota handoff)**:
  - Wire `ob.recheck_config` into `c.worker.recheck` callback so automatic-session recheck runs on the spend worker thread (removing synchronous `recheck_config` from `execute_effects` on the UI thread!).
  - Implement a dedicated lightweight coalesced off-UI **limits-reader thread** owned by `Ctx` (single coalesced `limits_pending` flag, `in_flight` atomic/mutex state, single `Limits_Result` completion mailbox, sleeping on a condvar, joined cleanly on shutdown) with strict pre-I/O authorization (`W3-LIMITS-READ-AUTHORIZATION`): BEFORE calling `ob.recheck_limits` or any `open`/`fstat`/`read`, require a nonempty, explicitly supplied or setup-approved limits path (`file != "" && c.cfg.limits_explicit`, preserving `odin/gauge_app/quota.md:5–8` and `odin/gauge_app/app/limits.odin:105–110`). When `file == "" || !c.cfg.limits_explicit`, perform zero file reads and store `Limits_Result{valid = false}` (publishing no file quota). When authorized, automatic sessions additionally enforce `ob.recheck_limits` before `open(.NOFOLLOW|.NONBLOCK|.CLOEXEC)` + `fstat` + `EINTR` read + pure off-UI JSON parse (explicit CLI sessions bypass `recheck_limits`). (No wake API is needed: while `limits_worker` is in flight or pending, `app_next` keeps `ra.Input.idle_timeout_ms = 0` so `resident_app` pumps at `16 ms`.)
  - Preserve per-provider cached observation metadata & live publication-clock reprojection (`W3-LIMITS-PUBLICATION-CLOCK`): `Limits_Result` and `c.cached_limits` preserve per-provider `observed_present: [5]bool` and `observed_at: [5]i64` alongside parsed windows, credits, and reset Unix seconds (not pre-baked `tm.Provider.status` plus Codex-only timestamp). On every publication (including while a reread is pending or when an aged completion sits in the mailbox), recompute eligibility (`gauge.quota_pick(now_secs, true, observed_at[i], false, 0) == .Cache`), 300-second age staleness (`i128(now_secs) - i128(observed_at[i]) > 300`), window reset expiry (`reset <= now_secs`), credit reset expiry (`credits.enabled && credits.reset.present && credits.reset.at.secs <= now_secs`), and local timezone offsets (`localtime_r`) for ALL 5 providers against live publication `now_secs` BEFORE `merge_codex`.
  - Trigger coalesced off-UI limits reads on: (1) startup (publishes while spend is `Loading` or `Error`), (2) display edits (`Edit_Display` / chart / cost toggles — immediately re-projects cached limits and queues off-UI re-read to observe rewritten files), and (3) periodic / minute-boundary ticks (also republishing countdowns/staleness on minute boundaries).
  - Handle `Result.codex_quota_committed`: on any live, uncanceled, current-epoch completion with `r.codex_quota_committed == true` and `r.codex_binding_key == current_binding`, unconditionally replace `c.cached_codex_quota = r.codex_quota` (whether present OR empty after same-path rotation, and whether spend outcome is `.Ok` or `.Err`!). On failed (`codex_quota_committed == false`), canceled, stale-epoch, or binding-mismatched completions, preserve `c.cached_codex_quota`. On `Edit_Query` / `Change Sources` changing enabled sources, immediately clear `c.cached_codex_quota = {}` and `c.cached_codex_binding = 0`.
  - Populate provider quotas in EVERY spend state (`.Loading`, `.Error`, `.Canceled`, `.Ready`) evaluated against current wall time (`now_secs`), NEVER stale `proj.now_secs`.
- **B-15 & `limits.odin`**: Clamp `usedPercent > 100` to `100` used / `0` remaining (`limits.odin:64`); track `codex_cache_observed` separately from merged `b.codex_observed` in `merge_codex` (`limits.odin:148-150`) so fresh log windows clear expired-window `.Stale` while preserving `.Stale` if `credits.enabled` and cached credit balance itself is independently expired (`now - codex_cache_observed > 300`).
- **Local reset times (`main.odin:320`, `limits.odin:71,86,158`)**: Resolve local timezone offset per instant (`localtime_r` / `tm_gmtoff`) for `now` and each reset instant instead of hardcoding `0` UTC.
- **B-04 (`order.odin:33-43`, `prefs.odin`, `limits.odin`)**: Atomic counter + PID temp filename retry loop on `EEXIST`, `EINTR` + short-read/write loops, `fsync(dir)` after `renameat`, and `group_other` permission rejection on `read_order` / `read_record`.
- **B-14 (`main.odin:851-911`)**: Add `.CLOEXEC` to all `open`/`openat` in `acquire_lock`, `O_NOFOLLOW` traversal, free `os.File_Info` returned by `os.lstat`, eliminate `make_directory_all` -> `fchmod(0700)` TOCTOU window.
- **B-03 & F-02 (`sources.odin:43-53`, `prefs.odin`)**: Remove manual `res.session != c.session` workaround and use `ob.destroy_result(&res)` cleanly. Preserve the exact 10-byte `settings-v1` wire format (`PREFS_LEN :: 10`, `PREFS_VERSION :: 1`). In `handle_sources_request` (`.Ready` branch BEFORE `gauge.destroy_config(&res.config)`), compute `next_saved := gauge.enable_newly_configured(c.saved, c.configured_mask, gauge.configured_mask(&res.config))`; when `prefs_differ(c.saved, next_saved)`: if `!c.prefs_blocked && save_prefs(c.state_fd, next_saved)`, update `c.saved = next_saved`; otherwise do not overwrite an unreadable record and flag `durability_uncertain` so `SOURCES_SAVED_UNSURE` is displayed.
- **Low #6 (`login_darwin.odin:170-178`, `login_test.odin`)**: Fix `sm_real` so paths `>= PATH_MAX` fail closed instead of silently truncating, with regression tests in `login_test.odin` verifying `sm_real` rejects `>= PATH_MAX` and `login_request` returns readback `rb` on `got != rb` mismatch.
- **Tray > Settings & app lifecycle (`main.odin`, `intent_test.odin`, `W3-PANEL-CLOSING-ACTIVE`)**:
  - Pass `v: ra.View = {}` (default parameter so ~60 existing 2-argument test call sites stay clean while `app_next` passes `v`) into `apply_intent` / `.OpenSettings` handling (matching `Wave3HandoffDesign.lean:256-318`) so `.OpenSettings` ALWAYS sets `c.panel_attempt = v.attempt` when `v.phase == .Live` and resets `c.panel_attempt = 0` when `v.phase != .Live` (including `Closing` and `Idle`) — **even when `c.panel.active` is already `true`** — while preserving unapplied draft edits (never calling `gauge.panel_open` when already active) and refreshing login status (`main.odin:418,444-455,812-814`). Also reset `c.panel_attempt = 0` whenever `!c.panel.active` (e.g., inside `apply_panel_key`'s `defer` when Back/Escape closes the panel).
  - In `app_next` (`main.odin:648-658`), discard panel & draft ONLY when `c.panel.active && c.panel_attempt != 0 && ((v.closed_attempt != 0 && v.closed_attempt == c.panel_attempt) || v.phase == .Idle || (v.phase == .Live && v.attempt != 0 && v.attempt != c.panel_attempt))` — **NOT on bare `v.phase == .Closing` before `windowClosed`** — because the close-discard block runs BEFORE pending intents; leaving bare `v.phase != .Live` would wipe an active draft on `.Closing` before a same-turn or later-turn `.OpenSettings` can detach it! Ordinary owning closes (`v.closed_attempt == c.panel_attempt`, or reaching `.Idle`, or attempt advance on `.Live`) still discard the panel and draft cleanly when no fresh `.OpenSettings` occurred.
  - Update BOTH `odin/gauge_app/app/intent_test.odin:112` AND `odin/gauge_app/app/intent_test.odin:276` (`intent_reopen_during_close_shows_fresh_panel`) to pass `closed_attempt = 7` for ordinary owning-close discard assertions alongside the new active-draft `Closing` + `.OpenSettings` survival case.
  - When Settings is already active in `.Live`, `.OpenSettings` refreshes login status, keeps `panel_attempt == v.attempt`, and focuses without zeroing unapplied edits (`main.odin:453`).
  - Reset `history_days = 0` consistently on fresh window reopen (`review-dashboard` #16).
  - Store fatal exit reason on `Ctx`, print sanitized error, and exit with status `1` on internal fatal stops (`review-app` B10).
  - Signal worker stop in `app_observe` immediately when `ev.view.quitting` is true (`review-app` B11).
  - Cancel superseded running scan when `history_days` changes without showing `.Canceled` (`review-app` P5).
  - Compute `binding_key` only on dispatch (stop hashing every `do_step`, `review-app` P7).
  - Gate `mem.Tracking_Allocator` behind build config (enabled in debug/tests via `-define:GAUGE_TRACK_MEMORY=true` or `ODIN_DEBUG`/`ODIN_TEST`, disabled in `-o:speed` release production; `P-10`/`P8`).
  - Pass `observe = nil` in production when no observer is needed (or keep lightweight `quitting` hook only), and populate `ra.Input.idle_timeout_ms` (from `app_next`): return `0` (`16 ms`) whenever `v.phase != .Idle` OR `c.state.busy` OR `limits_worker_in_flight(&c.limits_worker)` (`pending || running || has_result`); ONLY when `v.phase == .Idle && !c.state.busy && !limits_worker_in_flight(&c.limits_worker)`, set `out.idle_timeout_ms` to the milliseconds until the next refresh/minute deadline clamped to `[16, 1000]`.

## 2. Explicit Non-Goals & Forbidden Edits

- Do NOT edit `odin/gauge_app/*.odin` (completed in Wave 2 `plan-gauge-app-core` at `6aa1232`), `odin/resident_app/` (completed in Wave 3a `plan-resident-app` at `2b3e17c`), `tests/login/Login.lean` (completed in Wave 1 `plan-login-and-build` at `97c1418`), `vendor/gekko/`, or any part of `mise.toml` outside the single authorized line `mise.toml:377` (`Amendment 2026-12-23 round 1`).
- **Frozen `resident_app` General-button boundary (`W3-HOST-GENERAL-TAB-SCOPE`)**: Do NOT attempt to skip hidden General buttons in `odin/gauge_app/app/main.odin:504-524` Tab traversal — completed `odin/resident_app` (`dashboard.odin:906-913`, `usage.odin:119-135`) already guards zero-bounds General Space/Return/click activation, `ra.View`/`ra.Panel_Key` expose no viewport bounds, and `main.odin:504-524` MUST preserve full Tab traversal across `GENERAL_COST..last_general` (including disabled `GENERAL_REFRESH` and `GENERAL_LOGIN`) required by `general_test.odin:98-128` (`general_keyboard_travel_and_activation`) and `finder_test.odin:103-131` (`finder_sources_keyboard_and_pointer_routes`).
- Do NOT alter the 10-byte `settings-v1` wire format (`PREFS_LEN :: 10`, `PREFS_VERSION :: 1`).
- Keep synchronous `fsync` on Settings writes (`review-app` P6 intentional durability contract).

## 3. Exact File-Level Changes & Contracts

1. **Off-UI Coalesced Limits Reader (`odin/gauge_app/app/limits.odin`, `main.odin`)**:
   - Define `Limits_Result` preserving per-provider observation metadata (`valid: bool`, `observed_present: [5]bool`, `observed_at: [5]i64`, and parsed per-provider windows/credits/reset Unix seconds `[5]tm.Provider` with raw normalized values — where `codex_cache_observed` is `observed_at[int(tm.ProviderKey.Codex)]` when Codex is present and eligible). Define `Limits_Worker` struct owned by `Ctx` with mutex, condvar, `pending: bool`, `running: bool`, `shutdown: bool`, `has_result: bool`, `result: Limits_Result`.
   - `limits_worker_request(&c.limits_worker)` sets `pending = true` and signals condvar (O(1), coalesced, never blocks UI); `limits_worker_in_flight(&c.limits_worker)` returns `pending || running || has_result`.
   - Worker thread read sequence (`W3-LIMITS-READ-AUTHORIZATION`): (1) FIRST check `file != "" && limits_explicit` (`odin/gauge_app/quota.md:5–8`, `limits.odin:105–110`); if false, perform ZERO file I/O and ZERO `recheck_limits` calls, store `Limits_Result{valid = false}`, and set `has_result = true`. (2) If `automatic`, run `ob.recheck_limits`; on failure store `Limits_Result{valid = false}`. (3) Otherwise `open(.NOFOLLOW|.NONBLOCK|.CLOEXEC)`, `fstat`, `EINTR` read loop, and pure off-UI JSON parse (validating structure, duplicate window kinds, `observedAt`, clamping `usedPercent > 100` to `100`/`0`, storing `observed_present[i]`, `observed_at[i]`, and raw parsed windows/credits/reset Unix seconds without collapsing per-provider age/eligibility at decode time), then store `result` and set `has_result = true`.
   - Main-thread live-clock reprojection (`W3-LIMITS-PUBLICATION-CLOCK`): pure in-memory helper `project_cached_limits(cache: ^Limits_Result, now_secs: i64, b: ^Bank)` iterates all 5 providers against live publication wall time `now_secs` (sampled via host helper `ctx_now_secs(c: ^Ctx) -> i64`, which returns `c.worker.fixed_secs` when `c.worker.fixed_now` is true as the test clock seam and real wall-clock Unix seconds in production — never stale `proj.now_secs`) BEFORE `merge_codex`: rejecting `!cache.valid || !observed_present[i] || gauge.quota_pick(now_secs, true, observed_at[i], false, 0) != .Cache` as `.Unavailable`, setting `.Stale` when `i128(now_secs) - i128(observed_at[i]) > 300`, any present window has `reset <= now_secs`, or `credits.enabled && credits.reset.present && credits.reset.at.secs <= now_secs`, and populating local `localtime_r` offsets for every reset instant. Keep `decode_limits` compatible with existing unit tests by delegating to the shared raw parse + live projection helpers.
   - `destroy` joins `limits_worker` cleanly alongside `c.worker` before freeing `Ctx` resources (and update `g2_smoke_test.odin` to initialize, start, and cleanly stop/join `c.limits_worker` alongside `c.worker`).
2. **Local Timezone Offset Helper (`odin/gauge_app/app/limits.odin`, `main.odin`)**:
   - Add Darwin POSIX `localtime_r(&t, &tm_val)` helper extracting `i32(tm_val.tm_gmtoff)` (validated within `-86399..=86399`, defaulting safely to `0` on out-of-range error) and apply it independently to `now_offset` and every reset `Stamp.offset`.
3. **Hardened Atomic File Persistence, Lock & Login (`odin/gauge_app/app/order.odin`, `prefs.odin`, `usage.odin`, `sources.odin`, `login_darwin.odin`, `main.odin`)**:
   - Update `write_setting` (`order.odin:33-43`): atomic counter `sync.atomic_add(&setting_tmp_counter, 1)`, loop on `EEXIST` with `.%s-%d-%d`, `EINTR`/short-write loop, `fsync(fd)`, `renameat`, `fsync(dirfd)`.
   - Update `read_order` / `read_record`: `EINTR`/short-read loop and reject `group_other` permissions (`mode & 0o077 != 0`), preserving exact `PREFS_LEN :: 10` / `PREFS_VERSION :: 1` validation.
   - Update `handle_sources_request` (`sources.odin:45-53`): before `gauge.destroy_config(&res.config)`, call `gauge.enable_newly_configured(c.saved, c.configured_mask, gauge.configured_mask(&res.config))` and persist via `save_prefs` when `prefs_differ` and `!c.prefs_blocked` (flagging `durability_uncertain` on write failure or blocked record).
   - Update `acquire_lock` (`main.odin:851-911`): `.CLOEXEC` on all `open`/`openat`, `O_NOFOLLOW` traversal, `defer os.file_info_delete(fi, a)` on `os.lstat`, atomic `0700` dir creation/verification.
   - Update `sm_real` (`odin/gauge_app/app/login_darwin.odin:169-178`): relax `@(private = "file")` to package-private (`@(private = "package")` or package-visible) so `login_test.odin` can unit-test it directly, and detect paths `>= PATH_MAX` (or `realpath` failure) to fail closed instead of silently truncating.
4. **Full Coordinator & Lifecycle Integration (`odin/gauge_app/app/main.odin`, `sources.odin`)**:
   - Wire `gauge.step_ptr` (with local candidate staging on `is_edit` in `do_step`), `gauge.worker_settle(&c.worker, eff)` strictly before queued `eff.dispatch`, `c.worker.recheck`, `limits_worker`, `ctx_now_secs`, `codex_quota_committed` empty/present cache replacement, source-binding invalidation, `apply_intent(..., v: ra.View = {})` + `panel_attempt` reset on `!c.panel.active` and non-Live `.OpenSettings` + owning-attempt close guard, fatal exit code `1`, `history_days` supersede-cancel, and `ra.Input.idle_timeout_ms` (`0` while active/busy/limits-in-flight; deadline-bounded `[16, 1000]` when fully idle).

## 4. Existing Patterns to Imitate

- `odin/gauge_app/onboarding/store.odin:348` for `fsync(dir)` durability.
- `odin/gauge_app/worker.odin` for pthread condvar + atomic stop/ready signaling and clean join.
- `odin/gauge_app/app/limits_test.odin` and `usage_test.odin` for synthetic host tests.

## 5. Key Pitfalls & Invariants

- **Zero main-thread disk I/O**: After this plan, `app_next`, `build_snapshot`, `fill_ready`, and `execute_effects` MUST NOT perform any `open`/`openat`/`stat`/`read` for logs or `rate_limits`! (Only explicit user Settings save commits still perform atomic `write_setting`.)
- **2-slot settlement & `do_step` `is_edit` commit-before-apply staging (`W3-HOST-SLOT-SETTLE`, `odin/gauge_app/worker.odin:218-224`, `main.odin:145-223`)**:
  - Call `gauge.worker_settle(&c.worker, eff)` (NOT bare `gauge.worker_release_slot`) strictly BEFORE any queued `eff.dispatch`, so `eff.retain_slot` promotes `Pending_Completion -> Retained` before `eff.release_slot` returns to `Free`.
  - In `do_step` on `Edit_Query` / `Edit_Display` (`is_edit`), do NOT step `&c.state` in place before `persist_candidate(c, saved_next)`! Because `State.last_projection` is now a `^Projection` pointer (~350-byte `State`), step a local candidate copy (`st := c.state; eff := gauge.step_ptr(&st, &ev)`) and assign `c.state = st` ONLY after `persist_candidate(c, saved_next)` succeeds (or when `st.stopping` latches on epoch exhaustion), preserving `persist_candidate`'s `usage_record(c.state.settings)` comparison and keeping `c.state` intact on save failure (`prefs_test.odin:128-158`). Non-edit events step `&c.state` in place.
- **Pre-I/O explicit limits-path authorization (`W3-LIMITS-READ-AUTHORIZATION`)**: `Limits_Worker` MUST check `file != "" && limits_explicit` BEFORE `ob.recheck_limits` or any `open`/`fstat`/`read` so a synthesized default path (`limits_explicit == false`) performs zero file reads and publishes no file quota even when a readable limits file exists on disk.
- **Per-provider live publication clock (`W3-LIMITS-PUBLICATION-CLOCK`)**: Never rely on decode-time `Provider.status` during cached reprojection; always recompute eligibility, 300-second age staleness, window/credit reset expiry, and local reset offsets from cached per-provider `observed_at[i]` against live publication `now_secs` (`ctx_now_secs(c)`) before `merge_codex` so every provider ages to `.Stale` at `age == 301` even while a reread is pending.
- **Existing test-harness seams (`W3-HOST-TEST-HARNESS-AND-CLOSING-PITFALLS`)**:
  - `g2_smoke_test.odin` (`g2_live_close_reopen_quit`, lines 325-395) sets `c.worker.fixed_now = true`, `c.worker.fixed_secs = g.fixed_noon`, writes `rate-limits.json` at `fixed_noon`, and starts `c.worker` directly without `run_session`. Sample host publication time via `ctx_now_secs(c)` (honoring `c.worker.fixed_now` in tests, real wall time in production) and initialize, start, and cleanly stop/join `c.limits_worker` alongside `c.worker` in `g2_smoke_test.odin` (do NOT keep synchronous disk I/O in `build_snapshot` or `fill_ready`).
  - `usage_test.odin:357-396` (`usage_budget_icon_journey`) calls `build_snapshot` directly without starting `Limits_Worker` and must seed `c.cached_limits` via `Limits_Worker` or the raw parse helper instead of expecting synchronous disk reads in `build_snapshot`. Update direct `State.last_projection` / `Result.projection` pointer sites in `intent_test.odin:188,250,393,436,483` and `usage_test.odin:363-364`.
- **Frozen `resident_app` General Tab traversal (`W3-HOST-GENERAL-TAB-SCOPE`)**: Keep `main.odin:504-524` traversing all General buttons (`GENERAL_COST..last_general`, including disabled `GENERAL_REFRESH` and `GENERAL_LOGIN`) so `general_test.odin:98-128` and `finder_test.odin:103-131` pass; zero-bounds Space/Return/click guarding already lives in completed `odin/resident_app/dashboard.odin:906-913` and `usage.odin:119-135`.
- **Same-path rotation with spend `.Err`**: Explicitly test caching Codex quota -> rotating same-path log to quota-free file with unpriced billable row -> spend returns `.Err` with `codex_quota_committed == true` and empty `codex_quota` -> `c.cached_codex_quota` MUST be cleared!
- **Independent credit expiry**: Test fresh Codex log replacing expired cached windows while cached credit balance is fresh (clears `.Stale` -> `.Ok`) vs while cached credit balance is >300s old (preserves `.Stale`!).
- **`W3-PANEL-CLOSING-ACTIVE` `app_next` discard ordering (`main.odin:648-670`, `intent_test.odin:112,276`)**: The close-discard block in `app_next` runs BEFORE pending intents are drained. Do NOT discard on bare `v.phase == .Closing` (before `windowClosed`); discard only when `c.panel.active && c.panel_attempt != 0 && ((v.closed_attempt != 0 && v.closed_attempt == c.panel_attempt) || v.phase == .Idle || (v.phase == .Live && v.attempt != 0 && v.attempt != c.panel_attempt))`. Give `apply_intent` a default parameter (`v: ra.View = {}`) so existing 2-argument test callers stay clean while `app_next` passes `v`, ensuring `.OpenSettings` sets `panel_attempt = v.attempt` on `.Live` and `0` on non-`.Live` even when `c.panel.active` is already `true`; reset `c.panel_attempt = 0` whenever `!c.panel.active` (e.g., inside `apply_panel_key`'s `defer` for Back/Escape); and update BOTH `intent_test.odin:112` AND `intent_test.odin:276` to pass `closed_attempt = 7` for ordinary owning-close discard assertions alongside the new active-draft `Closing` + `.OpenSettings` survival test.
- **Shutdown order**: Join BOTH `c.worker` and `c.limits_worker` BEFORE releasing banks, config, session, or lock.

## 6. Test Cases to Add

- `write_setting` with pre-planted `.settings-v1-<pid>` file -> succeeds via counter retry without `EEXIST`; `read_order`/`read_record` on `0644` group/other-readable file -> rejected; `settings-v1` remains strictly 10 bytes v1 (version 2 still rejected as `.Invalid`).
- `handle_sources_request` / `prefs_test.odin`: adding Antigravity when `{Claude, Codex}` was configured and `Codex` was disabled -> persists 10-byte `settings-v1` with `{Claude, Antigravity}` enabled (keeping `Codex` off); when `prefs_blocked = true` -> does not overwrite unreadable `settings-v1` and flags `SOURCES_SAVED_UNSURE`.
- `login_test.odin`: `sm_real` given path of length `>= PATH_MAX` -> fails closed without truncation; fake adapter returning `set = On, get = Off` -> returns unconfirmed with readback `Off`.
- `app_next` `ra.Input.idle_timeout_ms`: returns `0` when `v.phase != .Idle` or `c.state.busy` or `limits_worker_in_flight`; returns deadline-bounded value in `[16, 1000]` when fully idle.
- `acquire_lock` -> FD has `FD_CLOEXEC`, symlink parent rejected, zero `File_Info` leaks under `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
- Local reset time at non-UTC offset -> `Stamp.offset` matches `localtime_r` `tm_gmtoff` for both `now` and reset instant across DST.
- Provider quotas in `.Loading` and `.Error` states -> limits file publishes immediately while spend stays Loading/Error; rewritten limits file observed after display toggle even with 600s spend interval.
- Finder explicit-vs-implicit authorization through production `Limits_Worker` (`W3-LIMITS-READ-AUTHORIZATION`, `finder_test.odin:56–85` in both checked and speed modes via `mise run verify:finder`) -> readable fixture at nonempty path with `limits_explicit == false` performs zero reads and produces `!b.snap.tray.response_present` through worker request, completion, and publication; authorizing the same path with `limits_explicit == true` reads and publishes valid file quota.
- Live publication-clock staleness crossing 300s without new worker completion (`W3-LIMITS-PUBLICATION-CLOCK`) -> Claude observation at second `700` with no reset decoded at `1000` publishes `.Ok` at `now_secs = 1000` (age `300`) and `.Stale` at `now_secs = 1001` (age `301`) using the SAME cached `Limits_Result` with NO new worker completion and unchanged spend status; also verify future-dated eligibility (`at > now_secs + 60` -> `.Unavailable`) and reset expiry (`reset <= now_secs` -> `.Stale`) across cached reprojection before `merge_codex`.
- Committed Codex log quota with no limits file and unpriced spend `.Err` -> Codex quota visible alongside spend error; same-path rotation to quota-free file + spend `.Err` -> clears old Codex quota; failed/rolled-back scan -> preserves prior cache; disabling Codex -> immediately clears cached Codex quota.
- `merge_codex` -> expired cache window + fresh log + fresh credit = `.Ok`; fresh log + >300s expired credit = `.Stale`; `usedPercent = 120` -> clamped to `100` used / `0` remaining.
- Tray > Settings (`W3-PANEL-CLOSING-ACTIVE`):
  - Open Settings -> Back -> close window -> Tray > Settings opens Settings (not dashboard).
  - Inactive Settings -> `.OpenSettings` during `Closing` -> `windowClosed` -> Settings survives and opens on next Live window.
  - Active Settings with unapplied draft edits -> `Closing` -> repeated `.OpenSettings` -> `panel_attempt` resets to `0`, draft preserved, `windowClosed` does NOT wipe panel or draft, next Live attempt claims the panel with draft intact.
  - Ordinary owning close control: active Settings with unapplied draft edits -> `Closing` -> `windowClosed` (NO repeated `.OpenSettings`) -> panel & draft discarded cleanly (`panel.active == false`, `panel_attempt == 0`).
  - `.OpenSettings` while Settings active in `.Live` -> keeps unapplied edits and refreshes login status.
- Fatal internal error -> returns exit code `1` with sanitized message.

## 7. Verification Commands & Expected Evidence

Run in foreground from repository root (all host gates now run cleanly together!):
1. `odin check odin/gauge_app/app -vet -vet-shadowing -vet-cast -collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap` -> exit `0`, zero warnings.
2. `mise run verify:gauge-app` -> exit `0` (passes Lean `Verified.lean` + `PackedIdentity.lean`, Quint + TLC, replay, `deps.py`, and debug + speed `gauge_app` & `gauge_app/app` tests).
3. `mise run verify:codex-quota` -> exit `0`.
4. `mise run verify:login` -> exit `0` (verifies `login_darwin.odin` + `login_test.odin` + Wave 1 `tests/login/Login.lean` in debug & speed modes).
5. `mise run verify:finder` -> exit `0`.
6. `mise run verify:dashboard-panels` -> exit `0`.
7. `mise run verify:menu-usage` -> exit `0`.
8. `mise run verify:settings-clarity` -> exit `0`.
9. `mise run verify:settings-persistence` -> exit `0`.

## 8. Completion Criteria & Progress Tracking

- All 9 verification commands exit `0`; `git diff` touches only `writePaths` and `sharedPaths` (`mise.toml:377` only); read each target file fresh before editing, verify pre/post hashes against unintended drift, and record complete foreground command outcomes and logs in the worker's own progress notes only.

## Amendment 2026-12-23 (blocked-wave-scope-or-contract, round 1)

- **Blocker resolved**: `mise run verify:menu-usage` exited `1` because `resident_app.open_settings_fronts_a_live_window_unless_closing` (`odin/resident_app/usage_keyboard_test.odin:430`) failed with `expected fake.counts[.Front] to be 2, got 1`.
- **Root cause**: `odin/resident_app/app.odin:405` and `odin/resident_app/usage_keyboard_test.odin:401-444` are correct and remain frozen. `vendor/gekko/window/appkit.odin:107` (`win.request_focus`) requires `NS.Thread.isMainThreadStatic()`. Every other `odin test odin/resident_app` invocation (`odin/resident_app/check.py:52`, `mise.toml:161,428,434`) passes `-define:ODIN_TEST_INLINE=true`, whereas `mise.toml:377` inside `[tasks."verify:menu-usage"]` omitted `-define:ODIN_TEST_INLINE=true`, running `resident_journeys` on a worker thread. Verified in foreground: adding `-define:ODIN_TEST_INLINE=true` to the exact `mise.toml:377` command runs all 40 `resident_app` tests on the main thread and exits `0` (`Finished 40 tests in 9.910777s. All tests were successful.`).
- **Authorized bounded change**: Authorize `mise.toml` in `sharedPaths` (strictly serialized before `plan-ci-lean-inventory` via `dependsOn: ["plan-gauge-app-host"]`, zero same-level write clash) solely to add `-define:ODIN_TEST_INLINE=true` to the `odin test odin/resident_app` command at `mise.toml:377` in `[tasks."verify:menu-usage"]`. Do NOT edit `odin/resident_app/` or any other task in `mise.toml`.
- **Resume criterion**: Add `-define:ODIN_TEST_INLINE=true` at `mise.toml:377`, re-run `mise run verify:menu-usage` (and verify all 9 gates pass cleanly on the final tree with zero `verificationGaps`).

## 9. Progress Log (Step 6 implementation, 2026-12-22)

Status: implementation complete in `writePaths`; 8 of 9 verification commands exit `0`; `mise run verify:menu-usage` is blocked by a failing frozen `resident_app` unit test (see Blockers).

Implemented
- `main.odin`: `gauge.step_ptr` with local candidate staging on edits (`finish_step` shared tail); `gauge.worker_settle` strictly before `dispatch`; `c.worker.recheck = worker_recheck` (recheck off the UI thread); binding hash only for dispatching events; `adopt_codex_quota` (committed present/empty handoff, preserved on failed/canceled/stale/foreign-binding); cache clear on enabled-mask change; limits requests on Start, display/query edits and minute boundaries; `ctx_now_secs`; `apply_intent(..., v: ra.View = {})` with `panel_attempt` reset (`W3-PANEL-CLOSING-ACTIVE`), `panel_open_or_refresh`, owning-close discard guard; `history_days` reset on fresh window and quiet supersede-cancel; `fatal` reason + exit 1; `app_observe` early worker stop on quitting; `TRACK_MEMORY` gating; `idle_timeout_ms`; hardened `acquire_lock` (CLOEXEC, one-step 0700 creation, no `File_Info` leak).
- `limits.odin`: `Limits_Result`/`parse_limits`/`project_limits` (live-clock reprojection, local offsets via `localtime_r`), usedPercent>100 clamp, `limits_read` (pre-I/O explicit-path guard), coalesced `Limits_Worker` thread, `publish_limits` in every spend state, independent credit expiry in `merge_codex`.
- `order.odin`/`prefs.odin`: unique temp names (pid + atomic counter, retry on `EEXIST`), EINTR/short read+write loops, `fsync(dir)` after `renameat`, group/other record rejection (settings record is 10-byte settings-v1, unchanged).
- `sources.odin`: `ob.destroy_result`, `enable_new_sources` (`gauge.enable_newly_configured`, unreadable record never overwritten).
- `login_darwin.odin`: `sm_real` fails closed for `>= PATH_MAX`, package-visible for tests.
- Tests updated/added in `intent_test`, `limits_test`, `prefs_test`, `login_test`, `finder_test`, `usage_test`, `observed_usage_test`, `g2_smoke_test`, `settings_persist_native_test`.

Verification (logs under `tmp/odin-audit-resolution-20261222/plan-gauge-app-host/`)
- `odin check odin/gauge_app/app ...` exit 0; `verify:gauge-app`, `verify:codex-quota`, `verify:login`, `verify:finder`, `verify:dashboard-panels`, `verify:settings-clarity`, `verify:settings-persistence` exit 0.
- `verify:menu-usage` exit 1: `resident_app.open_settings_fronts_a_live_window_unless_closing` (frozen `odin/resident_app/usage_keyboard_test.odin:430`) fails deterministically in an unmodified, independent package (resident_app has no diff and does not import gauge_app/app); every other stage of the gate passes (`menu-usage-without-resident-unit.log`, exit 0).

Blockers / residual
- `odin/resident_app` is frozen (Wave 3a). Needs a checkpoint amendment: fix or re-baseline `open_settings_fronts_a_live_window_unless_closing`.
- `budget_fixture_session_release` (resident_app) does not drop `Scope.admitted_source`; `settings_persist_native_test.odin` releases it itself as a test-local workaround.

### Amendment 2026-12-23 round 1 progress

Added `-define:ODIN_TEST_INLINE=true` to the resident_app test line in `mise.toml:377` (verify:menu-usage). `mise run verify:menu-usage` now exits 0 (40 resident_app tests pass). Log: tmp/odin-audit-resolution-20261222/plan-gauge-app-host/verify-menu-usage-r2.log
