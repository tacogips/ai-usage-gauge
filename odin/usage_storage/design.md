# Storage · stage 4 design and evidence report

Proposed for independent design review only. The acceptance unit is a restart of
the resident with just its private state directory. After eviction it must select
the same files, apply the same preferences and produce the same result from the
same source bytes, rates and clock. No migration of old installations. No
implementation, runtime measurements, proof results or approval claimed here.

## Observable contract

1. One locked owner. Only explicit command-line selection or a previously
   committed explicit selection authorizes a read. A cache entry cannot add a
   file. A missing file remains selected and causes recoverable scan failure.
2. Preferences have one linearization point per edit. Until replacement, the
   committed file, applied settings, schedule, job epoch and outstanding UI
   banks retain their previous values. No draft or failed edit leaks into them.
   Once replaced, restart observes the entire new record. Eviction touches no
   preference byte. An unreadable preference file never means first launch.
3. For fixed inputs the ordered scanner winners, context-dependent suffix
   behavior, diagnostics, quality, selected and active totals and projection
   equal a fresh scan and snapshot. Never add a cached total to live usage.
   No unchanged complete record goes through a source decoder on a warm hit.
   Reading bytes to validate identity is accounted separately.
4. Only the live job can install its staged index. Each job can be consumed once.
   A canceled, superseded, incomplete or failed pass cannot install partial
   totals. Reuse never confers freshness. Validate current files on every pass.
5. The durable record contains only user configuration. The disposable record
   contains only identity metadata and normalized usage needed to reconstruct
   scanner state. Neither stores credentials, prompts, responses, arbitrary
   JSON, raw conversations, fragments, line samples, source lines or logs.

## Boundaries and lifetimes

* `odin/usage_storage` owns the two envelopes, validation, bounded binary
  readers/writers, directory-relative file operations and pure commit decisions.
  Core Odin and target POSIX bindings only. No GUI, provider, Raven, app or
  snapshot imports. Private helpers and descriptor fields stay private.
  `open_locked(state_dir, allocator) -> (Store, Error)` subsumes the checks in
  `gauge_app/app/main.odin:acquire_lock`. Keep the existing app entry points as
  adapters. `close(^Store)` releases the lock last. Store is move-only and
  stationary after setup. Never open another descriptor to the lock inode
  while held, since closing it could drop process locks.
* `load_preferences(^Store, allocator) -> (Preferences, Revision, Error)`,
  `save_preferences(^Store, expected: Revision, next: ^Preferences) ->
  (Revision, Commit, Error)`, `destroy_preferences(^Preferences)`.
  Revision is presence, serial and envelope digest. Only Missing supplies the
  absent revision. Commit is Unchanged, Replaced or Replaced_Unsynced.
  Read errors distinguish Missing, Corrupt, Unsupported, Unsafe, Limit, IO and
  Allocation. Writes also distinguish Conflict, Exhausted and Canceled.
  A successful load owns all slices in the supplied allocator. Failed loads
  return a zero, destroyable result. Saves borrow only until return.
  Use stable wire tags 1/2/3 for Claude/Codex/Antigravity and 1/2 for
  Daily/Weekly. Map explicitly at the app boundary. Reject any other tag.
* `open_index(^Store, Key) -> (Reader, Error)`, `begin_index(^Store, Key,
  Ticket) -> (Stage, Error)`, `finish_stage(^Stage)`, `install(^Store,
  ^Stage, live: Ticket) -> (Commit, Error)`, `discard(^Stage)`,
  `close_reader(^Reader)`, `clear_index(^Store) -> (Commit, Error)`.
  Readers supply bounded exact reads and remaining length. Stages accept
  checked writes and hold a unique temporary name, byte count, digest,
  expected index revision and ticket. Move once from worker to completion
  slot to owner. Close/discard idempotently on all exits. No retained slices
  into IO buffers. The worker can stage only the index. The main thread
  alone replaces final files. One stage per slot, no queue of generations.
