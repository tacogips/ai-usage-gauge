# Local usage ingestion

Design for independent review. The acceptance criterion is **equivalence to a fresh forward scan**. Given the same explicit inputs, coverage and stable file versions, a successful refresh publishes exactly the same ordered events, attribution, incomplete tails and data-quality counts as reading each file once from byte zero. Chunk splits, polling frequency and previous failed attempts cannot change that answer. I/O statistics and generation numbers describe the actual attempt.

## Boundary and evidence

Read paths below relative to `.raven/reference/crates/ai-usage-core/src`.

| Evidence | Decision |
| --- | --- |
| `scanner/log_reader.rs`, `file_scan.rs`, `mod.rs` | Complete LF records, per-file context, coverage, observed size distinct from committed offset, 256-byte boundary, reuse/resume/rescan |
| `scanner/claude.rs`, `codex.rs`, `antigravity.rs`, `types.rs` | Typed fields, source identities, effort, token columns and source-specific winners below |
| `aggregation/snapshot_scan.rs` discovery, scan_file caller and insert_dedup | Merge across files after local reduction. Make precedence deterministic even if callers enumerate differently |
| `../tests/scanner_tests.rs` | Compare incremental and cold scans, including pre-cutoff context, long metadata, backdated appends, corrections and tail read counts |

The reference app's `design-docs/specs/design-rust-tauri-migration.md` scanner section supplies the file-stem fallback and coverage policy. `design-pure-gpui-migration.md` requires preserving missing Claude session identity. Follow `odin/usage_windows/design.md` and its PricedEvent contract. The future usage_snapshot caller prices the complete replacement view, maps UTC seconds/nanos, agent, model, original session, four counters and optional directory/effort, and flags missing session coverage. It must replace prior contributions even when counts decrease. The dashboard and resident_app consume accepted snapshots through their own publication lifetimes.

One headless Odin package owns the scanner, private file adapter, framer, JSON reader, three source decoders and pure reduction procedures. Keep helpers private. Separate importing packages for consumer and replay use production decisions. No runtime imports of verification tools, UI, pricing, database or provider clients. No implicit roots, environment lookup, clock, directory traversal, credentials or live data. The host selects exact local files, supplies workspace attribution, resolves local calendar boundaries and can use separate scanners for recent, pinned and one-off history. No on-disk checkpoint format.

## Public contract

Proposed procedure signatures and value shapes, all in usage_sources.

| Operation | Contract |
| --- | --- |
| `default_limits() -> Limits` | Return the defaults below. Validate custom positive limits before allocation |
| `init(s: ^Scanner, limits: Limits, allocator: mem.Allocator) -> Error` | Zero destination only. Capture a freeing allocator. On failure release acquired storage and leave zero |
| `refresh(s: ^Scanner, files: []Location, coverage: Coverage, stop: Stop) -> Error` | Synchronous, single writer. Entire list replaces the previous selection. Empty succeeds and clears all entries. Stop is an optional non-retained proc(rawptr) -> bool and caller context |
| `view(s: ^Scanner) -> (View, Error)` | No allocation. Before first success return NoSnapshot. View contains generation u64, ordered []Event and []FileReport |
| `destroy(s: ^Scanner)` | Free all retained storage through captured allocator and zero the scanner. Safe on zero and after failure |

