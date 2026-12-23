# Local derived usage and state isolation

First design, pending independent review. Review this contract before implementation.
Scope is [Storage](README.md) for explicit local Gauge sessions. No migration,
discovery, HOME lookup, provider access or change to automatic source selection.

## Evidence checked against source

* At f306893, `crates/ai-usage-core/src/cache/aggregation_cache.rs` uses
  per-machine SQLite, source attempts and fingerprints, retention on load,
  daily and session metrics, coverage ranges, pending jobs and live-day
  watermarks. Preserve repeatable estimates, invalidation and local disposal.
  Defer the database, resumable indexing, sessions, remote and range backlog.
* [The macOS comparison](macos-comparison.md) measured the Odin candidate's
  synthetic UTC buckets across local midnight. It did not establish installed
  cache behavior, menu parity or live limits. Use its arithmetic below.
* In `odin/gauge_app/worker.odin`, `refresh_worker` stages a fresh scanner
  and snapshot owner on first binding or changed binding key. An unchanged
  binding already benefits from scanner resume. Neither object survives exit.
  In `app/main.odin`, `restore_and_seed` loads menu usage and preferences
  and starts Loading. Session setup reads panel order separately.
* `config.odin` compares cleaned input and limits names only to lock and
  panel names. Input inode deduplication and the worker's enabled-file lock
  check leave other state aliases open. Adding two strings misses filesystem
  aliases and staging. Lock acquisition can create files and change modes,
  so checking only in the worker is too late.

## Authority precedes mutation

Use one reserved-name policy for explicit launch, refresh, persistence and
clear. Include `gauge.lock`, `selection-v1` (onboarding), `settings-v1`,
`menu-usage-v1`, `dashboard-panels-v1`, proposed `derived-usage-v1` and
their staging namespaces (including `.<record>-<pid>` in `app/order.odin`
and `.selection-v1.<pid>.<counter>`). Compare **all** configured inputs,
even disabled ones, and explicit or default `rate-limits.json` against
every reserved target. Keep existing duplicate and source checks.

1. Preflight before mkdir, chmod, lock creation, restore or cleanup. Check
   original components before lexical simplification can hide a link or
   ambiguous traversal. Walk from a trusted root with no-follow directory
   descriptors. Reject symlinks including dangling leaves, unsafe ownership,
   writable untrusted parents, nonregular leaves and ambiguous errors.
   Respect trusted sticky temporary roots with private fixture children.
   For absent paths compare nearest existing ancestor identity plus remaining
   components, including root joins and filesystem case/normalization aliases.
   Reject unresolved equivalence, reserved names and file/directory prefix
   collisions. Ordinary distinct missing sources still reach live diagnostics.
   **Layer boundary.** `gauge.parse` keeps its existing `path_identity`
   (`os.lstat`) checks unchanged: regular-file input rejection of symlinks and
   non-regular files (`Config_Error.Path`, asserted by `g1_parse_rejections`)
   and duplicate `(dev, ino)` hardlink rejection, which populate
   `cfg.device_inodes`. It adds only the lexical reserved-name and cleaned-name
   checks above. It adds no state_dir mode check, no directory walk and no
   ownership check, and never requires a particular state_dir mode, so existing
   fixtures that call `gauge.parse` with a 0755 `os.temp_dir()` child
   (`worker_test`, `acceptance_test`, `alloc_test`) remain valid unchanged.
   Host preflight owns the no-follow path walk (over raw original components,
   before `filepath.clean` can hide a symlink or traversal), ownership and
   ancestor checks, cross-role state-vs-input/limits identity checks, and the
   derived-cache 0700 gating. It runs at
   explicit launch, derived-cache load/publish and clear, and before the
   existing `acquire_lock` mkdir/chmod. It does not tighten `acquire_lock`'s
   current mode behavior. A user-owned state_dir that is group/world
   readable is not an alias hazard, so alias denial does not depend on it.
   The derived cache alone requires an owner-only 0700 directory: otherwise
   it is bypassed as a **Miss** (no read, no write, no chmod added by cache
   code) and the live pipeline runs. Only ancestors writable by others
   (outside the sticky rule) or foreign-owned state_dir deny.
   **Platform root aliases.** The walk starts at `/` and follows no
   symlink, with exactly one exemption: a root-owned top-level symlink in `/`
   named `var`, `tmp` or `etc` whose target is literally `private/<same
   name>` and which resolves to a root-owned directory that is not
   group/world writable (the sticky `/private/tmp` and `/private/var/tmp`
   subtree rule applies). It is resolved once, then the walk continues from
   the target using no-follow descriptors. Every other symlink, at any
   depth or in any leaf, is rejected, and the exemption is inactive on
   platforms where those names are not such links (a real directory there
   is walked normally). `os.temp_dir()` fixtures therefore pass uncanonicalized
   under `verify:gauge-app`; a negative control plants a user-owned `var`-like
   link below a fixture root and requires denial.