* `usage_sources` owns the record schema and reconstruction. Add an opt-in
  `refresh_indexed(^Scanner, []Location, Coverage, Stop, Index_IO, ^Stats)
  -> Error` alongside `refresh`. Index_IO is synchronous, borrowed read/write
  procedures and context supplied by gauge_app. Provide read-at, append and
  bounded header-patch operations. Reserve the section directory first,
  stream records, patch lengths and counts, then hash the finalized bytes
  in a bounded second pass before syncing. No reverse import. Route both
  through the existing framer, decoders, admit_local and global reconciliation.
  Instrument the real process_row/decode boundary. Export no private pointers.
  `usage_snapshot` retains begin/finish/view and price authority. Use existing
  Request.selectors and RateBook.revision. No storage access from either library.
* `gauge_app` maps storage values to Config, Settings and immutable query
  inputs. `app` owns Store, current revision, effective preferences, config,
  coordinator, worker and two banks. Deep-copy worker inputs or borrow immutable
  config through join. Job fields that may change are values or owned copies.
  A scanner view expires on refresh/destruction. Finish snapshot and copy the
  folded projection before reuse. Copy names into bank or panel-owned storage.
  Stop, join, drain and discard all stages before freeing config and store.
  Worker scratch never crosses a completion. Use checked allocations, explicit
  allocator pairing, deferred cleanup and no unchecked dynamic-array growth.

## Resident startup and edits

Split the current `run_app` into a shared production `startup(args, allocator,
launch) -> (owned context, exit code)`, run loop and shutdown. Keep
`gauge.parse` strict for callers requiring files. Factor a presence-aware
options parser so its default refresh of 60 cannot overwrite stored values.
Both executable builds and the integration harness call the same startup.

1. Validate syntax, counts and absolute cleaned state path before IO. Require
   exactly one `--state-dir`. No default directory, discovery, environment
   override, OS defaults or fallback to another installation. Acquire lock
   before reading preferences, deciding defaults, initializing worker or
   cleaning staging. Preserve exit 2 for usage, 3 for busy and 1 for state/IO
   failure. Duplicate launch performs no read, cleanup or mutation of records.
2. `--clear-cache` is a standalone operation with only state-dir. Under the
   same lock remove only the derived generation and recognized derived
   stages, sync and exit. Missing is success. It works even if preferences
   are unreadable. No scan, settings rewrite, UI or worker. Eviction during
   another launch returns busy. No live clear RPC in this stage.
3. Otherwise load preferences. Only ENOENT allows defaults. Reject corrupt,
   truncated, inaccessible, unsafe, oversized, unknown or newer versions
   with a distinct actionable diagnostic and exit 1, even with explicit
   source flags. Leave bytes intact. No automatic backup rotation, downgrade
   or repair. Recheck the expected revision before every write, including
   absence on create. On unexpected external change freeze writes and require
   reopen. Trust cooperating writers under the lock, not concurrent hostile
   modification by the same user.
4. Defaults < valid stored fields < explicitly present CLI fields. First
   launch needs 1–128 exact files via existing repeated `--claude PATH`,
   `--codex PATH`, `--agy ID PATH`. ID is an opaque conversation identifier
   only. No text payload. Any explicit list replaces the whole list. Compare
   canonical sorted tuples (kind, path, ID). Identical selection preserves
   enabled mask, changed selection enables all new kinds unless explicitly
   overridden and clears stale directory filters unless respecified. Retain
   independent name mappings. An omitted list restores the committed list.
   Validate the final merged configuration with the same path, identity and
   settings rules as fresh input. Apply the 512 KiB limit to actual argv
   only. Validate restored data directly without synthesizing arguments.
   Treat non-ENOENT stat failures as errors.