* Location contains absolute UTF-8 path, source enum Claude/Codex/Antigravity, u64 content_epoch, and Antigravity-only conversation string and optional absolute workspace. Require nonempty conversation for Antigravity. Reject unrelated metadata, embedded NUL in paths, relative paths, nonregular files and duplicate canonical paths. Resolve symlinks once and bind checks to the opened regular file. Caller chooses one of transcript.jsonl then transcript_full.jsonl per conversation as in `brain/<uuid>/.system_generated/logs`. Workspace is opaque attribution, never opened. Claude projects and Codex sessions accept explicit JSONL files. No filename-based source inference.
* Coverage contains optional inclusive UTC lower bound since and nonempty zone_id string identifying the caller's calendar rules. Absent since means all history. Compare Instant as (i64 Unix floor seconds, u32 nanos below 10⁹). Store only events at or after since. Always process earlier context. Any coverage change rebuilds, including narrowing, so pruning cannot hide a prior eligible version of a corrected key. Upper bounds and local-day selection belong to the caller.
* Event contains source, timestamp, session_id, request_id, message_id, model strings, optional directory and effort (presence plus string), and u64 input_tokens, output_tokens, cache_creation_tokens, cache_read_tokens, cache_creation_5m_tokens and cache_creation_1h_tokens. Source maps to agent strings claude, codex and agy. Identity is the exact tuple (source, session_id, request_id, message_id). Compare components by bytes, including escaped control characters. No ambiguous concatenation or hash-only equality.
* FileReport carries canonical path, source, step, old and new complete offsets, observed size, bytes read split into boundary and payload, tail state (empty, pending, discarding), and cumulative complete-line counts by disposition (blank, unrelated, malformed, oversized, context, missing_context, before_since, candidate). Include local unique count. All counts and byte positions are u64. A candidate includes duplicates. Reuse preserves counts, resume extends them and rescan resets them. Report malformed, oversized and missing_context as incomplete coverage to the caller. Never expose raw rejected text.
* View is read-only borrowed storage valid through failed attempts until next successful refresh or destroy. Copy strings before retaining elsewhere. Never copy a live Scanner, alias refresh inputs with writable staging, reenter from Stop, or use a scanner concurrently. Inputs live through the call only. Deep-copy paths, optionals, keys, carried strings and pending bytes. No retained slices into input, temporary allocator, read buffers or previous generations. No external callback receives tentative events.

## Checkpoints and publication

**I1.** For each selected file, complete offset C is zero or just after the last LF through observed size S. Always 0 ≤ C ≤ S. The checkpoint stores both, canonical path, source and options, coverage, epoch, device/inode, size and high-resolution modification/change stamps, last min(C,256) bytes ending at C, pending bytes or discard state, context, local winners and counts. Context and winners describe only complete rows.

Apply the first matching decision in canonical path byte order.

1. Rescan from zero on missing checkpoint, changed binding (including epoch, workspace, conversation or coverage), unavailable reliable metadata, replacement, shrink below **S**, invalid checkpoint bounds, or changed stamps at equal size. Clear every old contribution, pending byte, discard flag and parser field for that file in staging.
2. Reuse on identical binding, identity, size and stamps. No content reads.
3. For growth verify the saved boundary at C and pending bytes in [C,S) against the opened file. Mismatch means rescan. For an oversized pending record retain only discard state and a trailing sample of at most 256 bytes ending at S. Verify that sample too. A read error fails the attempt.
4. Otherwise resume from S with carried tail and context. Read exactly through the sampled end. Handle short positive reads in a loop. Zero before end is UnexpectedEOF. Maintain boundaries while framing. Recheck opened identity, path binding, size and stamps before acceptance, including reused files. Reject a detected concurrent change as Changed. The host retries. Never chase a growing end.

The fast path assumes stable local versions during refresh and append-only growth within an epoch. The caller must advance content_epoch on possible undetectable rewrites, including truncate-and-regrow with matching samples or preserved metadata. For untrusted history advance it every poll. Samples cannot certify arbitrary interior bytes. No filesystem-wide atomic snapshot is promised.

**I2.** Split bytes on LF only. Count bytes before LF including any CR against the line limit, then strip one final CR. Retain a final fragment even if parseable. Do not count or decode until LF. On byte limit + 1 discard through LF over any number of reads or polls, count oversized once at LF and resume on the very next byte. Never interpret the suffix as a row. A newline arriving alone commits the carried row once. Dropped locations lose their checkpoints on success.

