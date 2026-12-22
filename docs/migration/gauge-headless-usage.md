# Offline gauge queries

First design, pending independent review before implementation. This covers
three queries from [migration step 7](README.md) and leaves the
[macOS comparison](macos-comparison.md) and existing proof contracts intact.

## Comparison checked against this checkout

The f306893 inventory in [sources](sources.tsv) names the Rust CLI dispatcher.
[Cases](cases.tsv) indexes its cli_tests.rs at 48 (create default config
without ccusage), 70 (native snapshot JSON) and 126 (all providers in limits
JSON). The supplied review identifies the spellings below. The inventory
does not establish exact historical bytes or exits. Retain the three
operations and native execution. Replace default creation with explicit
validation and report only observed windows, without empty provider records.

* In odin/gauge_app/app/main.odin, run_app sends no arguments to
  run_automatic. Explicit verbs fall through config.odin parse to Usage
  (exit 2). Accepted flags enter run_session, observe login state and
  eventually call ra.run. Dispatch the three verbs before either session.
* worker.odin refresh_worker already sums malformed reports with overflow
  checks and stores counts in quality diagnostics. Missing totals or
  inexact quality can fail **before** the unpriced branch. All four early
  quality returns precede codex_quota assignment. The app renders Error
  with a reason and only loads and merges limits on the ready path.
  Withholding spend is required. The CLI needs independent quota evidence.
* usage_sources/codex.odin parses cwd and effort. The worker groups UTC
  days by machine, agent and model as recorded in the comparison update.
  Session drill-down, local days and directory filters remain deferred.
  No identity fields need to cross this new boundary.

## Invocation and ownership

Accept only a leading `config-check`, `usage-snapshot` or `rate-limits`.
The last two allow one `--json` immediately after the verb. Then require
`--state-dir D` and 1–128 explicit inputs in existing parser order
(flags may interleave). Repeat `--claude FILE`, `--codex FILE` or
`--agy CONVERSATION FILE`. Allow one optional `--rate-limits FILE`.
Reject UI, budget, refresh and other options. Consume values by arity,
never strip flags from values. Preserve [argument and lock rules](../../odin/gauge_app/design.md)
including the full 512 KiB argument bound, absolute paths, identity and
alias checks. Apply regular-file and distinctness checks to explicit
limits too. Leave all old invocations unchanged.

1. Parse, acquire the existing private nonblocking lease and recheck inputs.
   Config check verifies paths, lockability and readable file handles only.
   Missing files admitted by parse fail here at runtime. Never create
   defaults. The retained gauge.lock inode is the only allowed state effect.
2. For either data query run one synchronous gauge.refresh with all configured
   sources, zero history offset, daily cycle and one UTC observation. Use
   only an explicitly named limits file (1–65536 bytes, no-follow, bounded
   exact read). Ignore the path synthesized by parse. Never consult HOME,
   saved choices, preferences, user caches, accounts, login services,
   providers, subprocesses, network or UI.
3. Keep a single bounded value snapshot in gauge_app with status, optional
   checked counts, optional selected totals and fixed quota slots. Copy
   scalar evidence before scanner/view expiry, including on quality failure.
   Keep the resident Result gate and displays unchanged. Share quota
   decisions with app/limits.odin without requiring a Bank or importing
   resident, platform or verification code into the query logic. The host
   owns descriptors, worker, scratch and config. Stage one bounded response,
   destroy owned resources, release the lease last and check the allocator
   before publishing. Suppress tracker locations and pointers for these verbs.

## Observable decision

Start empty on every invocation. Parse failure exits 2, contention exits 3.
Any hard failure (including I/O on usage files, overflow, allocation,
projection, cancellation before publication or cleanup) discards staged
data and exits 1. These paths have empty stdout and respectively
`invalid arguments`, `busy` or `unavailable` on stderr. A failed output
write also exits 1, with no retry or second document. Bytes already written
cannot be recalled. All normal records and diagnostics end in one LF.

* Usage is exact only after a complete scan, both selected and active totals
  present, both token and cost qualities exact in each, zero unpriced,
  cost for nonempty usage, and successful checked projection and conservation.
  Reject malformed, oversized, missing-context and pending/discarding tails
  even if a usable prefix exists. Report selected 30 UTC days including
  today, never pair selected tokens with active spend. Use selected total
  tokens and exact decimal USD without exponent or redundant fractional
  zeros. An exact empty interval has zero totals.
