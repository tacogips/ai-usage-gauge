# ai-usage-gauge

Native macOS menu-bar and Metal dashboard application (written in Odin + [Gekko](https://github.com/tacogips/gekko)) for tracking local AI coding usage, costs, budgets, and live provider rate-limit quotas across **Claude Code**, **Codex**, **Antigravity**, **Gemini**, **Kiro**, and **Muse**.

| Dashboard (translucent macOS window & hover breakdown) | Settings (Budget & sources) | Settings (Menu bar) |
|---|---|---|
| ![Dashboard](docs/migration/dashboard/live-dashboard.png) | ![Settings](docs/migration/dashboard/live-settings.png) | ![Menu bar settings](docs/migration/dashboard/live-settings-menu.png) |

See the [dashboard capture gallery](docs/migration/dashboard/README.md), [migration plan and status](docs/migration/README.md), [Rust parity design](docs/migration/rust-parity-design.md), and [Rust vs Odin release build analysis](docs/migration/rust-vs-odin-release-analysis.md) (`~2.1 MB` single binary, `19 MB` menu-only / `40.6 MB` dashboard RAM, `0.00%–0.20%` idle CPU).

## Quick start (macOS)

Published releases support Apple Silicon Macs running macOS 26 or later.

```sh
git submodule update --init --recursive
mise install
mise run build:gauge-bundle
open .raven/Gauge.app
```

## Odin architecture

The [design contract](odin/usage_windows/design.md) covers usage window arithmetic.
The [local scanner](odin/usage_sources/design.md) incrementally reads Claude Code,
Codex and Antigravity records with a binary directory cache (`usage-cache-v2.bin`),
local timezone bucketing, and concurrent provider rate-limit polling.
Run `mise run verify:usage-sources` to check incremental reads, file replacement,
cancellation and replay.

The [snapshot package](odin/usage_snapshot/design.md) combines scanner results,
per-directory/effort/model/machine dimensions, and offline pricing into an immutable
usage report. Run `mise run verify:usage-snapshot` to check publication, pricing and
replay.

The native UI uses [Gekko](https://github.com/tacogips/gekko):
- **Menu bar & stay-open popover** (`odin/tray_model`, `odin/tray_host`): live quota icons/percentages, compact numeric credit rows, and a translucent stay-open popover so **Refresh** updates in place without dismissing the menu.
- **Metal dashboard** (`odin/dashboard_scene`, `odin/dashboard_paint`, `odin/resident_app`): 5 grouping dimensions (**Agents**, **Models**, **Machines**, **Directories**, **Efforts**), multi-select filtering, `Today` / `Yest` / `Week` / `Month` ranges, `15m` / `1h` / `6h` / `Day` granularities, `‹ › »` view-range navigation, deterministic vendor-scoped colors (`chart-colors-v1.json` & `directory-names-v1.json`), semi-transparent hover breakdown popups, collapsible/reorderable panels, and persisted filter/view state.
- **Settings & remote SSH** (`odin/gauge_app`): iPhone-style toggles for local sources + Kiro/Muse live polling, Daily/Weekly/Monthly/Custom Hours budget cycles, Clear cache, custom CLI paths, and async remote SSH sync.

```sh
mise run build:port-raven
mise run port:reference
riela workflow validate usage-windows --workflow-definition-dir .riela/workflows
```

The dashboard composition check runs in the default suite after the resident
tests. Use `mise run verify:dashboard-surface` to run it alone in a macOS
desktop session. It compares offscreen pixels at 1× and 2×, then checks live
interaction, close and reopen under Metal validation. External desktop
composition, physical display changes and sleep/wake still need separate
acceptance checks.

## Verification examples


Proof-driven Odin starter for macOS with Xcode command line tools and mise.
Run from the project root. Review the configuration before trusting it.

```text
mise trust
mise install
mise run build:cli
mise exec -- bin/raven veil install --check
mise run test
```

Raven checks models with the shared Veil installation. The resident lifecycle
check still uses TLC and Java. Run `mise run verify:formal`
for the project's Lean proofs, Quint models, generated bindings and replays.
Use `mise exec -- bin/raven verify --list` to see the plan. `mise run test`
also runs native checks, mutation controls and the Lean ABI integration.
See the [Raven migration](docs/migration/ravenuse-ai-usage-gauge.md) for coverage.
The pinned Raven binary and its aliases are on the mise PATH after bootstrap.

## Build output

After initializing submodules and installing the pinned toolchain, bootstrap
the CLI and prepare its output and import package:

```sh
mise run build:cli
mise exec -- bin/raven builds prepare --project .
mise exec -- bin/raven init
```

`mise run builds:prepare` runs the same sequence. `raven init` supplies the
root `quint-odin/` package for the starter replays. Preparation creates
two local links. `.raven` points to `~/.builds/raven/<directory>-<hash>/` and
`_apalache-out` points to its `_apalache-out` subdirectory. The hash is
the first 16 hex digits of SHA-256 of the canonical checkout path. Same-name
clones and worktrees have distinct paths. Switching branches in place
reuses the same directory. Set `RAVEN_BUILD_ROOT` before the first run to
choose another parent. The CLI binaries stay in ignored `bin/`.
Without an explicit storage policy, an existing local `.raven` directory is
preserved and preparation does not create the paired `_apalache-out` link.

The CLI sources follow the pinned Raven submodule. Initialize submodules
before building. With explicit storage settings, a local output directory
or a mismatched link stops the build. Compare `raven home` with
`raven builds path` and stop writers before `mise run builds:migrate`.
Migration refuses to combine two nonempty output trees.

Use `raven builds run -- PROGRAM [ARG...]` for disposable test output.
Write temporary files to the child process’s `RAVEN_RUN_DIR`. Raven keeps
failed runs and removes this directory on success. Keep durable reports
outside the run directory. See `raven skill prompt` for usage. The Lean-specific `RAVEN_LEAN_OUT` and `RAVEN_LEAN_OLEAN` settings
still override their respective defaults.

## Odin build output

Use the `odin` mise task for standalone Odin packages. It sends executables,
test binaries, and libraries to `~/.builds/odin/<package>-<path-hash>/`. The hash
comes from the absolute package path so separate checkouts and same-named
packages get separate directories. Set `ODIN_BUILD_ROOT` to use another root.

```text
mise run odin build replay
mise run odin test path/to/package
mise run odin build path/to/library -build-mode:static
mise run odin build path/to/library -build-mode:shared
```

Use `mise run odin run path/to/package` to run a program, or
`mise run odin -- run path/to/package -- arg1` to pass it an argument.
Odin removes executables from `run` and `test` after they finish unless you pass
`-keep-executable`. Raven verification uses `.raven/` for its integration
outputs and traces.

## From Odin to Quint and Lean

Start with a pure Odin package or an explicit state transition. Use the
compiler check and inspect the reported arithmetic obligations.

```text
raven-ir check vendor/raven/examples/gate_controller
raven-ir obligations vendor/raven/examples/gate_controller
raven-ir extract-quint vendor/raven/examples/gate_controller -o .raven/gate.qnt
raven-quint check .raven/gate.qnt
raven-ir extract-lean vendor/raven/examples/gate_controller -o .raven/Gate.lean
raven-lean olean .raven/Gate.lean
```

The extraction is restricted to the supported verification fragment. Keep
independent Quint invariants and Lean proofs in separate files. Use
`raven-ir check-quint SOURCE OUTPUT` and `raven-ir check-lean SOURCE OUTPUT`
to detect stale generated models. Typechecking generated definitions alone
does not establish a property of your implementation.

### Checked array updates

The advanced fragment supports fixed arrays, slices, concrete generic
instances and restricted mutable borrows. Try the grid example with
checked indexing and arithmetic.

```text
raven-ir check --fragment=advanced vendor/raven/examples/fixed_arrays
raven-ir extract-quint --fragment=advanced vendor/raven/examples/fixed_arrays -o .raven/grid.qnt
raven-quint check .raven/grid.qnt
raven-ir extract-lean --fragment=advanced vendor/raven/examples/fixed_arrays -o .raven/Grid.lean
raven-lean olean .raven/Grid.lean
```

Quint requires finite bounds for loops and recursion. Check
`raven-ir bounds --fragment=advanced PACKAGE` and supply
`--quint-bound PROC=K` where needed. Treat a bound failure as a distinct
outcome and prove the bound separately if the application requires it.

## Quint to Odin

```text
raven-quint check specs/counter.qnt
raven quint verify specs/counter.qnt --invariant safe
raven-quint simulate specs/counter.qnt safe 10 30 42
raven-quint test specs/counter.qnt safe 10 30 42
```

The last three arguments select trace count, step bound and seed. Each run
prints a fresh directory. Use `raven-quint replay PATH.itf.json` to repeat a
trace or `raven-quint shrink PATH.itf.json NEW.itf.json` to save the shortest
failing prefix of a deterministic step mismatch. The original stays intact.

The counter saturates at ten and resets to zero. In replay/main.odin, register
callbacks in a quint-odin Model parameterized by your state type. The selector
names a string field of each ITF state. The first operation must be init.
Callbacks consume inputs from the current row. The comparator checks the
independently computed state on every row. Use q.integer for signed 64-bit
integers including ITF #bigint. Other values are raw Odin JSON unions.
Set RAVEN_RUNNER to select another runner package. Veil checks the model.
Replay checks only the sampled executions of the implementation.

## Lean to Odin

```text
raven-lean prove proofs/Verified.lean
raven lean bindings --all
raven-lean build
raven-lean run
```

The example proves an upper bound and preservation below the limit for UInt32
clamp. Odin calls the compiled function after Lean initialization. The ABI
generator accepts raven_ exports with supported fixed-width scalar C types.
Review generated lean-odin/lean.odin when signatures change. Build rejects
stale bindings. Use relative alphanumeric module paths and a single standalone
Lean module. The local executable uses the project library and pinned Lean
runtime. Rebuild after moving the checkout. The proof covers the Lean function.
The host, compiler, FFI and memory management remain trusted.

Use `raven verify` for the project or pass a path to select a package.

## macOS menu bar settings

Open Settings and choose Menu bar, or launch the developer bundle with
`--ui menu-settings`. Each row is a provider and a reporting interval or
credit account. Choose Expanded menu for a row in the dropdown. Choose
Menu bar icon for an icon, or Icon + value for an icon with a number.
The latter includes the icon even if the icon-only preference is off.
Show all and Hide all only affect the dropdown. Menu bar and General
choices (Show cost, Reset refresh) save at once in the locked state
directory and are restored on the next launch. Budget, refresh interval,
cycle and sources are saved together by Apply; Discard drops those edits.
Command-line `--budget` and `--refresh` override the saved values for that
launch only, until you change them in Settings.

Launch at login is separate. The system owns it; Gauge reads its status
whenever Settings opens and changes it only when you toggle it. It is
unavailable outside the bundled app and shows approval when macOS asks.

Opening the app from Finder (no arguments) auto-detects installed local usage
log roots (Claude Code, Codex, Antigravity). On a fresh Mac with no logs,
Gauge scans the standard locations on refresh and polls for live quotas.
Without a configured rate-limits file, observations stay in memory.
A slashed icon means the provider has no usable observation yet. Sign in
to the corresponding CLI and choose Refresh. Gauge saves preferences in
`~/Library/Application Support/Gauge`. Change sources, Kiro/Muse live polling,
budget cycle (Daily / Weekly / Monthly / Custom Hours), or clear the local cache
at any time in **Settings → Budget & sources**. Any CLI arguments skip onboarding
and use the explicit options.

Use `--rate-limits FILE` for provider observations. Claude and Codex
support five-hour, weekly and credit rows. Gemini and Muse support
five-hour and weekly rows. Kiro supports credit. The icon shows usage
when a percentage is available. The menu shows remaining percentage.
A balance-only credit account displays a number without a percent sign.
A missing or disabled account does not imply zero usage.

Run `mise run verify:menu-usage` for interaction, persistence, Lean and
Quint checks. Set GAUGE_RATES to a local observation file and run
`mise run manual:observed-usage` to check the available snapshots.