**I3.** Begin with an empty candidate bank. Copy only selected reusable/resumable entries, preserving each file's local winners even when another file shadows them. Decode and reduce in byte order. Merge local winners in ascending canonical path order. Sort final rows by UTC instant then source declaration order and identity fields lexicographically. Increment generation once, including on reuse, and swap banks only after all checks. Failed attempts leave the prior generation, reports, borrowed pointers, checkpoints and view unchanged. Rebuilding the merge restores shadowed events when a winner disappears.

## Typed rows and corrections

Use a bounded JSON cursor with typed field readers and presence bits. Validate a single complete UTF-8 JSON object, escapes including surrogate pairs, nesting, delimiters and trailing whitespace. Skip unknown values structurally under the same bounds. Reject duplicate recognized fields after unescaping, wrong required types and noninteger counter lexemes including exponents. Parse digits with checked ranges, never via floats. Validate the complete typed row before mutation. Wrong discriminators are unrelated. Blank JSON whitespace is blank. Invalid syntax, invalid relevant fields or excessive nesting are malformed. Neither changes context or winners.

Require RFC3339 timestamps with explicit Z or numeric ±HH:MM, valid Gregorian dates, seconds 00–59 and optional 1–9 fraction digits. Convert offsets to UTC with checked arithmetic and right-pad nanos. Reject impossible dates and precision loss. Normalize effort by trimming whitespace and ASCII lowercasing, accepting only 1–32 bytes in [a-z0-9_-]. Non-string effort is absent. Keep nonblank cwd verbatim, blank/null/missing becomes absent. Reject other cwd types. Check the four primary counters sum within u64 before admission. Subtypes never increase that sum.

### Claude Code

ClaudeEnvelope requires type assistant, timestamp, and message with role assistant, string id, nonempty model and usage object. Optional sessionId defaults to empty and requestId defaults to message.id on absence/null. Preserve present empty strings. Use envelope cwd. Select string effort before perTurnEffort, then normalize once. Decode usage input_tokens, output_tokens, cache_creation_input_tokens, cache_read_input_tokens and optional cache_creation object with ephemeral_5m_input_tokens and ephemeral_1h_input_tokens. Missing/null counters are zero. All-zero usage is legal. Preserve creation total independently of subtypes.

### Codex

CodexEnvelope requires timestamp, type and payload object. Start each file with canonical filename stem as session, absent directory, no model or effort. Use the following transitions even across refreshes.

| Row | Effect |
| --- | --- |
| session_meta | A different nonempty payload.id starts a new session and clears model and effort before applying cwd. Same, missing, null or empty id retains session and turn. Always replace directory from cwd, clearing on omission. Never erase prior emitted sessions |
| turn_context | Nonempty payload.model replaces model and sets effort from payload.effort, clearing absent or invalid effort. Missing/null/empty model has no effect. Never take directory from the turn |
| event_msg with payload.type token_count | Require payload.info.last_token_usage and total_token_usage objects for usage. Missing/null info or either operand alone supplies no usage and is unrelated. Without active model count missing_context. Never borrow a future turn |
| Other | No effect |

Both usage objects decode the ordered u64 vector input_tokens, cached_input_tokens, output_tokens, reasoning_output_tokens, total_tokens. Missing components default to zero, explicit null components fail. Request is all five **total** values in canonical decimal joined by colons. Message is empty. Emit **last** input minus cached floored at zero, full cached as read, last output, zero creation and subtypes. Reasoning is already included in output. Preserve the reference floor even when cached exceeds input.

Totals identify a request. They are neither billable deltas nor required to increase. A repeated vector in one session replaces its entire previous row, including smaller last counts. A different vector, even a decrease, is a distinct key per `codex.rs`. No inferred negative usage, reset on decrease or total-only billing. A changed session permits the same vector again after a fresh turn. Clearing stale turn on changed id deliberately strengthens Rust update_meta. Reusing an earlier session id restores its identity namespace, never its turn.

### Antigravity

