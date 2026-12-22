# Implementation Plan: `plan-gauge-app-host`

- **planId**: `plan-gauge-app-host`
- **planPath**: `impl-plans/active/plan-gauge-app-host.md`
- **dependsOn**: `["plan-resident-app"]` *(Prior Wave 1 & Wave 2 dependencies `plan-onboarding`, `plan-login-and-build`, `plan-gauge-app-core` are already committed at `97c1418`/`6aa1232` and archived under `impl-plans/completed/`)*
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
- **sharedPaths**: `[]`

## 1. Intent & Context

Integrate all Wave 1–3 host-level fixes, zero-copy 2-slot `Projection` consumption, off-UI I/O, independent provider quota publication, durability/security hardening, and Tray/Settings lifecycle fixes in `odin/gauge_app/app`:
- **B-01 / P-04 / P-11 (2-slot pointer integration)**: Update `app/main.odin` to consume `gauge.step_ptr(&c.state, &ev)`, release slots via `gauge.worker_release_slot(&c.worker, eff.release_slot)` strictly before queued redispatch, and read `c.state.last_projection` via pointer (zero ~640 KiB copies on `do_step`).
- **P-05 & QUOTA-INDEPENDENT-PUBLICATION (Zero main-thread disk I/O + independent quota channel + committed Codex log quota handoff)**:
  - Wire `ob.recheck_config` into `c.worker.recheck` callback so automatic-session recheck runs on the spend worker thread (removing synchronous `recheck_config` from `execute_effects` on the UI thread!).
  - Implement a dedicated lightweight coalesced off-UI **limits-reader thread** owned by `Ctx` (single coalesced `limits_pending` flag, `in_flight` atomic/mutex state, single `Limits_Result` completion mailbox, sleeping on a condvar, joined cleanly on shutdown) running `recheck_limits` + `open(.NOFOLLOW|.NONBLOCK|.CLOEXEC)` + `fstat` + `read` + `decode_limits` off the main thread. (No wake API is needed: while `limits_worker` is in flight or pending, `app_next` keeps `ra.Input.idle_timeout_ms = 0` so `resident_app` pumps at `16 ms`.)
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
  - Pass `v.phase` / `v.attempt` (or `v: ra.View`) into `apply_intent` / `.OpenSettings` handling (matching `Wave3HandoffDesign.lean:256-318`) so `.OpenSettings` ALWAYS sets `c.panel_attempt = v.attempt` when `v.phase == .Live` and resets `c.panel_attempt = 0` when `v.phase != .Live` (including `Closing` and `Idle`) — **even when `c.panel.active` is already `true`** — while preserving unapplied draft edits (never calling `gauge.panel_open` when already active) and refreshing login status (`main.odin:418,444-455,812-814`).
  - In `app_next` (`main.odin:648-658`), discard panel & draft ONLY when `c.panel.active && c.panel_attempt != 0 && ((v.closed_attempt != 0 && v.closed_attempt == c.panel_attempt) || v.phase == .Idle || (v.phase == .Live && v.attempt != 0 && v.attempt != c.panel_attempt))` — **NOT on bare `v.phase == .Closing` before `windowClosed`** — because the close-discard block runs BEFORE pending intents; leaving bare `v.phase != .Live` would wipe an active draft on `.Closing` before a same-turn or later-turn `.OpenSettings` can detach it! Ordinary owning closes (`v.closed_attempt == c.panel_attempt`, or reaching `.Idle`, or attempt advance on `.Live`) still discard the panel and draft cleanly when no fresh `.OpenSettings` occurred.
  - Update `odin/gauge_app/app/intent_test.odin:112` to pass `closed_attempt = 7` for the ordinary owning-close discard assertion alongside the new active-draft `Closing` + `.OpenSettings` survival case.
  - When Settings is already active in `.Live`, `.OpenSettings` refreshes login status, keeps `panel_attempt == v.attempt`, and focuses without zeroing unapplied edits (`main.odin:453`).
  - Reset `history_days = 0` consistently on fresh window reopen (`review-dashboard` #16).
  - Skip zero-bounds hidden General buttons in Tab traversal (`main.odin:504-520`).
  - Store fatal exit reason on `Ctx`, print sanitized error, and exit with status `1` on internal fatal stops (`review-app` B10).
  - Signal worker stop in `app_observe` immediately when `ev.view.quitting` is true (`review-app` B11).
  - Cancel superseded running scan when `history_days` changes without showing `.Canceled` (`review-app` P5).
  - Compute `binding_key` only on dispatch (stop hashing every `do_step`, `review-app` P7).
  - Gate `mem.Tracking_Allocator` behind build config (enabled in debug/tests via `-define:GAUGE_TRACK_MEMORY=true` or `ODIN_DEBUG`/`ODIN_TEST`, disabled in `-o:speed` release production; `P-10`/`P8`).
  - Pass `observe = nil` in production when no observer is needed (or keep lightweight `quitting` hook only), and populate `ra.Input.idle_timeout_ms` (from `app_next`): return `0` (`16 ms`) whenever `v.phase != .Idle` OR `c.state.busy` OR `limits_worker_in_flight(&c.limits_worker)` (`pending || running || has_result`); ONLY when `v.phase == .Idle && !c.state.busy && !limits_worker_in_flight(&c.limits_worker)`, set `out.idle_timeout_ms` to the milliseconds until the next refresh/minute deadline clamped to `[16, 1000]`.

## 2. Explicit Non-Goals & Forbidden Edits

- Do NOT edit `odin/gauge_app/*.odin` (completed in Wave 2 `plan-gauge-app-core` at `6aa1232`), `odin/resident_app/` (owned by Wave 3 `plan-resident-app`), `tests/login/Login.lean` (completed in Wave 1 `plan-login-and-build` at `97c1418`), `vendor/gekko/`, or `mise.toml`.
- Do NOT alter the 10-byte `settings-v1` wire format (`PREFS_LEN :: 10`, `PREFS_VERSION :: 1`).
- Keep synchronous `fsync` on Settings writes (`review-app` P6 intentional durability contract).

## 3. Exact File-Level Changes & Contracts

1. **Off-UI Coalesced Limits Reader (`odin/gauge_app/app/limits.odin`, `main.odin`)**:
   - Define `Limits_Worker` struct owned by `Ctx` with mutex, condvar, `pending: bool`, `running: bool`, `shutdown: bool`, `has_result: bool`, `result: Limits_Result` (decoded `[5]tm.Provider` matching `main.odin:36` and `limits.odin:39`, `codex_cache_observed: i64`, `valid: bool`, `read_now_secs: i64`).
   - `limits_worker_request(&c.limits_worker)` sets `pending = true` and signals condvar (O(1), coalesced, never blocks UI); `limits_worker_in_flight(&c.limits_worker)` returns `pending || running || has_result`.
   - Worker thread wakes, calls `ob.recheck_limits` (for automatic sessions), opens with `{.NOFOLLOW, .NONBLOCK, .CLOEXEC}`, reads with `EINTR` loop, decodes with freshly sampled wall clock, stores `result`, and sets `has_result = true`.
   - `destroy` joins `limits_worker` cleanly alongside `c.worker` before freeing `Ctx` resources.
2. **Local Timezone Offset Helper (`odin/gauge_app/app/limits.odin`, `main.odin`)**:
   - Add Darwin POSIX `localtime_r(&t, &tm_val)` helper extracting `i32(tm_val.tm_gmtoff)` (validated within `-86399..=86399`, defaulting safely to `0` on out-of-range error) and apply it independently to `now_offset` and every reset `Stamp.offset`.
3. **Hardened Atomic File Persistence, Lock & Login (`odin/gauge_app/app/order.odin`, `prefs.odin`, `usage.odin`, `sources.odin`, `login_darwin.odin`, `main.odin`)**:
   - Update `write_setting` (`order.odin:33-43`): atomic counter `sync.atomic_add(&setting_tmp_counter, 1)`, loop on `EEXIST` with `.%s-%d-%d`, `EINTR`/short-write loop, `fsync(fd)`, `renameat`, `fsync(dirfd)`.
   - Update `read_order` / `read_record`: `EINTR`/short-read loop and reject `group_other` permissions (`mode & 0o077 != 0`), preserving exact `PREFS_LEN :: 10` / `PREFS_VERSION :: 1` validation.
   - Update `handle_sources_request` (`sources.odin:45-53`): before `gauge.destroy_config(&res.config)`, call `gauge.enable_newly_configured(c.saved, c.configured_mask, gauge.configured_mask(&res.config))` and persist via `save_prefs` when `prefs_differ` and `!c.prefs_blocked` (flagging `durability_uncertain` on write failure or blocked record).
   - Update `acquire_lock` (`main.odin:851-911`): `.CLOEXEC` on all `open`/`openat`, `O_NOFOLLOW` traversal, `defer os.file_info_delete(fi, a)` on `os.lstat`, atomic `0700` dir creation/verification.
   - Update `sm_real` (`odin/gauge_app/app/login_darwin.odin:169-178`): relax `@(private = "file")` to package-private (`@(private = "package")` or package-visible) so `login_test.odin` can unit-test it directly, and detect paths `>= PATH_MAX` (or `realpath` failure) to fail closed instead of silently truncating.
4. **Full Coordinator & Lifecycle Integration (`odin/gauge_app/app/main.odin`, `sources.odin`)**:
   - Wire `step_ptr`, `worker_release_slot`, `c.worker.recheck`, `limits_worker`, `codex_quota_committed` empty/present cache replacement, source-binding invalidation, `panel_attempt` reset & owning-attempt close guard, fatal exit code `1`, `history_days` supersede-cancel, and `ra.Input.idle_timeout_ms` (`0` while active/busy/limits-in-flight; deadline-bounded `[16, 1000]` when fully idle).

## 4. Existing Patterns to Imitate

- `odin/gauge_app/onboarding/store.odin:348` for `fsync(dir)` durability.
- `odin/gauge_app/worker.odin` for pthread condvar + atomic stop/ready signaling and clean join.
- `odin/gauge_app/app/limits_test.odin` and `usage_test.odin` for synthetic host tests.

## 5. Key Pitfalls & Invariants

- **Zero main-thread disk I/O**: After this plan, `app_next`, `build_snapshot`, `fill_ready`, and `execute_effects` MUST NOT perform any `open`/`openat`/`stat`/`read` for logs or `rate_limits`! (Only explicit user Settings save commits still perform atomic `write_setting`.)
- **Same-path rotation with spend `.Err`**: Explicitly test caching Codex quota -> rotating same-path log to quota-free file with unpriced billable row -> spend returns `.Err` with `codex_quota_committed == true` and empty `codex_quota` -> `c.cached_codex_quota` MUST be cleared!
- **Independent credit expiry**: Test fresh Codex log replacing expired cached windows while cached credit balance is fresh (clears `.Stale` -> `.Ok`) vs while cached credit balance is >300s old (preserves `.Stale`!).
- **`W3-PANEL-CLOSING-ACTIVE` `app_next` discard ordering (`main.odin:648-670`, `intent_test.odin:112`)**: The close-discard block in `app_next` runs BEFORE pending intents are drained. Do NOT discard on bare `v.phase == .Closing` (before `windowClosed`); discard only when `c.panel.active && c.panel_attempt != 0 && ((v.closed_attempt != 0 && v.closed_attempt == c.panel_attempt) || v.phase == .Idle || (v.phase == .Live && v.attempt != 0 && v.attempt != c.panel_attempt))`, pass `v` (or `v.phase`/`v.attempt`) into `apply_intent` so `.OpenSettings` sets `panel_attempt = v.attempt` on `.Live` and `0` on non-`.Live` even when `c.panel.active` is already `true`, and update `intent_test.odin:112` to pass `closed_attempt = 7` for the ordinary owning-close discard test alongside the new active-draft `Closing` + `.OpenSettings` survival test.
- **Shutdown order**: Join BOTH `c.worker` and `c.limits_worker` BEFORE releasing banks, config, session, or lock.

## 6. Test Cases to Add

- `write_setting` with pre-planted `.settings-v1-<pid>` file -> succeeds via counter retry without `EEXIST`; `read_order`/`read_record` on `0644` group/other-readable file -> rejected; `settings-v1` remains strictly 10 bytes v1 (version 2 still rejected as `.Invalid`).
- `handle_sources_request` / `prefs_test.odin`: adding Antigravity when `{Claude, Codex}` was configured and `Codex` was disabled -> persists 10-byte `settings-v1` with `{Claude, Antigravity}` enabled (keeping `Codex` off); when `prefs_blocked = true` -> does not overwrite unreadable `settings-v1` and flags `SOURCES_SAVED_UNSURE`.
- `login_test.odin`: `sm_real` given path of length `>= PATH_MAX` -> fails closed without truncation; fake adapter returning `set = On, get = Off` -> returns unconfirmed with readback `Off`.
- `app_next` `ra.Input.idle_timeout_ms`: returns `0` when `v.phase != .Idle` or `c.state.busy` or `limits_worker_in_flight`; returns deadline-bounded value in `[16, 1000]` when fully idle.
- `acquire_lock` -> FD has `FD_CLOEXEC`, symlink parent rejected, zero `File_Info` leaks under `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
- Local reset time at non-UTC offset -> `Stamp.offset` matches `localtime_r` `tm_gmtoff` for both `now` and reset instant across DST.
- Provider quotas in `.Loading` and `.Error` states -> limits file publishes immediately while spend stays Loading/Error; rewritten limits file observed after display toggle even with 600s spend interval.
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

- All 9 verification commands exit `0`; `git diff` touches only `writePaths`; read each target file fresh before editing, verify pre/post hashes against unintended drift, and record complete foreground command outcomes and logs in the worker's own progress notes only.
