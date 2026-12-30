# Gauge through raven commands, without the link `.raven`

Base commit `1e51cae`. It pins Raven `5e1213c`, one commit that only adds a test after `a3db4be`. Goals:

- (a) all formal work runs through raven commands. The [previous step](ravenuse-ai-usage-gauge.md) removed the copied Python helpers. This step moves the exhaustive checks to `raven.json` and drops formal steps that `raven verify` already does.
- (b) nothing uses the link `.raven`. Output goes to the directory that Raven names.

"Run" means observed in the design step, in this checkout or in a scratch clone without the links. "Read" means taken from the source.

## 0. What does not apply

- Rust reference: none. The reference is the behaviour of the base commit.
- Deleted Python helpers of Raven: no use is left. `git grep -nE 'build_paths|raven-setup|raven_builds\.py' -- ':!vendor' ':!docs' ':!impl-plans'` must stay empty.
- Copies of Raven's tests and demo project: every one still has a user (section 6.4), so none goes.
- Removed tasks: none. The gate refuses that. Bodies shrink instead.
- New state, arithmetic or algorithm: none, so no new model and no new theorem.
- Threads, handles, allocations and foreign callbacks: none are added.

## 1. Verified gap

| Gap | Where | Evidence |
| --- | --- | --- |
| **`verify:formal` fails at the base commit.** The pinned Raven refuses the old form `"verify": ["--backend", "tlc"]` | `raven.json:4-34`, nine entries | run: `bin/raven verify --list` exits 2, "is not an invariant name" |
| 14 more exhaustive checks are hidden in Python drivers and shell tasks, all with TLC and Java | `odin/*/check.py`, `tests/login/verify.py`, `tests/stage3_quint_connect.py`, `mise.toml` | read; the table in section 5 names each |
| Four tasks start `quint verify` themselves and find a free port with an inline Python program | `mise.toml`, tasks `verify:codex-quota`, `verify:menu-usage`, `verify:settings-clarity`, `verify:settings-persistence` | read |
| Tasks repeat proofs, type checks, simulations and replays of `verify:formal` | section 6.2 | read |
| 63 tracked files other than Markdown name `.raven`, on 251 lines | search of section 6.1 | run |
| `build:port-raven` copies the binary to `.raven/raven`, and nearly every check calls that copy | `mise.toml`, task `build:port-raven` | read |
| Fixed output names are shared by concurrent runs: `tray-replay-test`, `usage-boundaries`, `gate.qnt`, `Gate.lean`, `grid.qnt`, `Grid.lean`, `usage_windows`, `usage_windows_replay`, `login/*.log` | `mise.toml`, `odin/usage_windows/tools/verify.py:43-44`, `tests/login/verify.py:16` | read |
| The quick start opens `.raven/Gauge.app`, which no task writes. The app is `gauge-bundle/AI Usage Gauge.app` in the output directory | `README.md:19` | read |
| CI never prepares Veil | `.github/workflows/verify.yml` | read |

Already right and kept: `bin/raven` is the first binary, ignored by git and on the mise PATH. `verify:formal` is in `[tasks.test]` depends.

## 2. User journey

```sh
git clone https://github.com/tacogips/ai-usage-gauge.git && cd ai-usage-gauge
git submodule update --init --recursive
mise trust && mise install
mise run build:gauge-bundle
open "$(mise exec -- raven home)/gauge-bundle/AI Usage Gauge.app"
mise run test
```

`git status --short --ignored` then shows only `bin/`, `quint-odin` and Python caches, no `.raven` and no `_apalache-out`.
`verify:formal` needs Veil on the machine. Without it Raven reports no verdict and names the install command.

A checkout with old links keeps working, because the links and `raven home` name the same directory (run). `bin/raven builds unlink` removes the links and keeps the output.
A real `.raven` directory first needs `bin/raven builds migrate`.

## 3. Decisions and invariants

| What | Where |
| --- | --- |
| Raven program | `bin/raven`, everywhere |
| Lasting output (bundle, workflow logs, port reference) | the directory of `raven home --create` |
| Shell task scratch | `$RAVEN_RUN_DIR` of `bin/raven builds run`: private, removed on success, kept and named on failure |
| Python driver scratch and evidence | a fresh directory below `raven home --create`, kept as today |

1. No tracked code writes to or reads `.raven` or `_apalache-out`. Permitted mentions are in section 6.1.
2. Scripts get the program and the directory from one module, `scripts/raven_paths.py`. No other script joins those paths.
3. No two concurrent runs share an output name that was separate before. The shared names of section 1 become private too.
4. Every exhaustive check of the base has one entry in `raven.json` with the same module, init, step and invariant. No check gets a smaller state space.
5. Mutation controls, native tests, exported Lean oracles, tampered traces and replays through other binaries stay.
6. An exit code of 3 (no verdict) never counts as a pass or as a killed mutant.
7. All task names and all entries of `[tasks.test]` depends stay.
8. Tests keep `-o:none`, taken from `scripts/check_modes.py`.

## 4. Packages, API, ownership, failures

No Odin package boundary, import or public API changes. The only new interface is Python, for checks:

```python
"""The Raven program and output directory of this checkout. The only place that knows them."""
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RAVEN = ROOT / "bin/raven"


def output_dir(project=ROOT, raven=RAVEN):
    """Create and return the directory Raven names. Raises RuntimeError when Raven refuses."""
    try:
        result = subprocess.run([str(raven), "home", "--create", "--project", str(project)],
                                capture_output=True, text=True)
    except OSError as error:
        raise RuntimeError(f"cannot start {raven}; run mise run build:cli") from error
    path = Path(result.stdout.removesuffix("\n"))
    if result.returncode or not path.is_absolute():
        raise RuntimeError(result.stderr.strip() or "raven home returned no absolute path")
    return path


def run_dir(prefix):
    """Create a new private directory for one run. The caller owns it."""
    return Path(tempfile.mkdtemp(prefix=prefix + ".", dir=output_dir()))


if __name__ == "__main__":
    print(output_dir())
```

`raven` is a parameter for the one caller that works on a copied project, `scripts/gauge_bundle.py`. That script keeps its contract that every refusal is a `ValueError`:

```python
def raven_home(project):
    """The directory Raven names. The tests patch this to let another process win a race."""
    try:
        return raven_paths.output_dir(project, RAVEN)
    except RuntimeError as error:
        raise ValueError(str(error)) from error
```

`raven_builds(project, action)` goes. `raven_build_path(project)` keeps its name and runs `raven builds path` itself.

A script calls `output_dir` before it changes `HOME` or `RAVEN_BUILD_ROOT`, because the answer depends on both.

Production Odin: one comment above `model_apply` in `odin/gauge_app/onboarding/model.odin`. The gate demands a changed production file, and nothing here needs a change of code. Review it as a comment and nothing more.

```odin
// Raven checks every reachable state of onboarding.qnt, and replay compares this procedure
// with traces of that model. Change the model first when a transition changes.
```