2. Compare existing device/inode pairs across roles. Reject multiply linked
   managed files and untrusted state even if names differ. Never open and
   close a second descriptor to the held process lock. Pin the private state
   directory, recheck under its existing exclusive lease and at each open,
   refresh, publish and unlink. Compare opened descriptors to current names,
   allow legitimate regular log rotation and reject swaps. Denial leaves
   inputs, limits and user state unchanged, including modes and absent names.
   Assume cooperative writers under the lease and private directory ownership.
   No claim of atomic exclusion against hostile same-user namespace races.

## Observable contract and transitions

For identical authorized live bytes, request and clock, a warm job must
produce the cold outcome, diagnostic, ordered identities, UTC cells, every
token lane, exact decimal spend, estimated flags, quota availability and
display inputs. Preserve job/epoch admission, cutoff rollback protection,
cancel, quit and last-good error behavior. A cache alone never leaves Loading
or establishes freshness. Limits remain independently live.

* **Probe** only on a fresh binding with one explicit Claude file, current
  30-day selection, daily cycle and known canonical priced identities.
  This avoids persisting Codex quota/context, conversation identity or
  deduplication state. All other jobs use the existing pipeline unchanged.
  Keep one record, at most 1 MiB, at most MAX_CELLS and the existing identity
  pool bound. Cap eligible input at 16 MiB. Stream in at most 64 KiB chunks
  with stop checks, checked lengths and no retries on churn. Larger inputs
  bypass caching under existing scanner limits.
* **Validate** a private, owner-only regular record with exact versioned
  framing, fixed widths and byte order, exact EOF and whole-record integrity
  digest. Bind schema and parser semantics, RATE_REVISION and effective rate
  table, source kind, enabled mask, device/inode, size, high-resolution
  modification/change stamps, complete offset equal to EOF, UTC coverage,
  cycle, request options and observation cutoff. Bind sensitive options by
  digest only. Require same UTC day and nondecreasing observation time.
  Recompute SHA-256 over **every** live byte using existing facilities,
  checking stable descriptor and path metadata before and after. Stat or
  boundary samples alone cannot detect a same-length interior rewrite.
  Integrity checks cover accidental corruption within trusted local state.
  They do not authenticate a malicious writer with the user's privileges.
* **Hit** only for a record produced from complete exact selected and active
  results with empty tail, no malformed, oversized, missing-context or
  unpriced records and all scanner-view events strictly before the saved
  cutoff. Consequently advancing now within that UTC day admits no new
  events. Store only validation fields and ordered day offsets, allowlisted
  numeric identity codes, derived token lanes, decimal costs and estimated
  bits. Reject unknown codes, duplicates, bad order, invalid dates, flags,
  decimals, arithmetic overflow and inconsistent totals. Reconstruct owned
  cells and today's spend with checked folds and existing conservation
  checks. Supply fresh job, epoch and time, absent Codex quota and normal
  admission. Advance the binding cutoff on success. Leave scanner and owner
  empty for the next ordinary refresh. Never synthesize resume cursors.
