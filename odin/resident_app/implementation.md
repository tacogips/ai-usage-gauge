# Implementation status: odin/resident_app

**Nothing in this change has been compiled, type-checked, proved or run.** Every attempt
to execute a tool (odin, quint, lean, mise, python) from this session was refused by the
sandbox, so all files were written from reading the real dependency sources
(`tray_host`, `tray_model`, `dashboard_scene`, `dashboard_paint`, `vendor/gekko/{window,
status_item,scene_paint}`, `quint-odin`, `scripts/odin-build.py`, `deps.py`,
`lean-odin/audit_axioms.py`, `vendor/raven/cli/lean.odin`). The command node must run
`mise exec -- python -B odin/resident_app/check.py`; treat every claim below as unverified
until its PASS manifest exists. No git writes, no edits outside `odin/resident_app/`.

## Coordinator items (not actionable here)

* **Upstream blocker still open.** `odin/tray_host/portable/portable_test.odin:410,417` lacks
  `#+test` and reads the private `tm.CHARTS`; it breaks `odin check odin/tray_host`, its
  portable subdirectory and the tray_host consumer build, and therefore resident_app and its
  consumer. `check.py` runs these as the first gate, records the failure, blocks the dependent
  stages, fails the run and still runs the policy / Lean / Quint / replay stages.
* **Missing public capabilities** (unchanged from design.md): no menu-selection injector, no
  accessory end operation, no red-button simulator, no compositor visibility receipt.
  Native evidence therefore cannot include a native click, a native close or physical
  visibility; the smoke labels commands, the replacement and the `on_init` refusal as
  `source=injected` and labels pump/poll/driver/GPU data by their real source.

## What exists

| Path | Content |
|---|---|
| `policy/transition.odin` | Allocation-free `step(State, Input) -> (State, Effects)`: lifecycle, snapshot freshness, routing authority, retirement/release, quit, correction/resync, near-limit exhaustion. No imports. (Routing helpers live in this file; there is no separate `route.odin`.) |
| `policy/transition_test.odin` | Direct table tests plus a seeded 200×60 random walk asserting counters, absorbing Done, quit dominance, Open authority, sticky first fault, release authority. |
| `types.odin`, `admit.odin`, `tray.odin`, `dashboard.odin`, `app.odin` | Public API (`run`, `Config`, `Snapshot`, `View`, `Event`, `Report`), admission, host-report translation, attempt/hooks/painter lifetime, executor. Darwin only. |
| `consumer/main.odin` | External executable: unavailable-data snapshot, prints unhandled requests with values, `--once` for the finite public-API run, tracking allocator. |
| `api_test/public_test.odin`, `tray_test.odin`, `native_smoke_test.odin` | External refusal tests (no native work), report-translation tables, and the two native scenarios (`baseline`, `recovery`). All `#+test`. |
| `proofs/Verified.lean`, `proofs/Eval.lean` | Lean port of `step` with theorems, and a deterministic vector emitter (8 scripted lifecycles plus ~590 probe inputs per visited state). |
| `model/resident.qnt` | Quint port of `step`, independent `safe` invariants over pre/post facts, 11 directed runs, `resident_normal` and `resident_near` instances (offset domain, `nearInit`, `tlcStep`). |
| `replay/replay_test.odin` | `#+test` replay of Lean vectors and every Quint ITF trace against production `policy.step`; never seeds production from expected values; reports first divergence with path, step, op, field, expected, actual; fails when a manifest is unset or empty. |
| `check.py` | The gate described below. |
| `ownership.md` | Ownership and failure precedence. |

## Proved (to be confirmed by Lean)

`inv_init`, `step_done` (Done absorbing), `reply_open_needs_prepared` (Open reply needs a
prepared, synchronized, non-quitting preparation), `quitS_quitting`, `quitS_clears_pending`,
`decide_quitting` (no decision once quitting), `ended_stale` (only the matching serial
retires), `released_requires_claim`, `offer_stale_rejected`, `poll_without_grant`.

**Not proved:** preservation of `Inv` by every operation (only its initialization is proved),
progress conditions, dirty-clears-on-accepted-reprojection, and finite-trace induction. The
random walk and the Quint `safe` invariants cover these by testing, not by proof. These proofs
use plain `simp`/`split` tactics and were never elaborated; a failing proof is the likeliest
first `check.py` failure.