5. Retain `--budget` and `--refresh`. Provide `--cycle daily|weekly`,
   repeatable `--name DIRECTORY LABEL` and `--directory DIRECTORY` for local
   dashboard selection, plus mutually exclusive `--all-directories` to clear
   the filter. Duplicate keys fail. Explicit directory list replaces the set.
   Unspecified fields survive. Persist successful overrides together, only on
   semantic change. Use `default_settings` on first launch. Load login state
   from Launch_Adapter separately and never persist or set it on startup.
6. Prepare config, initial state, worker resources and Loading bank before
   saving. Commit before starting work or publishing revision 1. If start or
   rendering fails after commit, report launch failure and retain the saved
   choices. Restore enabled mask into job selection, directory set into
   `Request.selectors` for machine local (empty set means omit selectors),
   cycle and budget into the actual snapshot request, refresh into scheduling,
   masks and cost flags into tray and panel. Keep the 30-day UTC table and
   37-day guard calendar. Recompute active Daily/Weekly boundary on every
   pass from clock and policy, including rollover. Never persist spend as a
   reset baseline. Preserve the existing clock rollback guard.
7. Name keys are (local, opaque full directory), independent of file rotation,
   filter, enabled mask and display spelling. Trim labels, reject controls,
   blank means delete. Keep exact UTF-8 key bytes. Resolve catalog by stable
   key order using explicit names before basename fallback and deterministic
   numbered suffixes skipping occupied labels. A rename cannot alter grouping,
   filtering or price. Expose `display_name(preferences, directory)` and
   use the selected label in the real OpenSettings panel summary (first
   selection plus remaining count, clipped on a UTF-8 boundary to panel
   capacity, real feedback wins). Keep provider identifiers intact. Directory
   selection applies consistently to dashboard and tray. Test a named
   selection with two directories and different costs. Rich rename UI and
   scene-private layout are outside the granted files.
8. In `do_step`, preview each durable Edit_Display/Edit_Query through the
   production pure step using the candidate enabled mask for binding.
   Check exhaustion and rejection before saving. Merge the candidate into
   the full preferences including non-panel fields. Save before assigning
   state, executing effects, rescheduling, closing the draft or acknowledging
   the intent. Precommit failure keeps the draft retryable, reports failure
   through panel/tray and leaves live work alone. Preserve all normal
   revision/Behind/Reject rules. Login-only actions stay separate. Presentation
   edits do not invalidate a valid scan. Query edits advance settings_epoch
   and fence prior work. Never persist a loading/error bank or panel draft.

## Disk protocol and failure order

Use fixed sibling names `gauge.lock`, `preferences.bin` and `sessions.bin`
under one pinned directory fd. Create private directories with mode 0700,
require effective owner, writable/searchable, no group/other permissions,
no symlink substitution. Use no-follow, close-on-exec and nonblocking opens
where applicable, verify regular file, owner, single link and private mode
0600 for state files. Preserve exclusive F_SETLK behavior. Reject aliases of
reserved names including temporary names, hard links, path aliases through
parent directories and case variants on insensitive volumes. Compare parent
device/inode and reserved basenames before opening, recheck source descriptor
against path and other selected identities each pass. Allow unrelated fixture
files alongside state. Never chmod, rewrite or delete selected sources.
Only touch verified owned temporary entries in a reserved namespace,
never glob-delete unknown files.

V1 is canonical little-endian binary. Separate eight-byte magic values
`GAUGEP01` and `GAUGEI01`, u32 schema, u32 zero flags, u64 serial starting
at one, u64 payload length, payload, 32-byte SHA-256 of header and payload
using the existing toolchain. This detects accidental damage. It does not
authenticate a malicious owner. Fixed field order, u8 enums and booleans,
u32 counts and byte-prefixed strings (u32 byte length), u64 counters,
i64 seconds plus u32 nanos below one billion. No native struct dumps.
Reject unknown tags, duplicate/unsorted keys, invalid UTF-8, noncanonical
optional values, trailing bytes, size disagreement and impossible offsets.
Check sizes by subtraction before addition, count against remaining/minimum
width before multiplication, and all conversions before allocation. Never
wrap a revision, ticket, offset, aggregate or allocation size.

