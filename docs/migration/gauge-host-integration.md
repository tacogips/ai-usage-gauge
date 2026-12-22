# Gauge host integration at 9893cd5

Design for review. The twelve handoffs describe separate deltas. Keep the
assembled host and apply the following decisions to the 56 inputs. Both
active plans stay frozen and the live gesture is outside this merge.
This assessment is from source inspection. Verification is pending.

## Ownership and publication

* In `app/main.odin` retain `step_ptr`, candidate persistence before applying
  edits, `finish_step` and two heap slots. Settle retain then release before
  redispatch. Only successful results lend a projection. Build spend through
  `build_spend_snapshot` into a free bank, then publish quota independently
  in Loading, Error, Canceled and Ready. Keep accepted and outstanding banks
  alive through acknowledgement. Preserve quiet history supersession,
  latest on reopen, early quit signaling and sanitized fatal exit 1.
* Keep the dedicated `app/limits.odin` reader. Start, committed edits and
  minute changes request reads. A request during a read leaves one pending
  retry. Poll a value mailbox, including invalid completions that clear the
  file cache. Never hold its mutex across I/O. Reproject on changes and
  minute ticks even for log-only quota. Active, pending or undrained work
  gets timeout 0, idle waits to the nearer refresh or minute within 16–1000 ms.
  Keep config and consent stable through reads. Fence source replacement,
  stop and join both workers once outside the pump, drain and release slots
  before freeing banks, config, session and lease, including startup failure.
* Source recheck belongs on the spend worker. Require a nonempty explicit
  or approved limits path before any limits recheck or I/O. Recheck automatic
  consent immediately before no-follow, nonblocking, close-on-exec regular
  file reads of 1–65536 bytes. Handle EINTR and short reads. Keep parsing,
  blocking lookups and file access off render and tray paths.

## One observation rule

Split headless `gauge_app/limits.odin` staging into raw normalization and
clocked projection shared by the reader and existing staging API. Copy
per-key presence, observation instant, windows, credits and resets out of
scratch. Keep platform adapters in the host. Recompute at one live or fixed
publication instant with injected zone rules for now and each reset. Omit
unconvertible labels while retaining UTC expiry. Never read a spend slot's
old limits back into the live cache.

* Reject bad envelopes. In the resident cache isolate bad providers and
  drop only a duplicated window kind. Clamp finite overuse to 100 used and
  0 remaining. Require a real window or enabled numeric credit. Zero counts,
  a timestamp alone does not. Clear all fields on Unauthorized or Unavailable
  before tray conversion. Keep Claude, Codex, Gemini, Kiro, Muse keyed in
  that order regardless of menu order. Without data preserve absent response
  and five unknown subscriptions, with five empty Unavailable providers
  only as the Ready fallback. Leave tray model semantics intact.
* Use the lifted `S.Codex_Quota` alias. Filter at N+60 inclusive before log
  reduction, then order by seconds, nanos and later stable row. Revisit
  deferred rows on unchanged files. That rescan is decided before the file
  open, since a stat-only reuse has no handle. Cache wins whole-second window
  ties. A superseded older cache is still valid. An invalid one stays partial.
  Replace both windows together and retain independent cache credit. Only
  retained components age, stale at age >300 whole seconds or reset ≤ now
  including nanos. Use wide differences throughout.
* Admit a committed log result only for a live matching job, epoch and
  binding after excluding cancellation, supersession and stop. Replace
  even with empty quota on spend error or rotation. Preserve prior quota
  on rollback or uncommitted failure. Clear on binding change or disable.

## Worker and offline entry

In `worker.odin` integrate at `refresh_into` and `refresh_core`. Initialize
new evidence, optional fields and outputs on every path, including skipped
and failed jobs. Set scanner quota time from the job clock before refresh.
Keep two Changed retries and exact-since fallback. Preserve rollback cutoff
after finish and separate successful reuse cutoff. On both reuse and full
success rebuild projection limits from current log scalars without another
file read. Never reuse stale evidence. Capture checked malformed sum and
committed quota after scan, then selected and active qualities, presence,
selected totals and maximum overlapping unpriced count before quality exits.
Keep `Query_Evidence` query-only and preserve resident quality diagnostics
and existing estimated-price rules.

Dispatch `config-check`, `usage-snapshot` and `rate-limits` before either
GUI entry or the speed-build tracker bypass. Use `parse_query` with full
argument accounting including immediate optional data-only `--json`.
Validate by arity. Require existing private state and nonblocking lease.
Config checks handles only. Data verbs call `query_run` with one fixed
UTC sample for scan and expiry, current `refresh` signature and dynamic
`scratch_arena`. No discovery, preferences, login or implicit limits.
Keep strict whole-document query validation and independent log fallback.
Release selected 30-day totals only under QueryRelease's exact conditions.
Partial exits 1 with known counts and valid windows only. Success exits 0.
Syntax, busy and hard failure exit 2, 3 and 1 with empty stdout and fixed
diagnostics. Stage bounded bytes, free owners, release lease last and check
tracking before output in both builds. Preserve the test-only interrupt barrier.

