# Gauge verification with Raven

The [direct-output migration](ravendone-ai-usage-gauge.md) supersedes the storage, bootstrap and TLC instructions in this record.

The pinned Raven builds into ignored `bin/` before storage preparation.
`mise run builds:prepare` then runs `raven builds prepare` and `raven init`.
The CLI manages placement, migration, Lean audits and Quint shrinking.
The dependency checker and the bundle and resident checks use its native
commands. The bundle still validates and holds its output directory descriptor
through publication. Starter replays use the import package from `raven init`.
Replay programs that share Gekko types continue to use Gekko's pinned decoder.

## Replaced tasks

Inspect the entries with `mise exec -- bin/raven verify --list` after bootstrap.
`mise run test` depends on `verify:formal`.

| Removed task or step | Coverage |
| --- | --- |
| `verify` and its starter invocation in `test` | `model` and TLC `check` for `specs/counter.qnt`, `build` and `replay` for `replay`, and `proof` and `bindings` for `proofs/Verified.lean` and `lean-odin/lean.odin`. `test` still runs `raven lean run` for the native ABI and edge-value oracle. |
| `prove` and `verify:lean` | `proof proofs/Verified.lean`. Other inventoried proof files can be selected by path. |
| `model` | `check specs/counter.qnt (--backend tlc)`. |
| `replay` | `model specs/counter.qnt`, `build replay` and `replay replay (specs/counter.qnt)`. |
| `verify:period-nav` | The `model` entries for `odin/gauge_app/period_nav.qnt` include its directed runs and 500 × 40 simulation. The `check` entry uses the bounded module with TLC. |

The copied setup script and build-path tests were removed after migrating their
callers. Raven owns the path-policy suite, and Gauge retains its bundle and
resident placement regressions. The matching core and advanced IR examples
now come from the pinned submodule. The copied `raven:spec` package is supplied
by the CLI.

## Remaining checks

Tasks that couple formal work to a native test, exported oracle, specialized
replay, or mutation control still run those checks. The usage scalar check
proves two fragments after concatenating them with the freshly extracted
kernel. The tray model check runs its Lean oracle driver after joining it with
the proved definitions. The tray-host evaluator needs the generated corpus from
`verify:tray-host`. The dashboard paint replay uses the same test hooks as
`verify:dashboard-paint`. The usage-window replay manifest is generated and checked in scratch
by its existing verifier. The resident model's initialized module instances
run their directed cases through Raven. Its guided simulations and TLC remain
in the resident harness because Raven discovery does not follow imported
actions or invariants. Negative ITF traces and the decoder fixture remain
in their existing suites. Gekko and Raven are separate checkouts.

## Defects found at the base

These defects predate the Raven migration.

- At narrow Settings widths, the equal-width usage bulk buttons clipped
  the None label. The compact layout gives None more room, and a regression
  checks the bounds and centre hits for all six buttons.
- The resident app control trees omitted the `sys_metrics` dependency,
  preventing the absence probe and geometry control from compiling.
- The tray model's credit source control swapped menu rows after strip
  values moved to `chart_remaining`. The source control now mutates the
  strip lookup, and a separate control checks the original menu row swap.

## Gekko gaps

This migration touches verification tooling and replay discovery. No Gekko
primitive or Emaki and Bukko deduplication is needed for these changes.