`odin/usage_windows/bench/main.odin:12` gets "writes the report next to the binary" for "writes the report under .raven", which is what `tools/bench.py` does.

| Case | Result |
| --- | --- |
| `bin/raven` is missing | `RuntimeError` naming `mise run build:cli`; the check fails before it compiles |
| Raven refuses the place (conflicting link or directory) | its own message, exit nonzero, nothing written |
| A driver's build or stage fails | as today: nonzero exit, evidence directory kept and printed |
| Veil is not ready or gives no verdict | the part is blocked and `raven verify` fails |
| The bundle's output directory differs from `raven builds path` | the build stops before it writes and names `raven builds unlink` and `raven builds migrate` |

## 5. Models and proofs

Lean must establish exactly what it does today: `bin/raven verify` proves 26 files. Two more are proved after they are joined with a fresh extraction (`verify:usage-scalar`), and two are executed as oracles.
For Quint each row below must hold. TLC finished every search with an empty queue, and Veil found the same number of states (all run).

| Model | module, init, step, invariant | States | Base | New | Verdict old / new |
| --- | --- | --- | --- | --- | --- |
| `specs/counter.qnt` | `init`, `step`, `safe` | 42 | TLC, raven.json and `test:quint` | Veil | holds / holds |
| `specs/kv_lease.qnt` | `init`, `step`, `safe` | 4,938 | TLC, `tests/stage3_quint_connect.py` (`test:quint`) | Veil | holds / holds |
| `gauge_app/period_nav.qnt` | `period_nav_bounded`, `boundedInit`, `boundedStep`, `boundedSafe` | 2,984 | TLC, raven.json | Veil | holds / holds |
| `gauge_app/budget.qnt` | `budget_bounded`, same names | 12,849 | TLC, raven.json and task | Veil | holds / holds |
| `gauge_app/menu.qnt` | `menu_bounded`, same names | 484 | TLC, raven.json and task | Veil | holds / holds |
| `gauge_app/prefs.qnt` | `prefs_bounded`, same names | 25,000 | TLC, raven.json and task | Veil | holds / holds |
| `gauge_app/remote_status.qnt` | `init`, `step`, `inv` | 4,032 | TLC, raven.json and driver | Veil | holds / holds |
| `gauge_app/first_run.qnt` | `init`, `step`, `safe` | 9 | TLC, raven.json and task | Veil | holds / holds |
| `gauge_app/limits.qnt` | `init`, `step`, `safe` | 179,642 | TLC, raven.json and task | Veil | holds / holds |
| `gauge_app/onboarding/onboarding.qnt` | `init`, `step`, `safe` | 18,491 | TLC, raven.json and task | Veil | holds / holds |
| `gauge_app/bounded.qnt` | `bounded`, `boundedInit`, `boundedStep`, `boundedSafe` | 520,234 | TLC, driver, `MAXV = 8` | Veil with the production `MAXV`; the driver keeps `MAXV = 8` | holds / holds |
| `usage_sources/bounded.qnt` | `bounded`, same names | 4,286,838 | TLC, driver | Veil | holds / holds |
| `usage_snapshot/model.qnt` | `init`, `step`, `safe` | 252,815 | TLC, driver | Veil | holds / holds |
| `dashboard_paint/model/dashboard_paint.qnt` | `dashboard_paint_bounded`, `bounded_init`, `bounded_step`, `safe` | 6,351 | TLC, driver | Veil | holds / holds |
| `dashboard_scene/model/dashboard_scene.qnt` | `t_init_ready`, `t_nav`, `safe` | 22,424 | TLC, driver | Veil | holds / holds |
| same | `t_init`, `t_filter`, `safe` | 18,866 | TLC, driver | Veil | holds / holds |
| same | `t_init_ready`, `t_scroll`, `safe` | 70,508 | TLC, driver | Veil | holds / holds |
| `dashboard_surface/model.qnt` | `init`, `step`, `safe` | 177 | TLC, driver | Veil | holds / holds |
| `resident_app/model/resident.qnt` | `resident_near`, `nearInit`, `tlcStep`, `safe` | 850,093 | TLC, driver | Veil, chosen by name | holds / holds |
| `resident_app/model/settings_geometry.qnt` | `init`, `step`, `safe` | 316 | TLC, driver | Veil | holds / holds |
| `tray_host/model/host.qnt` | `init`, `tlcStep`, `safe` | 1,208 | TLC, driver | Veil | holds / holds |
| `tray_model/model/tray_model.qnt` | `init`, `stepSmall`, `safe` | 14,297 | TLC, driver | **TLC**, chosen by name | holds / holds |
| `tests/login/login.qnt` | `init`, `step`, `safe` | 707 | TLC, driver | Veil | holds / holds |

Paths without a first part `specs` or `tests` are below `odin/`. Every old step bound (`--max-steps` 6, 8, 12 or 20) had no effect, since each search ended with an empty queue. Veil has no bound, so nothing gets smaller.

- **Remaining Java: one check**, `tray_model` with `stepSmall`. Veil gave no verdict within three minutes, TLC needs 26 s. `java` therefore stays in `[tools]`. Do not repeat the Veil search.
- **Checks without a verdict: none.**
- `resident_near` runs with `"engine": {"name": "veil"}` because Raven's automatic choice exits 3 there (section 12). Raven then skips its own check for undefined values. TLC gave the same verdict and count.
- Equal counts for the two `MAXV` values do not show equal state sets. That is why the driver keeps the `MAXV = 8` baseline beside its mutant.

**States derived without Quint.** `specs/counter.qnt` has a count from 0 to 10. A search written by hand from its two rules must give 42 states. The implementer writes it into the acceptance test (section 8, A2) and does not copy the number from Veil's output.

**Runs saved in `mise run test`.** By reading the tasks, TLC starts about 32 times today and once afterwards. The notes give the exact count from the two logs, together with the dropped `lean prove`, `quint check` and `quint run` lines.

## 6. Files

### 6.1 The mechanical rule

Rule: every live use of the old place is replaced, `.raven/raven` by `bin/raven` and any other `.raven/NAME` by the place that section 3 gives for its kind.

```sh
git grep -nE '(^|[^[:alnum:]_])\.raven([^[:alnum:]_-]|$)|_apalache-out|builds prepare' -- ':!vendor'
```

Permitted after the change:

- records of finished work: `impl-plans/`, `design-docs/`, `docs/migration/*.md` except `docs/migration/dashboard/README.md`, and in each package `design.md`, `design-review.md`, `implementation.md`, `review.md`, `review-loop.md`, `tests.md`;
- one passage in `AGENTS.md` and one in `README.md` on removing old links, and what `raven skill prompt` prints into `raven-builds/SKILL.md`;
- `deps.py`, Raven's own file, which also looks for a binary at the old place;
- skip lists that keep a scan or a copy out of an old directory: `.agents/odin-safety/check.py:20`, `tests/check_modes/check.py:56`, `odin/resident_app/check.py:309`, `odin/tray_host/check.py:609-633`;
- tests that build an old link in a scratch project to show that it is refused: `tests/test_gauge_output.py`, `tests/test_gauge_publication.py`, `odin/tray_host/check_test.py`, `odin/resident_app/check_mirror_test.py`;
- `scripts/gauge_bundle.py`, which rejects recursive legacy paths, and `tests/test_resident_mirror.py`, which verifies link absence and uses a relocated-link fixture;
- `tests/test_formal_plan.py`, which holds the search itself.

`tests/negative.py:19` is not on the list: its comment loses the words "Stage 1 .raven/replay".

Comments in Lean files and `driver.odin.in` follow the same rule: `.raven/raven lean prove` becomes `bin/raven lean prove`.

### 6.2 `mise.toml`

`$(.raven/raven home)` becomes `$(bin/raven home --create)`, and `shell = ".raven/raven builds run -- sh -e -c"` becomes `shell = "bin/raven builds run -- sh -e -c"`. These tasks change further:

```toml
[tasks."verify:formal"]
description = "Check this project's proofs, models, generated code and replays"
depends = ["builds:prepare"]
run = "bin/raven verify --jobs 2"

[tasks."builds:prepare"]
depends = ["build:cli"]
description = "Create the Raven output directory and the Quint Odin import path"
run = ["bin/raven home --create", "bin/raven init"]

[tasks."build:port-raven"]
description = "Kept name: bin/raven is the only Raven binary"
depends = ["builds:prepare"]

[tasks."test:ir-examples"]
description = "Extract the pinned IR examples and check the Quint and Lean output"
depends = ["builds:prepare"]
shell = "bin/raven builds run -- sh -e -c"
run = """
d="$RAVEN_RUN_DIR"
raven=bin/raven
$raven ir extract-quint vendor/raven/examples/gate_controller -o "$d/gate.qnt"
$raven quint check "$d/gate.qnt"
$raven ir extract-lean vendor/raven/examples/gate_controller -o "$d/Gate.lean"
$raven lean olean "$d/Gate.lean"
$raven ir extract-quint --fragment=advanced vendor/raven/examples/fixed_arrays -o "$d/grid.qnt"
$raven quint check "$d/grid.qnt"
$raven ir extract-lean --fragment=advanced vendor/raven/examples/fixed_arrays -o "$d/Grid.lean"
$raven lean olean "$d/Grid.lean"
"""
```

- `verify:formal` already exists and is in `[tasks.test]` depends. Leave that list as it is.
- `test`: the eight extraction lines at the end become `"mise run test:ir-examples"`. `.raven/raven lean run` becomes `bin/raven lean run`. Add `"python -B tests/test_formal_plan.py"` before `tests/test_lean_inventory.py`.
- `verify:resident-app`: the tray replay test moves into the new task `test:tray-replay` with the `builds run` shell and `-out:"$RAVEN_RUN_DIR/tray-replay-test"`. The run list starts with `mise run test:tray-replay`.
- `test:usage-boundaries`: `builds run` shell and `-out:"$RAVEN_RUN_DIR/usage-boundaries"`.
- `port:reference`: `out="$(bin/raven home --create)/port-reference"` and `"$out"` in the three commands. It is lasting output.
- `build:ir`: the description names the output directory instead of `.raven/raven-ir`.

Drop these lines. `bin/raven verify --list` prints the part that covers each one. The notes repeat this table with the exact lines.

| Task | Dropped | Covered by |
| --- | --- | --- |
| `verify:codex-quota` | `lean prove` Quota; `quint check` first_run, quota, limits; `quint run` first_run; TLC first_run, limits; `RAVEN_RUNNER=... quint test` quota | `proof .../Quota.lean`; `model` and `check` of first_run and limits; `model` of quota; `replay odin/gauge_app/quota_replay` |
| `verify:onboarding` | `lean prove` Commit; `quint check`; `quint run`; the TLC block with `tlc=` and `root=`; `RAVEN_RUNNER=... quint test` | `proof .../Commit.lean`; `model`, `check` and `replay` of onboarding |
| `verify:dashboard-panels` | `lean prove` Order; both `quint check`; `RAVEN_RUNNER=... quint test` | `proof .../Order.lean`; `model` of order and surface; `replay .../panel_order/replay` |
| `verify:chart-pan` | `lean prove` Chart; `quint check`; `RAVEN_RUNNER=... quint test` | `proof .../Chart.lean`; `model` and `replay` of pan |
| `verify:menu-usage` | `lean prove` Usage; both `quint check`; TLC budget; `quint test` and `quint run` of usage; `root=`, `APALACHE_OUT_DIR` | `proof .../Usage.lean`; `model` of usage and budget; `check` of budget |
| `verify:settings-clarity` | `lean prove` Menu; `quint check`; TLC menu; `quint test`; `root=`, `APALACHE_OUT_DIR` | `proof .../Menu.lean`; `model` and `check` of menu |
| `verify:settings-persistence` | `lean prove` Prefs; `quint check`; TLC prefs; `quint test`; `root=`, `APALACHE_OUT_DIR` | `proof .../Prefs.lean`; `model` and `check` of prefs |
| `verify:usage-scalar` | `lean prove` UsageWindowsProofs | `proof .../UsageWindowsProofs.lean` |

Keep every `quint test` or `quint run` with `--out-itf`, since native tests read those traces, and everything that builds, runs or tampers with a replay binary.
Every task that loses a line runs only below `test`, which depends on `verify:formal`. Someone who starts such a task alone no longer gets the dropped check. Its description must not claim it: change "Lean commit proof ... and TLC" in `verify:onboarding`, "Prove" in `verify:dashboard-panels` and `verify:chart-pan`, and "Lean, Quint," in `verify:settings-persistence`.

### 6.3 `raven.json`

Replace `models` by this. `replays` and `skip` stay unchanged. The extra entries of a model with several searches run one directed case and a short simulation, because the first entry already runs all of them.