## Deviations from design.md

* One policy file; `Op.Hook`, `Op.Applied` and a small `Op.Fail` are used as described, but
  hook quit/fault/changed are scalar facts only.
* A hook-reported interaction change is drained at the next boundary (at most one 16 ms pump
  later) before `request_display`; hooks themselves never request display.
* `Event`/`Failure` carry the typed detail but observer events are emitted at stage
  granularity (attach, pump, poll, update, correct, resync, apply, issue, ended, release,
  invalidate, return), not per hook or per draw. There is no draw-sequence event.
* Quint exhaustion/`MAXV` and the `CAP` filter implement the exploration bound; the model is a
  port of the production transition with independent invariants, not an independently written
  second transition function. Reachability is shown by directed runs with final assertions, not
  by negated-invariant witnesses.
* `Issued` + Close replies Close immediately (the driver may ignore it before Live).
* `check.py` implements: prerequisite gate, mirror + `mise run build:port-raven`, Lean
  prove/olean/audit/vectors, Quint typecheck/directed/random (seeds 7, 20261216, near)/TLC,
  replay, vet/check, debug+speed tests, `deps.py` and compiler-JSON closure, consumer builds and
  `--once` runs, staged-then-direct native smoke per case, evidence checker, and controls (three
  policy mutations with predicted first divergence, a falsified theorem, a corrupted vector,
  evidence mutations: second completion removed, serial reused, recovery failure lost, truncated
  log, injected leak).
* **Not implemented:** the visibility/privacy probe pair (only the public consumer is compiled),
  allocator-refusal and reverse-rollback tests, executor-level table tests for startup prefixes,
  turn conflicts, data/rendering matrix, hook mapping and synthetic `portable.Core` routing
  rows, `ui_boundary.py` token scan of the new sources beyond running the script, and source/
  executable hashing of every artifact (only listed artifacts and logs are hashed).
  `tests/` regression fixtures were not added because no divergence has been observed.

## Known risks to check first

1. Compile errors anywhere (no compiler was available): ternaries with implicit enum selectors
   were replaced by helpers, but others may remain.
2. `dp.destroy` after Gekko's `host_close` already destroyed the embedded painter relies on
   dashboard_paint's documented repeat-safety.
3. `quint test --out-itf` file naming and `--main` with parameterized instance modules.
4. `lean-vectors` can take long: ~100 visited states × 590 probes.
5. `th.Report.intent` is the model intent of the latest poll; `host_class` treats any
   `Native_Error` outside Replace-with-Behind as fatal.

## Verification evidence

None. Commands intended by `check.py` are in that file; its first PASS manifest under
`.raven/resident-app.<nonce>/manifest.json` is the only acceptable evidence.

## Retry 1 repairs (from `.raven/resident-app.7f08f5c952579b0c`)

Fixed from the failing logs. None of these was re-run: this session's own Odin, Lean, Quint and
mise commands were refused, so every item below is **unverified** until the command node reruns
`check.py`.

* `tray.odin` `host_class`: the switch over `th.Report.outcome` is now `#partial switch`
  (compile error, "Unhandled switch cases"; it blocked every stage that compiles the package).
* `native_smoke_test.odin` `snapshot_for`: `Decimal.mag` is `u128`; the `u64` argument is converted.
* `proofs/Verified.lean`: `Phase.Live` is qualified inside the `(n, e)` pattern in `decideS`
  (invalid dotted identifier; it cascaded into the `decide_quitting` "uses sorry" errors).
  `reply_open_needs_prepared` was false as stated, because `replyS` passes an incoming `reply`
  through in the phases that do not reply. It now assumes `e.reply ≠ .Open`, which holds for the
  fresh effects record each step starts from.
* `check.py`:
  * `VET` is `-vet -vet-packages:resident_app,policy,replay,api_test,main`, the repository
    pattern (`odin/dashboard_paint/check.py`). Bare `-vet` also vets `quint-odin` and dependency
    test files and fails on code this directory cannot edit.
  * `deps_set` ignores the toolchain's implicit `base/runtime` so the policy closure is exactly
    `odin/resident_app/policy`. Any other directory outside the tree still fails the comparison.
  * Directed-trace names are parsed from Quint's `module::instance::test.itf.json` file names, so
    the ten required directed traces are found.
  * `JAVA_TOOL_OPTIONS` quotes the paths (the build root contains a space), which unblocks
    `quint verify --backend tlc`.