* Preferences payload in order is file tuples, enabled u32 subset (nonzero),
  budget presence and u64 cents (absent zero, present 1..99,999,999), cycle,
  u32 refresh 1..3600, pie and ratio u32 masks, show_cost and cost_only,
  directory name pairs and selected directory keys. Validate masks against
  supported bits and existing normalization including nonempty pie and
  permitted empty ratio. No login, control token or ambient data.
  Limit entire file to 2 MiB, argv to 512 KiB, paths to 2,048 bytes, AGY ID
  to 256, directory to 4,096, label to 200 Unicode scalars and 800 bytes,
  256 names and 128 filters. Reject empty identifiers, NUL and multiline
  input. Limit owned preference decode to 4 MiB per copy.
* Index file at most 128 MiB, 128 file sections, 65,536 normalized candidates
  total, 64 MiB aggregate text, at most 4,096 bytes per event text field,
  32 KiB streaming buffers. Retain scanner limits of 1 MiB line, depth 64,
  65,536 local entries, 64 MiB variable bank and 256 MiB scanner total.
  Keep snapshot limits including 256 MiB each bank and scratch and 90 output
  cells. Stream sections, bound index working buffers to 4 MiB beyond scanner
  and snapshot, with no whole-index duplicate. If valid input exceeds only
  index limits, discard staging, continue ordinary bounded scan, report
  uncached status and measure this separately. Never truncate a generation.

For either file validate and size first, create a unique sibling with exclusive
create and 0600, write fully, finalize length and digest, sync file, check close,
revalidate destination and authority, then rename atomically over the final
name. Retry interrupted IO where safe, advance by actual positive count, fail
on zero progress, premature EOF or permanent short transfer. Never retry an
ambiguous close. No unlink-first. On any pre-rename fault discard only the
owned stage. Rename is commit. Sync the parent directory before reporting
durable success. On post-rename sync failure expose Replaced_Unsynced, keep
the new visible revision, report uncertain durability, block further writes
until reopen and never roll memory back to the old revision. Apply the same
distinction to unlink on clear. On restart ignore orphan stages even if valid,
clean verified leftovers under lock, never promote them. Process death
guarantees old or new complete bytes on the local filesystem. Power-loss
behavior depends on filesystem sync guarantees.

## Index and refresh algorithm

The logical index is a sorted directory of per-file sections with bounded
offsets, lengths and counts. Require a contiguous, nonoverlapping partition
of the payload. Bind each section to local machine, source kind, canonical
absolute path, AGY ID, optional workspace and presence, content epoch,
device u64, inode u128, parser generation and schema. Include the offline
rate revision and deterministic pricing table digest in the generation key.
Bump parser version on identity, token, framing or decoding changes. Assert
rate fingerprint changes when a rate changes. Neither the app's FNV
binding_key nor path/mtime alone establishes identity. Store observed size,
mtime/ctime, complete offset (immediately after last LF or zero), SHA-256
of bytes through that offset, section counts and final Codex context
(session, model, directory, effort and presence flags). No pending bytes.

Store normalized candidates in file order **before** since filtering and
winner reduction. Each has the scanner Event fields including fractional
timestamp, stable session/request/message IDs, optional directory and effort,
model, all token lanes including 5m/1h splits. Source comes from section.
Use only typed decoder outputs, never context JSON or source text. Count
blank, unrelated, malformed, oversized, context and missing-context records
only through the complete offset. Derive candidate, before_since and sequence
afresh. Storing just yesterday's winners would lose an earlier eligible
Codex event if a later correction fell outside today's coverage. Validate
counter bounds against complete bytes, source-specific field shapes, text
limits, timestamp, flags and count consistency before admitting rows.