```text
{
  "version": 1,
  "models": {
    "specs/counter.qnt": {"verify": ["safe"]},
    "odin/gauge_app/period_nav.qnt": [
      {"samples": 500, "steps": 40},
      {"main": "period_nav_bounded", "init": "boundedInit", "step": "boundedStep", "invariant": "boundedSafe", "samples": 500, "steps": 40, "verify": ["boundedSafe"]}
    ],
    "odin/gauge_app/budget.qnt": [
      {"samples": 100, "steps": 60},
      {"main": "budget_bounded", "init": "boundedInit", "step": "boundedStep", "invariant": "boundedSafe", "samples": 100, "steps": 60, "verify": ["boundedSafe"]}
    ],
    "odin/gauge_app/menu.qnt": [
      {"samples": 100, "steps": 40},
      {"main": "menu_bounded", "init": "boundedInit", "step": "boundedStep", "invariant": "boundedSafe", "samples": 100, "steps": 40, "verify": ["boundedSafe"]}
    ],
    "odin/gauge_app/prefs.qnt": [
      {"samples": 100, "steps": 40},
      {"main": "prefs_bounded", "init": "boundedInit", "step": "boundedStep", "invariant": "boundedSafe", "samples": 100, "steps": 40, "verify": ["boundedSafe"]},
      {"main": "gauge_slots", "invariant": "slotSafe"}
    ],
    "odin/gauge_app/filter_prefs.qnt": {"invariant": "inv", "samples": 300, "steps": 40},
    "odin/gauge_app/remote_status.qnt": {"invariant": "inv", "samples": 300, "steps": 40, "verify": ["inv"]},
    "odin/gauge_app/first_run.qnt": {"samples": 500, "steps": 40, "verify": ["safe"]},
    "odin/gauge_app/limits.qnt": {"samples": 100, "steps": 40, "verify": ["safe"]},
    "odin/gauge_app/quota.qnt": {"samples": 100, "steps": 50},
    "odin/gauge_app/onboarding/onboarding.qnt": {"samples": 1000, "steps": 50, "verify": ["safe"]},
    "odin/dashboard_scene/panel_order/order.qnt": {"samples": 100, "steps": 50},
    "odin/dashboard_scene/chart_pan/pan.qnt": {"samples": 100},
    "odin/usage_windows/model/usage_windows.qnt": {"samples": 400, "steps": 8, "seed": 20261215},
    "odin/resident_app/model/resident.qnt": [
      {"main": "resident_normal", "runs": "Test$"},
      {"main": "resident_near", "init": "nearInit", "step": "tlcStep", "verify": ["safe"], "engine": {"name": "veil", "reason": "Raven refuses the module constants"}, "runs": "^nearLimitTest$", "samples": 100, "steps": 20}
    ],
    "specs/kv_lease.qnt": {"verify": ["safe"]},
    "odin/gauge_app/bounded.qnt": {"main": "bounded", "init": "boundedInit", "step": "boundedStep", "verify": ["boundedSafe"], "samples": 100, "steps": 20},
    "odin/usage_sources/bounded.qnt": {"main": "bounded", "init": "boundedInit", "step": "boundedStep", "verify": ["boundedSafe"], "samples": 100, "steps": 20},
    "odin/dashboard_paint/model/dashboard_paint.qnt": [
      {},
      {"main": "dashboard_paint_bounded", "init": "bounded_init", "step": "bounded_step", "verify": ["safe"], "samples": 100, "steps": 20}
    ],
    "odin/dashboard_scene/model/dashboard_scene.qnt": [
      {},
      {"init": "t_init_ready", "step": "t_nav", "verify": ["safe"], "runs": "^defaultsRun$", "samples": 100, "steps": 20},
      {"init": "t_init", "step": "t_filter", "verify": ["safe"], "runs": "^defaultsRun$", "samples": 100, "steps": 20},
      {"init": "t_init_ready", "step": "t_scroll", "verify": ["safe"], "runs": "^defaultsRun$", "samples": 100, "steps": 20}
    ],
    "odin/dashboard_surface/model.qnt": {"verify": ["safe"]},
    "odin/usage_snapshot/model.qnt": {"verify": ["safe"]},
    "tests/login/login.qnt": {"verify": ["safe"]},
    "odin/resident_app/model/settings_geometry.qnt": {"verify": ["safe"]},
    "odin/tray_host/model/host.qnt": [
      {},
      {"step": "tlcStep", "verify": ["safe"], "runs": "^attachRun$", "samples": 100, "steps": 20}
    ],
    "odin/tray_model/model/tray_model.qnt": [
      {},
      {"step": "stepSmall", "verify": ["safe"], "engine": {"name": "tlc", "reason": "Veil gave no verdict within three minutes"}, "runs": "^acceptedToggleRun$", "samples": 100, "steps": 20}
    ]
  },
  "replays": { ... unchanged ... },
  "skip": { ... unchanged ... }
}
```

`bin/raven verify --list` must print 122 parts, 20 skipped, 0 unresolved, 1 needing Java: 47 `model`, 26 `proof`, 23 `check`, 11 `replay`, 10 `build`, 2 `codegen`, and the rest `bindings`, `setup` and `definitions` (run).

### 6.4 Drivers, tests and texts

| File | Change |
| --- | --- |
| `scripts/raven_paths.py` | new, section 4 |
| `tests/test_formal_plan.py` | new, section 8 A2 |
| `odin/dashboard_paint/check.py`, `odin/dashboard_scene/check.py` | paths; delete the TLC functions and stages (`TLC_FAMILIES` too); do not prepend Lean's `bin` to PATH |
| `odin/tray_host/check.py` | paths; delete `tlc()`, `TLC_TIMEOUT` and `apalache-dist-0.62.4` from the preflight |
| `odin/tray_model/check.py` | paths; delete `tlc_stage`, its call and `tlc_bounds`; drop `java` from `REQUIRED_TOOLS` and the version list, `quint-tlc` from `baseline_stages`; no Lean `bin` on PATH |
| `odin/resident_app/check.py` | paths; delete `quint-tlc-near`, `geometry-quint-tlc`, their work directories and the port lookup; drop `apalache-dist-0.62.4` from `QUINT_RUNTIMES`, the `apalache-mc` test and the two Java variables; `raven-storage` runs `home --create` instead of `builds prepare`; no Lean `bin` on PATH |
| `odin/dashboard_surface/check.py`, `odin/usage_snapshot/check.py`, `odin/gauge_app/check.py` | paths; clean baseline with `verify`, mutant with `refute` (section 7); gauge also drops the `remote_status` TLC stage |
| `odin/usage_snapshot/check.py` | delete the fallback search `bfs_mirror`, which only runs after TLC fails to open a port, together with `BFS_FIELDS`, `BFS_REACHABLE` and the cross check |
| `odin/usage_sources/check.py` | paths; delete the TLC half of `check_bound`, keep `depth-control` |
| `odin/usage_windows/check.py`, `odin/usage_windows/tools/{verify,bench,test_verdict}.py` | private run directory; generated code moves (step 8) |
| `tests/login/verify.py`, `tests/login/guard.py` | step 7 |
| `scripts/migration/{verify,ingest,test_queue,test_verdict}.py`, `scripts/gauge_bundle.py`, `scripts/build_homebrew_cask_release.sh` | paths; step 6 |
| `tests/stage3_quint_connect.py`, `tests/negative.py` | step 9: Veil for both models; one comment |
| `tests/{_port_base_common,finder_bundle,gauge_bundle,settings_gesture,test_resident_mirror,test_lean_inventory}.py`, `tests/tray_reference/capture.py` | paths; `GATES` of the inventory (step 9) |
| `tests/test_parallel_quint.py`, `tests/test_resident_quint_home.py`, `odin/dashboard_surface/test_quint_verify.py`, `odin/{gauge_app,usage_snapshot}/test_quint_gate.py`, `odin/tray_host/check_test.py`, `odin/tray_model/check_test.py`, `odin/resident_app/check_mirror_test.py` | follow the drivers (step 9) |
| `tests/test_gauge_output.py`, `tests/test_gauge_publication.py` | step 6 |
| `.riela/workflows/*/{routes,verify}.py`, READMEs and prompts | step 11 |
| `.agents/skills/odin-package-design/` , `.agents`, `.claude`, `.codex` skills | step 10 |
| `.gitignore`, `.github/workflows/verify.yml`, `AGENTS.md`, `README.md`, `scripts/migration/README.md`, `tests/tray_reference/README.md`, `docs/migration/dashboard/README.md`, `docs/migration/ravenuse-ai-usage-gauge.md` | steps 2 and 12 |