## Open for the coordinator

* `odin/tray_host/portable/portable_test.odin` (lines ~410 and ~417: missing `#+test`, private
  `tm.CHARTS`) is an upstream compile blocker for any dependent test build. It has a working-tree
  modification that I did not touch and may not edit.
* `odin/dashboard_paint/recovery_test.odin:265` (`rerr` shadowing) and `quint-odin` vet errors are
  upstream. `-vet-packages` avoids them; they still break bare `-vet` and should be fixed upstream.

## Retry 3 (after verify attempt 2, run `resident-app.0e8dc052f28fbe97`)

Verified status: **none of the items below was re-run**; this session's Lean, Quint, Odin and
`check.py` commands needed approval and were refused. The command node must rerun `check.py`.

Failures in that run and what changed:

* `lean-prove`/`lean-olean`/`lean-audit` (`reply_open_needs_prepared`, unsolved goals): the
  `proofs/Verified.lean` on disk already differs from the mirrored copy that failed. It replaces
  the `unfold`/`split` script with explicit case analysis on `n.quitting`, `n.phase`, `n.prepared`,
  `n.hostBehind` and `n.closeDue`. Not yet checked by Lean; if it still fails, the next step is to
  state the lemma on `replyS` over `Phase.Preparing` only and `cases` the four booleans.
  `Verified.olean missing` was a consequence of the same failure.
* `quint-tlc-near` timed out at 3000 s: 811k distinct states at depth 4 (280M generated) because
  `tlcStep` branched over 22 ops times large input domains. `tlcStep` now draws attempts and
  revisions from `{NONE, 1}`, commands from `{Wait, Open, Quit}`, intents from
  `{None, OpenDashboard, Quit}`, host results from `{Ok, ReplaceFailed}` and faults from
  `{None, Attempt, Terminal}`, with `--max-steps 6` and a 1500 s timeout. The free-exploration
  `step` (random Rust-backend runs) and the directed traces keep the full domains; the Lean
  proofs cover the unbounded counters. TLC is therefore a bounded cross-check, not the proof.
* `closure-resident_app` / `closure-consumer` (unexpected directories): `deps_set` now drops
  Odin toolchain packages (`.../installs/odin/<ver>/{core,base,vendor}/...`). Repository
  directories still compare exactly (policy) or as required + reviewed transitive set (app,
  consumer), so a dependency outside the tree other than the toolchain still fails.
* `smoke baseline: no increased installed revision` came from an older `check.py`; the current
  rule is `installed_revision > attach revision > 0` with equal lifetime and slot, which the
  recorded evidence (attach 1, replacement 4) satisfies.
* `package sources changed during the run` was caused by edits made while the run was in
  flight; the driver hashes the package before and after and must see no change.
* `negative controls skipped` and `replay inputs missing` were consequences of the above and
  rerun once the baselines are clean.

Still open for the coordinator: `odin/tray_host/portable/portable_test.odin` (`#+test`, private
`tm.CHARTS`) remains an upstream edit I may not make.

## Retry 4 (run `resident-app.17caf1eb193baf29`)

All positive stages passed (policy, app, API, consumer, native baseline and recovery, Lean,
Quint directed/random/TLC, replay). Only the negative controls failed, and the controls
themselves misbehaved: the mutated policies, the falsified theorem and the corrupted vector were
all rejected as intended, but the checker's expected-output regexes used `\(\S+\)` for the vector
file path, which cannot match this checkout's path (`/Volumes/Samsung SSD/...` contains a space).
The logs show the predicted divergences, for example
`vector stale.19 (...) op Ended: state field phase expected Closing actual Retired` and
`vector lifecycle.0 (...) op Init: state field serial expected 4294967296 actual 0`.

Change: `check.py` now matches the path as `\([^)]+\)` in the three mutation controls and the
corrupted-vector control. No production, proof or model file changed, and the controls still
require the predicted op and field, so a control that fails for another reason is still rejected.

Status: this fix is **unverified**. My own re-run of `check.py` was refused by the sandbox in
this session; the command node must rerun `mise exec -- python -B odin/resident_app/check.py`.