1. On every indexed refresh, including in-process refresh, resolve only the
   enabled explicit locations. Open stable regular files, check path/fd and
   unique identities, capture observation bounds and clock. Validate the
   bounded index envelope and structure before use. Missing, damaged or
   incompatible schema/parser means cold rebuild. Never consume a valid
   prefix of a corrupt envelope. Unsafe destinations prohibit writing.
   A price change invalidates the priced generation. Compatible unpriced
   candidate sections may seed a newly priced generation after validation,
   with zero reuse of previous costs. Changed selection can reuse sections
   with full matching keys. Never carry removed files into results.
2. For a reliable matching file with size at least old observed size, stream
   and hash the complete prefix even for a same-stat hit. A changed prefix,
   shrink, unreliable identity, rotation or rebind rescans that file from
   zero with empty context. Never fall back to the ordinary scanner's
   sample-only growth shortcut on an index miss. Rebuild in its inactive
   bank with previous-file lookup disabled for misses. Use one stable file
   observation for digest and decoding. Check for changes at end and before
   installation. Treat short reads, changed descriptor/path, disappearance
   and cancellation as pass failures. Recheck all files after the last read.
   The stability assumption is ordinary local filesystem change detection
   during a pass. No cross-file atomic snapshot of concurrent writers.
3. On a hit replay normalized candidates through the same coverage guard,
   sequence numbering, admit_local, winner_replaced, index and canonical
   global merge as cold. Restore Codex context and complete counts. Refill
   the in-memory boundary ring from the last up to 256 verified bytes.
   Restart the framer empty at complete, reading through current observed
   size. This reconstructs partial UTF-8, CRLF and oversized discard state,
   including a changed unfinished tail. Emit only on LF. Never count a
   discarded row twice. Stream verified old candidates and new candidates
   into the next generation. Reuse intact bytes without rewriting on a
   wholly unchanged hit. Track prefix bytes, tail bytes, decoder calls,
   replayed candidates, staged bytes, hits and misses separately.
4. Use a new scanner generation, existing binding and monotone observation
   rules, then real snap.begin/finish/view, quality checks and folded
   conservation in `gauge_app/worker.odin`. Recompute selection, UTC dates,
   rates and daily/active spend from today's inputs. Keep all existing
   malformed, pending, oversized, unpriced and missing-context diagnostics.
   An index of complete lines with a pending suffix may be checkpointed
   even when quality blocks Ready, only after a complete stable scan and
   successful snapshot finish. It must reproduce the same quality on reopen.
   Mark this case explicitly as a checkpoint without a usable projection.
   No install on scan, pricing arithmetic, allocation or projection failure.
5. Bind stage to (launch owner, job id, settings epoch, exact selection and
   query, index base revision, schema/parser/rates). Pass the stage outside
   the pure Result via a paired completion slot. In app_next decide eligibility
   against the **pre-completion** active job, epoch, cancellation, stopping,
   live key and base. Consume once, then install or discard before dispatching
   a follow-up. Keep the coordinator's own stale-result checks. Revalidate
   source stamps before accepting a result even on a no-write hit. If changed,
   discard the stage, deliver a recoverable Changed failure for the matching
   job and request a coalesced refresh with no exact publication.
   Never hold a worker mutex across IO or join. A derived-write fault leaves
   the old cache or a missing cache and an explicit diagnostic. A separately
   complete live result can still publish. On index read damage restart from
   a clean inactive bank once. On resource exhaustion fail cleanly without
   retry loops. Keep prior accepted bank ownership until the standard handoff.

For repeated range/provider queries use a pure checked
`query_projection(^Projection, first_day, end_day, source_mask) -> (Totals,
Error)` on the accepted immutable 90 cells, with half-open UTC bounds and
no IO. Share its lane summation with production conservation. Reject invalid
bounds and unavailable projections. The heavier directory selector runs
through the actual snapshot filter on refresh. Report these costs separately.

## Acceptance fixtures and review obligations