* **Miss** on absence, mismatch, expiry, corruption or optional resource
  failure. Discard scratch and scan cold from zero. Unsafe authority denies
  access instead. Missing, unreadable, partial or changed live data cannot
  fall back to cached success. Retain scanner, snapshot quality and error
  gates. Never combine a cached prefix with a new suffix.
* **Publish** only an eligible accepted cold success. Bind the digest to
  the bytes actually scanned, with stable file identity through commit.
  Recheck lease, job and source before rename. Reuse the descriptor-relative
  exclusive 0600 staging and atomic rename pattern, sync file before rename
  and directory afterward. Pre-rename failure preserves the old record.
  Post-rename sync failure leaves durability uncertain. Revalidate on reopen.
  Remove only this writer's own stage. Cache failure cannot discard a valid
  live result. Never serialize structs, paths, credentials, account/session
  names, prompts, raw wire fields or free-form strings, including in logs.
* **Clear** via an isolated explicit maintenance operation using the same
  state directory and full source/limits configuration and lease. No GUI,
  automatic launch or settings writes. Unlink only the validated managed
  leaf, even if its payload is corrupt. Absence succeeds without creation,
  busy or unsafe state fails without cleanup. Sync the directory and report
  uncertainty on failure. No globbing. Next load is cold.

Keep pure eligibility and decode decisions in `gauge_app`, descriptor and
lease operations in the host, byte observation beside scanner reads. Keep
snapshot arithmetic with its owner. No verification imports in runtime.
Job scratch expires on return. Copy admitted values into owned storage,
release staged allocations and descriptors on every exit, drain before
lease release. Preserve existing GUI, CLI forms and preference formats.

## Acceptance before integration

1. Extend pinned Lean checks or add a small companion theorem for unchanged
   half-open membership under the cutoff conditions and checked daily fold
   equality. Exercise production boundaries at zero, maxima and overflow.
   Model denial, probe, miss, hit, invalidation, cancel, stage, interrupt,
   rename, reopen and clear in Quint. Assert no denied mutation, no stale
   acceptance and only whole generations visible. Check Rust simulator and
   TLC witnesses, replay init and every action through production decisions
   with independent expected observables. Filesystem and digest assumptions
   require native tests. Preserve all prior proofs, assertions and controls.
2. In checked and optimized modes use isolated synthetic fixtures, fixed
   clocks and public parser, worker and headless maintenance paths. Recreate
   the comparison's 12 Opus 4 records. Require 153,000 input, 12,000 output,
   $3.195 total and UTC buckets $1.7325 and $1.4625. Compare full cold and
   restarted results and subsequent refresh. Count parser calls to require
   zero body parses on a real hit. Record bytes, cold/warm time and peak
   storage at fixed sizes. No speed claim from timing alone.
3. Require cold agreement after append while closed, truncation, rotation,
   same-size middle rewrite with restored mtime, mask/request/rate/schema
   changes, midnight, rollback and future events. Exercise deletion, short
   reads, pending and malformed lines, unsupported prices, bad framing,
   trailing data, forged counts, oversized inputs, allocation failure and
   cancellation. Test semantic corruption with recomputed checksum. Seed
   privacy sentinels and inspect final bytes, stages and diagnostics.
4. Cross every reserved name with input and both limits forms where
   reachable. Cover absent leaves and parents, alternate spellings, links,
   directory swaps and post-parse replacement. Compare directory entries,
   bytes, inode and modes before and after denial. Inject interruption before
   and after rename, stale stage collision, busy lease and repeated clear.
   Verify cold recovery and intact preferences, order, selection and limits.
   Mutate the settings-name guard for an absent input and require the
   named alias-denial oracle to fail specifically on unexpected admission.
5. Independent design review precedes code. Coordinator owns diff and the
   gauge-app, usage-sources and usage-snapshot gates and full integration
   suite. Keep generated evidence under `.raven` with exit status and complete
   log path per check. No checks run or coverage claimed in this design.