Copies that look removable but have users (`git grep -n NAME -- ':!vendor'`): `tests/stage2_itf.py` and `tests/itf` (`test:itf`); `tests/stage3_quint_connect.py`, `tests/tamper_kv.py`, `tests/codegen_negative`, `tests/regression` and `examples/` (`test:quint`, `raven.json`); `tests/_port_base_common.py` (both stages); `tests/negative.py` (`test`); `replay`, `specs`, `proofs`, `lean-odin` and `src` (`raven verify`, `lean run`, `verify:safety`). The notes repeat the search for each.

## 7. Mutants through `raven quint refute`

`refute` exits 0 when the invariant is violated, 1 when it holds and 3 without a verdict. Observed for the surface mutant:

```text
raven: engine simulator (refute): seed 42, 20000 samples, 60 steps, 4 threads
[State 0]
st = Rec("accepted", false, "alpha", 0, "fault", false, "last", "Invalid", ...)
violated safe: simulator, 1 state, seed 42
```

and for the clean model `holds safe: veil, 177 states`, exit 0.

| Driver | Clean, exit 0 and one line matching | Mutant, exit 0 and one line matching | State 0 must contain |
| --- | --- | --- | --- |
| `dashboard_surface` | `^holds safe: veil, [1-9]\d* states$` | `^violated safe: simulator, 1 state, seed \d+$` | `"alpha", 0` |
| `usage_snapshot` | the same | the same | `"next_serial", 0` |
| `gauge_app`, copy with `MAXV = 8` | `^holds boundedSafe: veil, [1-9]\d* states$` | `^violated boundedSafe: simulator, 1 state, seed \d+$` | `"accepted_data", 0` and depth 0 |

The mutants are the ones of today: `st.alpha != 0 and inSamples`, `st.next_serial < 0`, `st.accepted_data < 0`. Each still must replace exactly one place.
A text with both `holds` and `violated`, two verdict lines, more than one state, or exit 1 or 3 is a failure. A failed baseline stops before the mutant.
Run them with the `mise exec` environment of the driver: a mise shim for `quint` does not work in a directory outside the checkout (run).

## 8. Acceptance

| | Check | Expected |
| --- | --- | --- |
| A1 | clone of the changed tree in `$TMPDIR` with its own `RAVEN_BUILD_ROOT`: `mise run builds:prepare`, `bin/raven verify --list`, then `git status --short --ignored` | exit 0; the counts of section 6.3; neither `.raven` nor `_apalache-out` exists |
| A2 | `python -B tests/test_formal_plan.py` | passes; described below |
| A3 | `mise run verify:formal` | exit 0; 122 passed, 0 failed, 0 blocked, 0 unresolved |
| A4 | each changed driver and its tests, once; also `mise run test:itf`, `mise run test:quint` and `python tests/negative.py` | exit 0; the log of `test:quint` has `holds safe: veil, 42 states` and `holds safe: veil, 4938 states` and no TLC |
| A5 | two `python -B odin/usage_windows/check.py` at once | both exit 0 and print different directories |
| A6 | `mise run build:gauge-bundle` in a clone, without opening the app | the app lies in `gauge-bundle/` of `raven home`; `python -B tests/test_gauge_output.py` and `tests/test_gauge_publication.py` pass. Both this build and `test_publication` compile with `-o:speed` (`scripts/gauge_native_stage.py:105`). This slice allows no optimized build, so run them with a wrapper named `odin` first on `PATH`, in `$TMPDIR`, that passes `-o:none` instead. Do not change the script |
| A7 | in a clone with links from `raven builds prepare`: `bin/raven builds unlink` | both links gone, output kept, `bin/raven home` prints the same directory |
| A8 | the search of section 6.1 | only the permitted places |
| A9 | `mise run test`, once at the end | exit 0; the log shows one TLC run |

`tests/test_formal_plan.py` uses `unittest` and holds:

1. a table of the 23 rows of section 5 as `(model, main, init, step, invariant, engine)`, typed from the base commit's commands and not from `raven.json`. The set of rows in `raven.json` with a `verify` must equal it. An absent `main` compares as the module that Raven picks, written as `None` on both sides;
2. `engine` is absent except for `resident.qnt` (`veil`) and `tray_model.qnt` (`tlc`), each with a reason;
3. `verify:formal` runs `bin/raven verify` and is in the depends of `test`;
4. a hand-written breadth-first search of the counter rules that gives 42 states and never leaves 0 to 10;
5. the search of section 6.1 over `git ls-files` for all files except Markdown, with the permitted code files listed one by one. A permitted file without a match is an error too;
6. no checked-in command starts TLC or bare Quint. In Python files outside `vendor`, read with `ast`, no list or tuple literal holds the constants `"verify"` and `"--backend", "tlc"`, and none starts with `"quint", "verify"`. In `mise.toml` no line has `--backend tlc`, and `quint verify` only follows a program that ends in `raven`.
   Permitted: `tests/test_parallel_quint.py`, once, for the first form, because it tests two concurrent TLC runs on purpose. A permitted file without a match is an error, as in item 5. At the base this finds 15 literals in 12 Python files (run), among them both lines of `stage3_quint_connect.py`, which a search for the text `quint verify` misses.
   `tests/test_formal_plan.py` needs no permission here: its bad samples are source texts in strings, not list literals.

Items 1, 5 and 6 are functions of their input, so the test also feeds them a bad input and expects a refusal: a missing row, a changed step, a line `Path(".raven/x")`, the source `[QUINT, "verify", "m.qnt", "--backend", "tlc"]`, the source `["quint", "verify", "m.qnt"]` and a task line with bare `quint verify`.

Mutation controls, each in a private copy:

| | Mutant | Must happen |
| --- | --- | --- |
| C1 | the three source mutants of section 7 | `refute` exits 0 with one state; `verify` on the same file exits 1; the driver accepts only this |
| C2 | `raven.json` without the `t_filter` entry | A2 fails and names the row |
| C3 | `step` of the `usage_sources/bounded.qnt` entry set to an action that exists but differs | A2 fails |
| C4 | `bin/raven` replaced by a program that exits 3 | the surface, snapshot and gauge gates fail; none counts the mutant as killed |
| C5 | permanent: the source, trace and Lean mutants of the ten drivers | rejected as today |
| C6 | in a copy, `model_apply` accepts a commit without approval | `replay odin/gauge_app/onboarding/replay` fails, the `model` and `check` parts pass |

Verified in the design step: all rows of section 5 with both engines; the three mutants of C1 with `refute`; `raven.json` in a clone without the links, in groups:
paint 6, scene and resident models 14, resident, login and specs 22, tray models 6 parts, all passed. The checks in those runs include cached Veil checkers.
One run did not finish: `proof odin/tray_model/proofs/TrayModel.lean` was stopped by a time limit on a busy machine. A3 showed it later. Two theorems enumerate 4096 × 12 cases in the kernel, which made it the longest part of `verify:formal`. This step therefore replaces the enumerations in `TrayModel.lean` by structural proofs. Definitions and theorem statements do not change.
Prototyped in scratch clones for this revision, all with exit 0: `output()` and `raven_home` of step 6 with all of `test_gauge_output.py` and `test_gauge_publication.py`, the latter with the `-o:none` wrapper of A6;
`_port_base_common.py` with an absolute directory whose path has a space, under `stage2_itf.py`, `stage3_quint_connect.py` (Veil: 42 and 4,938 states) and `negative.py`; step 11's `verify.py` with `test_verdict.py`; the test of two concurrent TLC runs with `bin/raven`.
Not run: A2, A5, the clone build of A6, A9, C2 to C6, the whole suite, the safety check.

## 9. Instructions

After every edit run the workflow's `prebuild` type check, and use `odin check` to find compile errors. Do not repeat a formal run whose inputs did not change. At most two heavy searches at once.

1. `mise run build:cli`, because an older `bin/raven` has no `veil` command. Then `bin/raven veil install --check`. If it does not say `ready`, stop and report. Never install, clean or move Veil.
2. Edit `raven.json` (6.3) and `mise.toml` (6.2). Delete `.raven` and `_apalache-out` from `.gitignore`. Only then does `raven init` stop making links. Run `bin/raven verify --list` and compare the counts.
   If this checkout has the links, run `bin/raven builds unlink` once.
3. Add `scripts/raven_paths.py` and `tests/test_formal_plan.py`. Write the table of A2 from `git show 1e51cae:` before you look at `raven.json` again.
4. Drivers under `odin/`: add `scripts` to `sys.path` where it is missing and import `raven_paths`. Replace `ROOT / ".raven"` by `raven_paths.output_dir()`, `RAVEN / "raven"` by `raven_paths.RAVEN`, and hand-made random names by `raven_paths.run_dir(NAME)`. "missing .raven/raven" becomes "missing bin/raven; run mise run build:cli".
   Three places need care. `ITF directory (\S+)` in the gauge and snapshot drivers must read a path with spaces: use `ITF directory (.+) \(seed \d+\)$` with `re.M`, and resolve a relative result against `ROOT`.
   `log.relative_to(ROOT)` in the snapshot, sources and login drivers fails outside the checkout: print the path itself. `rel()` in the tray model keeps its redaction, and its test gets the new directory as input.
5. Delete the TLC stages as listed in 6.4 and convert the three mutant gates to section 7. In `dashboard_surface/check.py` the mutation tree needs no copy of the binary: call `raven_paths.RAVEN`.
6. `scripts/gauge_bundle.py`: `output()` asks `raven builds path` for `target` and refuses a target inside `.raven` or `_apalache-out` of the project as today. Then it asks `raven_home(PROJECT)` of section 4.
   Require the two to be equal, else raise `ValueError` "Raven output conflicts with expected output TARGET; run raven builds unlink or raven builds migrate". Open the target with `open_directory_chain`, keep `require_private_directory`, and compare `os.stat(target)` with the open descriptor.
   Delete every read of the link. In `build()`, `public` is `target / NAMESPACE`, so `output()` returns the path with the descriptor and no longer needs the descriptor of the checkout. Add the missing `import sys`: the warning after a failed cleanup uses `sys.stderr` and would raise `NameError` today (read).
   Consequence: a real local `.raven` directory, accepted until now without a storage setting, is refused with that message. In `test_gauge_output.py` turn `test_implicit_local_directory` into that refusal, let `race()` patch `build.raven_home`: the winner makes its link and then the real function runs. The matching race asserts one call with the project. Expect the text "conflicts with expected output", and replace "link was created" by "no link exists". Keep every other conflict case, each with its untouched sentinel.
   In `test_gauge_publication.py`: `setUp` also copies `scripts/raven_paths.py`, because the glob `gauge*.py` misses it and the two worker processes import it from the copy. In `test_foreign_paths` the lines that read and remove the links of the build become "neither `.raven` nor `_apalache-out` exists", and the raw-link case then makes its own link.
   In `test_publication` the `readlink` assertion becomes the same check for both names. Both scratch directories come from `raven_paths.output_dir()`, asked before the environment is patched.
   `tests/gauge_bundle.py`, `tests/finder_bundle.py`: `raven_paths.output_dir()`. `scripts/build_homebrew_cask_release.sh:37`: when `RELEASE_OUT_DIR` is empty, `out_root="$("$repo_root/bin/raven" home --create --project "$repo_root")/release-v$version"` with `|| exit 1`, and no release run.
7. Login. `verify.py`: `LOGS` is `run / "logs"`. Drop the steps `lean`, `quint-check`, `quint-test`, `quint-run` and `quint-tlc` with `check_tlc_exhaustive`, which `proof`, `model` and `check` of login cover. Keep the guard, the native tests, the 128-row trace check and the builds.
   `guard.py`: replace the two TLC rules by: `raven.json` has `"verify": ["safe"]` for `tests/login/login.qnt` and for `onboarding.qnt`, and neither `verify.py` nor a line of `mise.toml` has a bare `quint verify`.
8. `odin/usage_windows/tools/verify.py`: `SCRATCH` is `run_dir("usage_windows")`, printed at the start, and `check.py` gets it as an argument instead of guessing it. Delete `STAGE_DIR`.
   In `stage_runner` the directory is `root / "stage" / "usage_windows_replay"`. Copy `raven.model.json` there and run `codegen` and `check-codegen` with `cwd=root`, so the generated import stays `../../quint-odin` (run: generation, freshness and `odin check` pass this way). A manifest outside such a root gets an import that leaves it.
   The mutant root copies the generated files of the clean root. `quint-odin` is copied with links resolved. Update the comment in `replay/driver.odin.in`.