`odin/usage_storage/check.py` must invoke compiled production paths on isolated
generated inputs, verify exact outputs and fail closed on missing witnesses.
No credentials, host data, default config, network, provider calls, real login
or OS preference writes. Use fixed clocks, fake launcher and generated private
state roots. No alternate Python storage implementation as subject. Keep the
existing app gates and their source anchors intact.

| ID | Required observation |
|---|---|
| S1 | In `odin/gauge_app/app` run shared startup, app_next, app_action, panel keys, worker completion, build_snapshot and shutdown. First launch all three kinds, set budget, refresh, Weekly, enabled subset, pie/empty ratio and cost flags. Restart with state-dir alone and inspect actual job, panel, tray, sessions and active spend. Repeat across UTC rollover, identical/reordered and replaced lists, selective override, blank budget and missing file recovery. Assert lock contention exit 3 and reacquisition after every exit. |
| S2 | Two local directories with equal basenames, explicit Unicode names, collision suffix, trim/delete, bad/control/too-long labels, rename while filtered, empty selection and cleared filter. Verify resolved panel text, snapshot inclusion and independent literal totals. Clear through the executable and manually evict the index. Check preference bytes unchanged, reopen and repeat S1/S2. |
| S3 | Missing vs unreadable, empty, torn at each field boundary, bit corruption, forged lengths/counts, trailing data, invalid UTF-8, unknown version with valid digest and external revision change. Explicit flags cannot clobber. Exercise loose modes, links, alias replacement, duplicate files, special files and abandoned stages. Compare bytes, live state, draft, pending effects and exit diagnostics. Plant canaries in ignored JSON, conversation bodies, malformed lines and split tails. Search every final and staged file and captured log for leakage. |
| S4 | Cold oracle with empty index and fresh scanner/owner vs warm new process and each incremental step. Compare ordered Event fields, reports except IO/step counters, snapshot quality, rows, costs, coverage, totals, active window and published banks excluding run-local serials. Include same-file corrections, duplicate winner withdrawal across files, all agents, context-only Codex prefix, split UTF-8 at every byte, CRLF, oversized then newline, malformed, cancel, truncate/regrow, same-size middle rewrite preserving boundary and mtime, rename rotation, source removal, AGY ID change, schema/parser/rate changes, UTC cutoff shift and stale previous generation. Assert zero unchanged decoder calls and only newly completed rows decoded on append. |
| S5 | Foreground child runs real save/install and self-terminates by SIGKILL at a test-only barrier after stage sync before rename, immediately after rename before directory sync, and after sync. Parent waits for exact signal and barrier evidence, reopens with the real lock and compares complete old/new generations against independently prepared values. Repeat for create, update and clear around unlink. No graceful teardown substitute. Check orphan cleanup, corrupt-index rebuild and no mixed files. |
| S6 | Inject positive partial writes, zero, EINTR, ENOSPC, EIO, short read, sync/close/rename/unlink faults and postcommit uncertainty through narrow production IO seams. Sweep failing allocator at each owned allocation through first clean success in storage, indexed scan, worker and app startup/edit/bank paths. Check no leaks, double frees, leaked descriptors/locks or partial mutation. Hold completion across cancel, edit, duplicate delivery, newer job and quit. Verify old disk bytes and absence of stale publication. |
| S7 | Fixed seed 12345, 1,024 / 10,240 / 50,000 unique priced events over 30 UTC days, 12 files balanced across three agents and eight directories. Publish generator parameters, byte counts and hashes. In optimized fresh processes measure 7 paired empty-index and persisted-index launches through first accepted Ready, then 1,000 alternating checked 1/7/30-day and source-filter calls per size. Time directory-filter refresh separately. Report raw samples, median/p95 monotonic latency, peak RSS in bytes per child, allocator high-water and retained bytes, decoder and IO counters, result checksums, hardware and flags. Cold means no derived file, OS page cache uncontrolled. Require equality, zero warm body decodes, zero query IO, bounded retention and clean shutdown. Report slowdowns without imposing invented timing targets. |
| S8 | Independent model, proof differential, mutation controls and dependency checks below. |