## Adjacent merges

* Keep reserved names and staging prefixes for lock, selection, settings,
  menu usage, dashboard panels and derived usage. Reject cleaned aliases,
  links and cross-role file identities for all inputs including disabled
  sources and limits before mutation. Recheck opened identities under lease.
  Preserve ordinary missing-source diagnostics, private lock creation and
  atomic synced settings writes. The cache contribution is path protection.
  Scanner resume and projection reuse are in memory. No disk cache ships.
* Pass refresh default/min/max 60/1/3600 through `panel_to_resident`.
  Preserve omission, saved precedence, transient CLI overrides, reset,
  legacy display defaults, ten-byte v1 storage and failed-save rollback.
  Keep draft ownership across Closing and reopen, login readback, source
  enablement, menu ordering and full General traversal. Store exact decimals.
  Only the spend label rounds half up.

## Acceptance by the coordinator

1. Check scope, handoff integrity, frozen plans, whitespace and syntax.
   Vet gauge core, host, limits replay, resident and sources. In both modes
   retain memory checks and all independent `app/limits_test.odin` cases,
   renaming collisions and updating selectors together. Allocate projections
   before dereference in `usage_test` and `limits_public_test`. Seed the
   actual reader cache from the configured fixture with fixed clock and
   injected offsets. Preserve pixel, DST and public surface assertions.
   Exercise coalescing, refusal, shutdown, rotation, rollback, cold versus
   resumed eligibility, 60/61, 300/301, fractional resets and credit expiry.
2. In `gauge_app/check.py` actually prove QueryRelease alongside Verified
   and PackedIdentity. Keep Quota in its existing gate. Require 29/29 Lean
   inventory including four drivers and all inventory controls. Check both
   Quint models, exact query runs abortRun, okRun and partialRun, seeded
   Rust simulation, existing TLC witnesses, replay and differentials.
   Invoke `query_check.gate` on real checked and speed executables. Compare
   literal streams, exits, privacy, interruption and lease reuse. Require
   clean baselines, successful mutant builds and specific witnesses including
   lost partial windows, equal-second winner mismatch and epoch fencing.
   Compiler errors and empty selections fail.
3. Preserve quota filters and exact 6/9/1 counts, inline menu journeys,
   `gauge_app.refresh_contract_storage` and
   `main.refresh_contract_host_reset_and_relaunch`. Require both neon tests
   per mode, including refused snapshot retention, `$2.00 / $10` and
   `$2.01 / $10` with 2005 scale 3 unchanged. Run the assigned gauge-app,
   usage-snapshot, codex-quota, usage-sources, menu-usage, resident-app and
   settings-persistence gates once. Preserve all aggregate dependencies and
   command order including tray-model, tray-host, dashboard-paint, login,
   onboarding, settings-clarity, settings-persistence and Lean inventory.
   The coordinator owns the later full `mise run test`. Require terminal
   exits and complete log paths under isolated `.raven` runs for evidence.

### Limits replay ownership (pending independent Neon approval)

The pinned Quint reader builds strings in the parse arena (`json_strict.odin`,
`parse_string`). In `replay.odin`, `legacy_convert` passes strings through and
`q.replay` destroys both arenas on return. The cross-file map retains the
borrowed key in `seen[op]`. Reuse can therefore hide a previously observed
`invalidate` even when every row passed.

After each successful file, coverage must equal the union of actions seen
so far, independent of order and repetition. Reset simulation state per file.
Keep only invocation-wide flags indexed by a named action enum. Use one
enum-indexed table of stable labels for registration, decoding and ordered
diagnostics (`init`, `log`, `cache`, `invalidate`, `tick`, `refuse`, `publish`).
Dispatch by enum. Retain no row keys or views. Require all flags at exit.
Reject empty input, unknown actions and invalid rows even after full coverage.
Preserve `if !q.replay`, input-only transitions, refusal checks and every
comparison after each step including init (clock, cache time, winner,
publication time, staleness, usage and availability).

After approval, limit edits to `odin/gauge_app/limits_replay/main.odin` and
insertions in the `mise.toml` `verify:codex-quota` run body. Preserve every
existing line in order, including ITF generation, wildcard replay and the
equality mutant, which must fail with `winner mismatch at equal second`.
Leave production logic, results and proofs unchanged.

Replay the generated `limitsAgeTest`, `limitsBoundaryTest`, `limitsFutureTest`
and `limitsTieTest` explicitly together, forward and reversed. Without Age,
require nonzero exit and exactly `limits replay: no coverage of invalidate`
on stderr. Only Age exercises `refuse` and `invalidate`. Check `invalidate`
first in the coverage scan. The coordinator checks named traces and all 104 retained files
in both orders, 32 repetitions of the named set and negative controls in
debug and speed, then runs the full quota target once. Record terminal
statuses and complete log paths. No skipped checks.