TranscriptRow requires signed i64 step_index, source MODEL, created_at timestamp and nonempty model. Use supplied conversation as session, signed canonical decimal step as both request and message, supplied workspace as directory. Read input_tokens, output_tokens, cache_read_tokens and cache_creation_tokens as optional signed integers, absent/null zero. Require each in [0,2147483647] and at least one positive. Reject invalid counts, ignore all-zero rows. Strip exactly one case-sensitive trailing -xhigh, -high, -medium, -low, -max or -minimal into effort. Reject an empty remaining model. Creation subtypes are zero.

**I4.** Filter candidates by since before insertion. For Claude keep greatest timestamp, resolving equality by later traversal. For Codex and Antigravity take last occurrence even if backdated. Apply the same rule locally and globally. Thus each key contributes once. Corrections replace all fields together. No addition of versions, monotone maximum of counters or eviction on malformed data. These rules are maxima over (timestamp if Claude, canonical path, byte offset), so merging file winners equals reducing the ordered stream.

## Resource limits and failure order

Limits defaults are 128 files, 32 KiB read chunk, 1 MiB per physical line, depth 64 including root, 65,536 local winners summed over files, 64 MiB retained variable bytes per bank and 256 MiB total scanner allocation budget. Permit smaller test limits down to one, with depth capped at 64. Include paths, context, boundaries, tails, keys and event text in variable bytes. The total cap includes both banks, scratch, allocation capacity and indexes. Track requested live bytes including temporary growth before freeing old storage. Exclude allocator internals, fixed scanner header, bounded call stack and OS buffers. Use checked sizing against native int, signed file offsets, u64 and remaining budgets. No implicit temporary heap. Use a fixed depth stack and at most one physical row plus one line-sized decoded string buffer and one chunk outside retained tails. One file handle at a time, close on every path.

Use bounded storage with reclaimable replaced strings or compact before declaring exhaustion. A million corrections to one short key must not consume a million entries or strings. Use a capped identity index with full equality and bounded probes, reuse slots for replacements, and store global winners by reference into the same bank. Cap global references by local winners. Reserve before mutation, check every allocation and release staging on failure. Destruction and rollback require no successful allocation.

Cold work is linear in file bytes plus index operations and sorting. With F files and E local entries, sorting costs O(F log F + E log E) comparisons. A bounded open-addressed index can take O(E) probes per candidate in the worst case. Reuse copies at most one bank and reads no payload. Growth reads at most 256 boundary bytes plus max(line limit,256) pending validation bytes per file plus appended bytes on successful resume. A mismatch adds one cold pass. Choose forward streaming over the reference reverse and binary-search shortcuts to handle unordered timestamps and reset context without an unbounded pending list. Total cold bytes scale with input size. Check stop before each file, chunk, row reduction and publication, and during long merge/copy loops.

**I5.** Return the first detected fatal error. No partial result.

1. Validate lifecycle, limits, generation increment, coverage and location shapes before opening files. Return InvalidState, InvalidLimits, Overflow or InvalidInput. Check cancellation next (Cancelled). Resolve in supplied order, then reject duplicates before scanning.
2. Process canonical files in order. Missing or inaccessible explicit input, stat/open/seek/read/close failure, premature EOF and detected changes fail the batch (IO, UnexpectedEOF or Changed). An invalidation decision itself is normal success. Preserve the original failure if cleanup also fails.
3. At LF classify oversized first, then blank, syntax, discriminator, relevant typed fields, context eligibility, coverage and winner in that order. Source-local numeric, timestamp and JSON errors skip exactly one row. No context update from a valid prefix with bad trailing bytes. Before any state growth check arithmetic, configured capacity then allocator result (Overflow, LimitExceeded, AllocationFailure). Never downgrade these failures to bad data or quietly truncate winners.
4. Finish merge, ordering, final metadata checks and cancellation check before the infallible swap. Report failure directly to the host so it can label the last good snapshot stale.

## Acceptance and independent checks

Place the runnable importing main under `odin/usage_sources/consumer`. Its only input is a synthetic fixture directory supplied by the test harness. Exercise init, defer destroy, refresh and view with real files from all three sources in one selection. Assert the exact field values, reports and exit nonzero on any discrepancy. Emit a deterministic summary without paths or payloads. Run from check.py as an external binary. Keep fixture generation and oracle independent of production decoding.

