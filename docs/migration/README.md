# Gauge migration and acceptance plan

**Status (25 December 2026, `f4f6436`)**: The native Odin + Gekko macOS app has
reached feature parity with the archived Rust desktop application across local
scanning, snapshot pricing, resident menu bar + stay-open translucent popover,
interactive Metal dashboard, settings persistence, concurrent provider rate-limit
polling, and async remote SSH sync. See:
- [Dashboard & Settings capture gallery](dashboard/README.md) — refreshed Metal screenshots (`f4f6436`)
- [Rust parity design](rust-parity-design.md) — completed parity wave (multi-select filters, custom model colors, directory labels, view/collapse persistence, remote SSH worker, `FoldPlan.lean` proof)
- [Rust vs Odin release build analysis](rust-vs-odin-release-analysis.md) — binary/bundle size (`-84.8%` `.app` bundle) and runtime CPU/memory (`-70.7%` dashboard RAM, `-96.9%` idle CPU)
- [macOS comparison](macos-comparison.md) — historical 19 December checks and 25 December closure notes

Remaining items from the original plan are limited to optional packaging/distribution
gates (sandboxed App Store build, optional headless HTTP/browser dashboard if still
desired, and release signing/notarization).

## Evidence and decisions

The [Raven migration](ravendone-ai-usage-gauge.md) tracks the formal verification
bootstrap, discovery and remaining integration checks.