* Quota is independent of pricing. Accept complete validated observations
  only. Preserve [quota ordering](../../odin/gauge_app/quota.md), cache ties,
  60-second future tolerance, whole-observation replacement and staleness
  after 300 seconds or at reset. Validate timestamps, unique windows and
  finite consistent percentages in [0,100]. app/limits.odin decode_limits
  can skip bad fields and return true for an empty object. Require positive
  evidence for each emitted slot. Discard a malformed explicit document,
  retaining independently valid log data. Never infer missing windows.
* Exact usage and a valid limits input if supplied yield success, except
  rate-limits also requires at least one window. Otherwise a completed
  query exits 1 with `partial`, no totals of any kind and only known counts
  and valid windows. Use checked u64 malformed sum and max(selected, active)
  unpriced, never sum overlapping intervals. Omit unknown counts.
  Success exits 0. Both records use stdout only.

## Independent process oracles

Run the real gauge executable in checked and optimized modes with fresh
private empty HOME and separate private state and fixture directories under
.raven per case. Capture both streams byte-for-byte and wait for exit.
Use literal expectations below, independent of runtime encoders. Each row
is one line. JSON key order follows text field order. Window arrays use
claude, codex, gemini, kiro, muse order then fiveHour, weekly. Text repeats
the window triple as provider.kind=remaining% followed by fresh or stale.
Use shortest round-trip decimal percentages, normalize negative zero.
Omit absent fields and empty arrays.

Use A from acceptance_test.odin codex_head and codex_line(80000), with
all dates replaced by yesterday UTC (guard midnight rollover), LF terminated.
The independent gpt-5 input rate of $1.25 per million gives $0.10.
Use B equal to A with an unknown model. Use C exactly as follows.

```json
{"codex":{"observedAt":"2024-01-01T00:00:00Z","windows":[{"kind":"fiveHour","usedPercent":27.5}]}}
```

Append `--state-dir D --codex A` to each verb and format where applicable.
Config and usage use A alone. Limits adds `--rate-limits C`. Expected
exit 0 and empty stderr for each of these five invocations.

```text
config ok
ok days=30 tokens=80000 usd=0.1
{"status":"ok","days":30,"tokens":80000,"usd":"0.1"}
ok codex.fiveHour=72.5% stale
{"status":"ok","windows":[{"provider":"codex","kind":"fiveHour","remaining":72.5,"stale":true}]}
```

Usage success shows totals only. Limits success shows windows only.
Both verbs with B and C must exit 1 with empty stderr and exactly
the corresponding line below.

```text
partial malformed=0 unpriced=1 codex.fiveHour=72.5% stale
{"status":"partial","malformed":0,"unpriced":1,"windows":[{"provider":"codex","kind":"fiveHour","remaining":72.5,"stale":true}]}
```

With A and malformed C (`[`), require exit 1, empty stderr and exactly
`partial malformed=0 unpriced=0` or
`{"status":"partial","malformed":0,"unpriced":0}`. Require the same for
limits with A alone, including when C sits at D/rate-limits.json.

## Review and acceptance gates

* Add literal process pairs for malformed usage, truncated final row,
  mixed priced/unpriced, log-only quota with null info, stale/reset, zero
  and exhaustion, cache/log tie and invalid cache with valid log. Cover
  missing state or source, repeated flags, symlinks, aliases, missing files
  and held lease with exact exits and diagnostics above. Check unchanged
  HOME and state contents except the lock. Seed unique path, prompt, secret,
  account, session, conversation and cwd markers. Assert absence from both
  streams on every path. No free-form strings from inputs or errors.
* Exercise the public decision with fixed clock, boundary counts, injected
  allocation and write failures and stop before scan, during scan and before
  publish. Interrupt a real process at a deterministic prepublication
  barrier, require nonzero termination, empty stdout and immediate lease
  reuse. Keep test controls out of public flags. Preserve all UI regressions
  without launching UI for this increment.
* Keep pinned Lean arithmetic, snapshot and quota proofs and existing Quint
  replay intact. Check the new release predicate separately in Lean
  (totals imply every required condition, disjoint failure and success,
  overlap count bound). Model parse, lease, scan, quality, quota, abort and
  publish in Quint with init and recorded inputs. Check with Rust simulator
  and TLC, replay production decisions from inputs and compare every
  observable after each step. Native fixtures cover parsing, I/O and bytes.
  Mutate the partial branch to drop valid quota in an isolated copy.
  Require the B+C literal output oracle to detect the missing window,
  then pass unchanged on clean code. Preserve prior assertions and controls.
* Independent review must accept this contract before edits to runtime or
  tests. Coordinator owns diff checks, gauge-app, usage-snapshot, codex-quota
  verification and full integration. Retain complete logs and final exits
  under .raven. No verification is claimed here. Credits, configuration
  writes, discovery, services, dashboard changes and distribution are deferred.