| Integration sequence | Required observations |
| --- | --- |
| Cold mixed fixture | Claude input 4, output 2, creation 5 (2 short and 3 long), read 1. Codex session s, cwd /work, turn m/high, last input 10 cached 3 output 2, reasoning 1, total vector 10:3:2:1:12. Antigravity step 7 gemini-xhigh input 4. Expect three keys, Codex 7 uncached, gemini with xhigh, primary sum 28. Equal instants expressed with different offsets compare equal |
| Poll, split and append | Repeat unchanged with zero reads. Split each row at every byte including UTF-8, escape and CRLF boundaries. Test chunk size one, multiple empty polls and final LF alone. Compare every successful prefix against an independent cold oracle, including tails, context observable by next append and dispositions |
| Rewrite and deletion | Shrink only pending bytes, truncate to zero, rotate inode, change equal-length content, grow after boundary or pending mismatch, bump epoch after interior rewrite, change source, workspace, zone and since both ways. Assert Rescan and absence of stale keys. Omit a winning file to restore shadow. Missing still-selected file must fail. Empty selection clears |
| Identity and corrections | Claude older ignored, equal-time later wins, newer smaller counts replace. Include missing request/session, non-string effort fallback, invalid string precedence and delimiter collisions. Reverse caller order for duplicate files with distinct paths. Same Antigravity step backdated replaces, different conversation survives. Compare all fields and totals after each |
| Codex transitions | Pre-since long meta and turn A, eligible token, turn B, resume without new turn. Repeat watermark with last input 6 cached 2 output 1 and expect 4/2/1 replacing 7/3/2. Vary only reasoning in total, decrease vector, cached greater than input, same-id metadata, changed id then token before and after new turn, repeat old vector across sessions, null info, malformed meta and independent files |
| Isolation | Interleave good rows with unrelated nested lookalikes, duplicate escaped names, malformed UTF-8, unpaired surrogates, trailing garbage, depth limit and limit + 1, invalid leap dates, zone offsets, 1 ns fractions, u64 max and overflow, subtype accounting, Antigravity negative, all zero and i32 boundaries. Assert next valid row survives and context is unchanged |
| Bounds and rollback | Exact line cap, cap + 1 and multi-megabyte discard across polls followed by valid LF row. Stream far beyond memory budget with constant live keys. Measure peak and read counts. Fill file, entry and text limits exactly then exceed. Fail each allocation ordinal through init, staging, replacement and merge. Inject short reads, EOF, changed metadata, cancellation and close failures after earlier files succeeded. Assert old view and offsets intact, retry parity, zero leaked handles and bytes. Poison caller inputs after refresh |

Keep pure production procedures for checkpoint selection, frame action, session transition, winner choice and uncached input available to importing replay through value inputs. Model independent observables including prior state, op and inputs, committed offset, pending/discard state, active session and turn, winner and failure. Quint init/step/safe and named _run witnesses must reach reuse, resume, reset, correction, overflow rejection and rollback. Compare real transitions after every action. Use standalone Rust simulation and finite TLC bounds, Raven checks and native replay. Preserve minimized regressions under package tests.

Lean obligations for independent review include chunk partition invariance of LF framing, rollback preserving committed state, winner reduction over concatenation, session change precluding stale attribution, and uncached + cached = max(input,cached) over naturals. Differentially exercise theorem functions against production decisions at zero, equal, reversed and maximum bounds. Proofs over values do not establish JSON, filesystem stability or allocator behavior. Test those natively. Require pristine pass, targeted mutant failure and restored pass with fixed proofs.

Implementation verification follows the unchanged migration gate, both Odin optimization modes with allocation tracking, external consumer and dependency inspection, Raven application checks and `mise run test`. Keep generated evidence under `.raven`, use checkout-hashed scratch from scripts/odin_paths.py and mktemp, run foreground to exit and record complete log paths and statuses. This document records design decisions only.