Run app integration tests in both `-o:none` and `-o:speed`, including real
executable startup using the production path with a bounded test-only pump
that quits after observation. Keep normal binaries free of crash switches.
Exercise the existing live resident smoke where its gate runs. Preserve
`scripts/migration/verify.py usage_storage` app builds and tests in both
modes, debug/optimized tracked storage tests, UI boundary and all earlier
verifiers. Use deps.py from the package design skill to exclude GUI, app and
verification imports transitively from storage and verify app linkage.

For S8 model independently the presence, revision, protection status,
lock, live ticket, stage, committed digest, settings epoch and recovery.
Use init, step, safe and named _run witnesses for acquire, load, stage,
fail, rename, sync failure, crash/reopen, clear, cancel, supersede, deliver
and duplicate. Include last action and inputs. Bound TLC explicitly (two
keys, two tickets, serial 0..2 plus exhausted, depth 8, no wrap), check
reachability and a deliberately false invariant. Use standalone Quint Rust
simulation, Raven replay of 1,000 traces through production decisions and
compare every observable after init and each step. Retain minimized failing
ITF regressions under tests. Lean obligations quantify over revision and
length bounds, safe cursor advance, nonwrapping successor, exact ticket
acceptance, protected settings preservation, clear independence, precommit
rollback and postcommit visibility. Differential-check evaluated Lean and
native decisions at boundaries. Neither model nor proof establishes syscall
atomicity, allocator behavior, decoder correctness or latency.

In isolated copies require pristine pass, one uniquely anchored production
mutation, exact named failure and restored pass for each of stale epoch
acceptance, newer-settings overwrite, prefix validation bypass, forced
warm reparse, omitted pricing key and clear touching preferences. Check the
specific differing field or counter and expected exit status. Compilation
failure, crash, timeout or unrelated failure cannot kill a mutant. Verify
original hashes. Build Raven via `mise run build:port-raven`, run strict
storage verification and `mise run test` for implementation. Keep foreground
exit codes and complete logs under .raven. No gate changes.

## Migration ledger

Reference root `.raven/usage-migration/reference-f30689398f1c.e_21e3v3/`.
The inventory scan matched 153 of 161 storage-tagged paths and 231 of 237
tagged cases on disk. The following decisions apply to all rows of the
named families, including plans, dispatch dependencies and overlapping
untagged behavior. S numbers are proposed tests, not passing evidence.