9. Tests that follow. `test_quint_verify.py` in surface and `test_quint_gate.py` in gauge and usage snapshot keep their cases, with the texts of section 7: truncated, contradictory, doubled, wrong invariant, later state, exit 3, failed baseline.
   `test_parallel_quint.py`: drop the rows of the four deleted stages with their report texts. Keep the source guard, the scene input test and the ban on raw `quint verify`. Keep the test of two concurrent TLC runs with its two small models as it is; only the program and the scratch directory change. It is the one permitted match of A2, item 6.
   `_port_base_common.py`: import `raven_paths` and set `self.dir = str(raven_paths.run_dir(prefix))`. Drop the `mkdir`, the `relpath`, the unused parameter `dotless` and the comment that the CLI rejects absolute paths, which is no longer true (run). A relative path out of the checkout would be fragile.
   `stage3_quint_connect.py`: remove `"--backend", "tlc"` from both `verify` calls, so Veil checks them, and call the section "model checking". The comment on `SKIP_MODEL_CHECK` says "exhaustive model checks" without naming engines. `negative.py`: only its comment.
   `test_resident_quint_home.py`: only the evaluator runtime is copied. `tray_host/check_test.py`: drop `test_tlc_keeps_its_private_root`; the other root tests use `home --create`. The linked-checkout case keeps `builds prepare` to make its old link.
   `tray_model/check_test.py`: drop `quint-tlc` from the list of stages. `test_resident_mirror.py`: ask `home --create`, and assert that the mirror has no `.raven` before and after `ui_boundary`.
   `test_lean_inventory.py`: `GATES` of Quota, Commit, Order, Chart, Usage, Menu, Prefs, UsageWindowsProofs and Login becomes `G + "<raven-verify>"`; `raven_proofs` calls `bin/raven`.
10. Skills. Write the output of `bin/raven skill prompt` to `raven-builds/SKILL.md` in `.agents`, `.claude` and `.codex`. Copy `deps.py` from `vendor/raven/.agents/skills/odin-package-design/scripts/`; keep `darwin_imports.py` and the platform passages of its `SKILL.md`, and replace there "The helper validates configured placement" up to "for isolated runs." by
    "The helper creates or finds the output directory with `raven home --create`. Inspect a conflict that Raven reports before retrying." and "under .raven" by "in the output directory".
    `raven-ir` and `raven-quint`: take the sentences on `raven quint verify`, `raven quint refute` and Veil from Raven's copy in place of the Apalache ones, without the install step. `homebrew-release:41`: name the output directory of `raven home`. The trees `.claude/skills` and `.codex/skills` stay equal wherever they are equal now.
11. Riela. In each `verify.py` and `routes.py` replace the `.raven` directory by `raven_paths.output_dir()`; the log path in the JSON result becomes absolute. `scripts/migration/test_verdict.py` runs a copy of `verify.py` in an empty project: copy `raven_paths.py` as well, add a stand-in `bin/raven` that answers only `home --create`, and compare the absolute log path. In the prompts and READMEs `.raven/raven` becomes `bin/raven`, `.raven/NAME` becomes "NAME in the directory that `raven home` prints", and bounded TLC becomes "`raven quint verify` for what must hold and `raven quint refute` for a witness or mutant".
    Add to each `test.md`: "Reuse a passed result with the same inputs, options and Raven commit." Add to each `review.md`: "Read the logs and repeat only what is missing, failed or outdated." `scripts/migration/ingest.py` writes the same texts into its prompts; change it together with `test_queue.py`.
12. Texts. `AGENTS.md`: section 10. `README.md`: the quick start of section 2; "Build output" says that `raven home` prints the directory and that no link is made, with one sentence on `raven builds unlink`; the examples use `out="$(mise exec -- raven home --create)"` and `"$out/gate.qnt"`; `raven quint verify specs/counter.qnt --invariant safe`; Veil is a step done once per machine, and Java is used by one check.
    `docs/migration/ravenuse-ai-usage-gauge.md`: one line below the title says that this file replaces its statements on `.raven`, `builds prepare` and TLC.
    `.github/workflows/verify.yml`: before `mise run test` add `mise run build:cli` and `mise exec -- bin/raven veil install`. The hosted machine starts empty.
13. The two Odin comments of section 4. Read the `odin-coding` skill and the safety guide first, and run the workflow's safety check with the base commit.
14. Run A1 to A8, C1 to C4 and C6, then `git diff --check`. A9 last, once.
15. Notes: commands with exit code and log, the table of section 5 with the new times, the dropped lines of 6.2 with their `--list` line, the searches of 6.4, remaining Java, checks without a verdict, runs saved, sections 11 to 13, and `needs-build.txt` for packages that only a build can judge.

Order: 1 to 3 first, then 4 to 9 driver by driver, each with its own test, then 10 to 13. The checks of step 14 come last.

## 10. Text for `AGENTS.md`

In the first section replace "Keep generated traces and binaries under .raven." by "Keep generated traces and binaries out of the checkout."
Replace the paragraph that starts "Bootstrap Raven with" and the line on the standalone Quint CLI by:

```markdown
Bootstrap Raven with `mise run builds:prepare`. The binary is `bin/raven`, which
`mise exec -- raven` finds. Run `mise run verify:formal` for the project and
`mise exec -- raven verify --list` to inspect the plan.

## Models

- What must hold: `mise exec -- raven quint verify MODEL --invariant NAME`. What must be
  violated, a witness or a mutant: `mise exec -- raven quint refute MODEL NAME`.
- Exit 0 is the expected verdict, 1 the opposite, 2 usage, 3 no verdict. Exit 3 is never
  a pass. A changed verdict is a finding: report it, do not adjust the model.
- At most two heavy searches at once, three minutes each.
- Exhaustive checks belong in `raven.json`. `tests/test_formal_plan.py` lists them.
- `raven veil install --check` must say `ready`. Installing Veil is a step of the machine,
  not of this project. Do not set RAVEN_VEIL_HOME here.

## Fewer runs

- While coding: `odin check` and the tests of the changed package.
- Part finished: only its models and proofs, with `mise exec -- raven verify PATH`.
- Review: read the logs. Repeat only what is missing, failed or outdated.
- Same inputs, options and Raven commit already passed: reuse the result.
- Complete test suite: once, before the merge.

## Output

Write disposable files to `$RAVEN_RUN_DIR` below `raven builds run -- PROGRAM`.
Write lasting output to the directory that `raven home --create` prints. Python
scripts take both from `scripts/raven_paths.py`. Quote the path.
In a checkout with old `.raven` links run `bin/raven builds unlink` once.
```

The passage on `scripts/odin_paths.py` stays. It is the scratch of the Odin compiler and has nothing to do with Raven.

## 11. Consumers

No neighbouring project names this repository as a submodule. The Homebrew
tap consumes released archives. The legacy checkout has its own Rust release
and smoke scripts. Emaki names historical commits in its migration inventory
and workflow metadata. These consumers require no change when taking the new pin.
Someone who reads `.raven/gauge-bundle` or calls `.raven/raven` must use `"$(raven home)/gauge-bundle"` and `bin/raven`.