The earlier reference fd49d63 predates the vendor login work. Use
[the newer Rust tree](https://github.com/tacogips/ai-usage-gauge/tree/f30689398f1c79a65fde283a91ebb981c1e15643)
for feature review. [Sources](sources.tsv) indexes design and QA, screenshots,
plans and dispatch manifests, historic Riela workflows, crates, web sources
and verification inputs. [Cases](cases.tsv) indexes headings, checkboxes,
dispatch dependencies, route matches and test declarations with source lines.
Regenerate with `python3 -B scripts/migration_inventory.py` from a clone with
the reference commit. Add `--check` for a reproducibility check. Area tags
are search hints derived from text. A checkbox, test name or screenshot
does not establish Odin coverage. Reconcile every relevant row with a
passing fixture or an explicit replacement decision before closing its area.

Old Swift, Tauri, GPUI and React plans overlap. Use the newest observable
behavior for conflicts, preserve useful earlier interactions such as range
pan and filter persistence, and drop requirements tied to obsolete build
tools, process topology, wire formats, command spelling or cache layouts.
No old database importer is required. Keep original user files untouched.

## Delivery order and gates

1. **Sources**. The [scanner](../../odin/usage_sources/scanner.odin) at
   `d45b867` passed [independent review](../../odin/usage_sources/review.md).
   Its [incremental fixtures](../../odin/usage_sources/scanner_test.odin)
   compare split records with a cold scan. The [I/O fault tests](../../odin/usage_sources/scanner_io_faults_test.odin)
   cover truncated files, replaced files and early descriptor closure. At `0f84545`, `mise run verify:usage-sources`
   passed 68 tests per build, 1,000 replayed traces, the bounded state search
   and an audit of 280 Lean theorems. Keep these checks in the full suite.
   Callers must provide explicit roots and deterministic
   file identities for Claude Code, Codex and Antigravity. Carry Codex context
   across split lines, distinguish request repeats from legitimate machine
   duplicates, report malformed records, and replace contributions on truncate
   or rotation. Compare every incremental result against a cold scan including
   incomplete UTF-8 tails and cancelled reads.
2. **Snapshot**. The [implementation](../../odin/usage_snapshot/build.odin)
   and [review](../../odin/usage_snapshot/review.md) cover snapshot publication.
   Run `mise run verify:usage-snapshot` for the standalone checks. The
   [model gate](../../odin/usage_snapshot/check.py) requires a clean base
   model and an initial-state counterexample after reversing the serial
   bound. Scanner-to-UI acceptance remains a separate step. Reconcile
   by source, machine, session, model and effort before aggregation. Price
   input, output, cache read and creation separately with explicit decimal
   rounding, upper tiers, aliases, Antigravity and versioned offline rates.
   Show unpriced counts. Compare full and incremental totals, cross-midnight
   blocks, local DST boundaries, rolling budgets, pinned history and reset
   cycles. Prove conservation and check overflow before publication.
3. **Resident**. Wire gauge_app to the same snapshot for tray and dashboard.
   Run with a synthetic directory, append a record while closed, reopen and
   check labels, rings, ratio text and totals. Test launch at login, duplicate
   launch, settings edits, reopen during close, quit during refresh, idle
   resource release and zero background rendering. One owner accepts a
   generation once. Retire the Rust child control protocol. Gekko owns all
   platform rendering, including transparent surfaces. Verify the actual
   composited window over light and dark backgrounds on macOS, hit testing,
   display scale changes and sleep/wake before claiming translucency.
4. **Storage**. Parallel to snapshot work, separate durable user preferences
   from disposable derived data. Persist selected sources, display names,
   dashboard state and reset policy. Key indexed sessions by source identity,
   schema and pricing generation. Crash between staging and commit, reopen,
   compare with a cold rebuild, clear derived data and retain settings.
   Measure cold and warm load, filtered query latency and resident memory at
   fixed corpus sizes. Avoid reparsing unchanged session bodies.
5. **Limits**. Independently implement Claude, Codex, Gemini, Muse and Kiro
   adapters behind typed capabilities. Test vendor-specific windows, Codex
   reverse-log fallback, throttle, request coalescing, malformed or oversized
   responses, stale samples and reset times. Distinguish explicit sign-out
   from transient failures. Require user action for login. Recheck only the
   selected provider, invalidate its cached auth error only on success and
   leave other observations intact. Use fake clocks and fixture transports.
6. **Remote**. Build a registry with list, inspect, add, edit, enable, disable,
   remove, probe and refresh. Deduplicate aliases and source roots, validate
   configuration before replacement and fence late results after edits.
   Exercise local plus two simulated SSH sources, one unreachable and then
   recovered. Expose per-machine freshness, partial and total failures,
   coalesced refresh and last known values. Never publish a partial scan as
   exact. Replay the remote validation screenshot sequence with fixtures.
7. **Query and views**. Share one typed query layer between desktop, CLI
   and optional headless service. Cover config check, snapshot, dashboard
   launch, health, load progress, refresh, limits, machine administration,
   recent/day/period, metrics, cost series, budget, chart colors, directory
   names, dashboard state and cache clear. Keep mutations explicit and local
   by default. Exercise the same fixtures from every surface. Preserve a
   browser-accessible dashboard for headless use. On macOS test light/dark,
   model colors, effort grouping, stacked series, tables, sidebar and grid,
   collapse, range pan, filters, pie selection, suppression of stale async
   results and restore after relaunch. Compare visible totals across views.
8. **Ship and foundation**. Build from recursive submodules without sibling
   checkouts. Separate direct distribution and sandbox capabilities at build
   time. Exercise granted folders, bookmark expiry and revocation. The sandbox
   omits external commands, SSH and embedded CLI. Test supported HTTPS sources
   using explicit grants. Gate direct packaging, headless CLI smoke, native
   app launch, sandbox packaging and site/download consistency separately.
   Keep signing and release publication outside migration tests.

## Workflow and verification

Use the scanner → snapshot → app queue for the first usable vertical slice.
Storage, provider observations and remote registry can develop against
immutable fixtures. Integrate each only after its dependency gates pass.
Use the bounded envelope and explicit scope of
[Riela usage observations](https://github.com/tacogips/riela/blob/627cecc50f3877a9713f8f1dfd81c9e1d657236b/Sources/RielaCLI/XGatewayUsageCacheExchange.swift)
as a reference for cache isolation. Key by account, source and provider
without persisting credentials. Derive freshness from each provider's window.
Reuse the historical remote validation loop's degraded and recovered cases.
Require actual command success and explicit independent approval for each
increment. Retry rejected work with the failure evidence.

For each area link the implementation commit, fixture and observed result.
Run Lean for arithmetic and reduction properties, Quint replay
for ownership and recovery, and debug Odin tests (optimized in the release check). Check a
passing baseline, a targeted failing mutation and the restored baseline.
Run the repository suite before merging implementation changes. Keep visual,
performance and distribution evidence separate from model results.