| Relative reference paths and cases | Replacement or remaining gap |
|---|---|
| `crates/ai-usage-core/src/cache/{dashboard_state_store,directory_name_store}.rs`, `types.rs`, `config/*.rs`, `paths.rs`, `tests/{paths_types_tests,sqlite_stores_tests}.rs` (8,32 in the latter), `src/dashboard/router.rs` 157–170,196 | S1–S3 typed singleton preferences, names independent of selection and eviction, local explicit mutation. No Swift blob, HTTP wire contract or default discovery. Registry deletion barriers move to Remote. |
| Same core `src/cache/{aggregation_cache,session_store,lifecycle,mod}.rs`, `src/aggregation/*.rs`, `src/scanner/*.rs`, `src/pricing/*.rs`, `tests/sqlite_stores_tests.rs` 75–936 and `tests/{aggregation,scanner,pricing,dashboard_router,sessions_and_refresh}_tests.rs` | S4–S6 replace SQLite migration, sidecars, retention, legacy partition/backfill and live-day watermarks with bounded replaceable candidate generations, exact coverage and cold reconstruction. Conserve each token lane and fractional timestamp. No legacy importer or remote price download. Missing sources cannot become exact via cached history. |
| `crates/ai-usage-app/src/{runtime,tray_runtime,control_server,dashboard_model,ui/*}.rs`, `tests/dashboard_model_and_ui_backend_tests.rs:641`, `tests/resident_control_and_menu_tests.rs:582`, `tests/menu_and_settings_model_tests.rs:169`, `crates/ai-usage-cli/src/{cli,client,runtime}.rs`, `tests/cli_tests.rs` | S1,S3,S5,S6 preserve locked offline startup and persist-before-publish. Replace control server, child protocol and CLI spelling with resident options. GPUI grid persistence belongs to Views. |
| `design-docs/specs/{architecture.md:723,command.md,client-commands.md,design-machine-session-source-directories.md}`, `design-docs/e2e/{menubar-computer-use,results/2026-07-16-computer-use}.md`, `impl-plans/active/{ccusage-gauge,machine-session-source-directories,gpui-03*,gpui-05*,rust-02*,rust-03*,rust-05*,rust-09*}.md` | S1,S4,S5 deterministic reset calculation replaces persisted stale boundary cache. Explicit exact files replace recursive default roots. Custom calendars and expanded query controls remain later work. |
| `frontend/src/{App.tsx,api.ts,dashboardDirectoryState.ts,machineScope.ts,seriesColors.ts,UsageChart.tsx,usageChartSeries.ts}`, `impl-plans/active/{dashboard-project-directory-filtering,explicit-subdirectory-display-names}.md`, `impl-plans/completed/{effort-02*,effort-07*,rt-*,ltf-*}.md`, dashboard theme specs and QA | S1,S2,S4 restore before editing, preserve opaque keys, labels, cost, pie, ratios and filters. Keep effort in usage. Range pan, model colors, stack mode, collapsed panes, browser synchronization and inline rename await Views. |
| `design-docs/specs/design-cache-load-query-performance.md`, `impl-plans/completed/cache-load-query-performance.md`, core `src/dashboard/{query,machine_routes,router_helpers,http_server}.rs` | S4,S7 avoid decoding unchanged sessions and recollecting on covered projection queries. One local snapshot replaces machine merge memo. Measure actual full reconciliation cost. JSON encoding and web polling optimizations retire with those routes. |
| `verification/{AppInvariants.lean,aeneas/README.md}`, `.riela/workflows/ccusage-gauge-remote-implementation/prompts/codex-implement.md` and `ccusage-gauge-remote-validation-loop/prompts/{codex-review,codex-verify}.md` under the same workflows directory | S4,S6,S8 retain exact comparisons, stale fencing and failure/recovery. Historical instructions are evidence only. No real data, SSH, Docker, legacy proof toolchain or provider preseed. |
| Core `src/{remote,rate_limits}/*`, associated tests, frontend machine admin/actions, remote screenshots and QA, subscription, Kiro, rl, sandbox, GPUI/Tauri, packaging and dispatch rows in design-docs and impl-plans | Storage implications above apply by behavior. Provider TTL/auth belongs to Limits, registry reconciliation and degraded machines to Remote, browser/layout to Views, grants and distribution to Ship. No old build or dispatch dependency carried forward. |

Inventory-only paths are `frontend/tests/{api,appMarkupGuards,currentViewMetrics,
dashboardDirectoryState,dashboardStatePersistence,machineActions,seriesColors,
usageChart}.test.ts`. Six tagged cases cover API, markup, state persistence,
two color cases and chart. S1/S2 cover the local behavior. No frontend test
execution inferred. No earlier storage review or storage check log was present
at design time. The resident review covers only its own stage.

Design evidence is limited to the foreground inventory reconciliation
(exit 0, complete log at
`~/.builds/odin/gauge-a8a23f8f1657/run.FPB74fmR/design.S6J6jhmY/.raven/inventory.log`).
The checkout .raven symlink target was read-only in this sandbox, so this
log uses .raven inside checkout-hash scratch. Implementation, independent
review, proof audit, replay, native fault tests and benchmark results remain
open. No repository suite run for this document-only stage.