## 12. Raven defects for the notes

- **Module constants.** `raven quint verify odin/resident_app/model/resident.qnt --main resident_near --init nearInit --step tlcStep --invariant safe` exits 3: `const NONE` is not known. With `--backend veil` the same command holds with 850,093 states.
  Small example, run with `--main near --invariant safe`: exit 3 automatically, "holds" with 1 state and `--backend veil`:

  ```quint
  module m {
    const N: int
    var x: int
    action init = x' = N
    action step = x' = x
    val safe = x == N
  }
  module near { import m(N = 1).* }
  ```

- **Repeated work.** Several entries for one model repeat its directed runs and simulation. There is no way to ask for an exhaustive check alone, so the extra entries carry a narrow `runs`, `samples` and `steps`.

Neither is worked around in `vendor`.

## 13. Gekko gaps

- None in drawing, window or input. This step adds no such code.
- Duplicates: `deps.py` is the same file in Raven, Viko, Emaki, Bukko and Gekko. This step takes Raven's version unchanged. `darwin_imports.py` exists only in some of them and belongs beside it.
- Candidate: `scripts/raven_paths.py` answers a question that every consumer with Python drivers has. If Emaki or Bukko needs the same lines, Raven's skill is the place for them. Decide that there, not here.

## 14. Left open

- The name `build:port-raven` stays, because the gate refuses removed tasks.
- Some package drivers still prove and simulate what `verify:formal` covers, because Riela also runs them as independent nodes. Section 16 removes the expensive repeats.
- `verify:gauge-bundle` is not part of `mise run test`, as before.
- The hosted workflow installs Veil on every run, which takes long and about 5 GB. A cache needs a decision on size and place.
- Veil for `tray_model` waits for a faster engine or a smaller step relation. The model does not change for it.

## 15. Implementation verification

| Scope | Result |
| --- | --- |
| A1, A2, A5–A8 | Passed. The clean and nested checkouts used direct output. The two usage-windows runs published separate evidence directories. Bundle build and publication used unoptimized compilation. |
| A3 | `mise run --jobs 2 verify:formal` exited 0 with 122 passed, 20 skipped and zero failed, blocked or unresolved parts. The 23 exhaustive cases included one TLC search. |
| A4 | Stage 2 and Stage 3, negative replay, the usage-sources and dashboard-scene drivers, and the focused native and harness tests passed. The visible-window drivers remain open for the independent gate. |
| C1 | All three simulator refutations found their expected initial counterexamples. The independent Veil cross-check rejected the surface and coordinator mutants. The snapshot mutant's auxiliary Veil cross-check reached the three-minute limit without a verdict. |
| C2–C4 and C6 | Passed. Dropping a check, changing its step and reporting no verdict all failed their acceptance controls. The onboarding replay rejected the approval-bypass mutant while the Quint model and its exhaustive check passed. |
| A9 | Open. The first gate run reached its 5400 s limit. Verify-3 completed `mise run test` in 1057 s with one failure in `verify:dashboard-panels`. The corrected checkout awaits the next complete gate run. |

The complete project run took about 55 minutes on the loaded host. Four
exhaustive parts exceeded three minutes of wall time, including checker
preparation. The isolated snapshot check in C1 kept its three-minute limit.

## 16. Revision after the merge with the published line

The published line got its own move to Veil while this step was under review.
Where this section differs from an earlier one, this section is valid.

**Coverage.** The line checks five models exhaustively that sections 5 and 6.3
only simulate. They join `raven.json`, which then has 28 checks and one
expected violation, 129 parts in all:

| Model | Invariant | States |
| --- | --- | ---: |
| `odin/gauge_app/quota.qnt` | `safe` | 199 |
| `odin/gauge_app/query.qnt` | `safe` | 147 |
| `odin/dashboard_scene/panel_order/order.qnt` | `safe` | 921,601 |
| `odin/resident_app/settings_gesture.qnt` | `safe` | 726 |
| `specs/itf_showcase.qnt`, `showcase_bounded` | `bounded` | 2,313 |

`refute` of `before_turn_limit` shows that the bounded paint model reaches its
full depth of six turns. No test starts TLC directly any more, so A2 permits no
such place. `test_parallel_quint.py` checks two concurrent Veil runs instead.
The tests of the verdict parsers carry the line's names, `test_quint_gate.py`
and `test_quint_verify.py`.

**Fault controls.** A fault control changes a copy of the source, model or
proof and expects a failure. Ordinary runs only check that the text it replaces
still exists. `ODIN_CHECK_CONTROLS=1`, `test:controls` and `test:release` run
them. Refusing a tampered trace or a malformed file is an ordinary test and
always runs. The convention and its helper come from Gekko.

**Test time.** The checks of `mise run test` are dependencies and run at the
same time under the mise job limit. There are no serial steps in its `run` list. The resident
and tray drivers no longer repeat proofs that `verify:formal` runs. The
migration driver no longer repeats steps of the `check.py` it starts. The two
paint test programs keep all their tests and run side by side.

Running the checks together exposed a race in the live dashboard test
`g2_live_close_reopen_quit`. The usage worker and the limits worker finish in
any order, and the test read the subscription rings as soon as the usage was
drawn. It must wait until the limits are read, accepted and applied. The limit
of 3000 turns still fails a run in which they never arrive, with the step
and cache validity in the diagnostic. A private test copy reproduced the race
in all four modes with a two-second delay before the limits result was posted.
All modes passed with the wait. With the fixture removed, the corrected test
reached the turn limit at step 1 and reported invalid limits. The race is older
than this step. The product shows the limits when they arrive, and the check
stays in `depends`.

The independent pixel oracle of the paint tests computed the same values for
every pixel. It now works out the clear color once, the blend of a command once
for each byte value, and skips rows that are equal byte for byte. The formulas,
tolerances, images and tests are the same. Tasks that still exceed 300 seconds
are listed in the notes with processor time beside wall time.

**Reuse.** Four replays read nothing but their traces and say so with
`"inputs": []`. The paint replay depends on the GPU and the installed fonts, so
it runs every time. The TLC check does as well, because Raven does not identify
the Java checker.

**Verification.** Verify-3 completed the full test in 1057 seconds with
the dashboard race as its sole failure. The focused dashboard panels and
gauge app tasks passed after the correction. Each paint binary passed all
21 tests in about 162 seconds, compared with about 660 seconds in Verify-3.
The opt-in paint driver detected all 24 fault controls and rejected both
doctored traces. `mise run --jobs 2 verify:formal` reported 129 passes, 20 skips
and zero failures, blocked or unresolved parts in 30 seconds. Six parts ran
and 123 were reused. The resident driver took 183 seconds in the earlier
focused run. The next complete `mise run test` is assigned to the
independent gate.

**Duplicates between the repositories.** `scripts/check_modes.py` and
`scripts/fault_controls.py` are now copies of Gekko's files. They belong in
Raven, beside `deps.py`.
