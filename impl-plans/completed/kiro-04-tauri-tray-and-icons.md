# Plan kiro-04-tauri-tray-and-icons: Tauri Tray Icons, Menu Integration, and Main Modularization

- **planId**: `kiro-04-tauri-tray-and-icons`
- **dependsOn**: `["kiro-01-core-types-and-fetcher", "kiro-02-frontend-dashboard", "kiro-03-cli-rate-limits"]`
- **writePaths**:
  - `src-tauri/src/main.rs`
  - `src-tauri/src/tray_runtime.rs`
  - `src-tauri/src/tray_icons.rs`
  - `src-tauri/src/tray_menu.rs`
  - `src-tauri/tests/tray_icons_tests.rs`
  - `src-tauri/tests/ipc_and_menu_tests.rs`
  - `target`
- **sharedPaths**: `[]`
- **artifactRoots**:
  - `target`
- **designReferences**:
  - `design-docs/specs/design-subscription-rate-limits.md` ("Tauri Tray App Integration and Modularization")

## Intent and Repository Context

Integrate Amazon Kiro into the Tauri v2 macOS menu-bar app (`src-tauri`): add Kiro template logo artwork with area-proportional bottom-to-top fill, wire Kiro into `TrayViewModel`, `format_provider_menu_lines` (including credit reset datetime and countdown), tray menu provider rows, and `Usage icons` / `Ratio text` submenus. Simultaneously modularize `src-tauri/src/main.rs` (currently 1003 lines, above the 1000-line repository limit) by extracting tray setup and menu helpers into `src-tauri/src/tray_runtime.rs` so every Rust file stays well under 1000 lines.

Existing repository code to imitate:
- `src-tauri/src/tray_icons.rs:gemini_art`, `TrayIconRenderer::new`, `TrayIconRenderer::render_strip`.
- `src-tauri/src/tray_menu.rs:TrayViewModel::build`, `rate_limit_fraction`, `pie_chart_label`, `format_provider_menu_lines`.
- `src-tauri/src/main.rs:pie_chart_id_key`, `pie_chart_from_key`, `pie_chart_menu_label`, `setup_tray`.
- `src-tauri/tests/tray_icons_tests.rs` and `src-tauri/tests/ipc_and_menu_tests.rs`.

## Non-Goals

- Do NOT modify `crates/ai-usage-core/`, `crates/ai-usage-cli/`, `frontend/`, `src-tauri/src/lib.rs`, `src-tauri/src/dialogs.rs`, `src-tauri/src/ipc.rs`, `src-tauri/Cargo.toml`, `README.md`, `llms.txt`, or `design-docs/`.
- Do NOT touch `.agents/skills/apple-notarization-setup/SKILL.md` or `.agents/skills/macos-cask-release/SKILL.md`.
- Do NOT change existing Claude, Codex, Gemini, or Budget icon masks, menu item IDs, or IPC behavior.

## Target Files, Symbols, and Contracts

1. **`src-tauri/src/tray_icons.rs`**:
   - Add `fn kiro_art() -> Artwork` using `tiny_skia::PathBuilder` + `Pixmap::new(36, 36)` to draw a crisp, clean 36x36 Kiro silhouette (rounded ghost outline with large contiguous solid interior so area-proportional bottom-to-top fill `fill_height_fraction` is monotonic and legible at 18pt template scale).
   - Add `pub kiro: Artwork` field to `TrayIconRenderer` initialized via `kiro: kiro_art()`.
   - Update `render_strip` provider match to route `Some(RateLimitProvider::Kiro) => &self.kiro` (do not fall through to `&self.codex`).

2. **`src-tauri/src/tray_menu.rs`**:
   - In `TrayViewModel::build`:
     - Map `RateLimitProvider::Kiro => "Kiro"` in the provider display name match.
     - For `RateLimitProvider::Kiro` (and any provider with `credits`), tooltip credit lines format cleanly (existing logic emits `"{name} credit: {pct:.0}%"` when `used_percent` is present, e.g., `"Kiro credit: 25%"`).
   - In `rate_limit_fraction`: match `PieChartId::ClaudeCredit | PieChartId::CodexCredit | PieChartId::KiroCredit` using `p.credits.as_ref().and_then(|c| c.used_percent).map(|v| v / 100.0)`.
   - In `pie_chart_label`: add `PieChartId::KiroCredit => "Kiro Credit"`.
   - In `format_provider_menu_lines`:
     - When `p.credits` is `Some(c)` and `c.enabled`, if `let Some(resets_at) = c.resets_at`, push `format!("Credit {} ({})", format_reset_datetime(resets_at, now, tz), format_reset_countdown(resets_at, now))` onto `reset_parts` so Kiro's reset date and countdown render on the second menu line.

3. **`src-tauri/src/main.rs` and `src-tauri/src/tray_runtime.rs`** (new binary-crate module):
   - Declare `mod tray_runtime;` in `src-tauri/src/main.rs`.
   - Make `pub(crate) struct AppRuntime` (with `pub(crate)` fields) and `pub(crate) fn show_dashboard_window` accessible to `tray_runtime`.
   - Move `pie_chart_id_key`, `pie_chart_from_key`, `pie_chart_menu_label`, and `pub(crate) fn setup_tray` from `src-tauri/src/main.rs` into `src-tauri/src/tray_runtime.rs`.
   - Call `tray_runtime::setup_tray(app, runtime_for_setup.clone())?` in `main.rs`.
   - In `src-tauri/src/tray_runtime.rs`:
     - Add `PieChartId::KiroCredit => "kiroCredit"` in `pie_chart_id_key`.
     - Add `"kiroCredit" => Some(PieChartId::KiroCredit)` in `pie_chart_from_key`.
     - Add `PieChartId::KiroCredit => "Kiro credit"` in `pie_chart_menu_label`.
     - Add `provider_kiro` and `provider_kiro_reset` menu items below Gemini in the tray menu, seeded on frame 0 via `format_provider_menu_lines(initial_rl.as_ref(), RateLimitProvider::Kiro, "Kiro", startup_now, runtime.tz)` (which automatically omits expired Kiro credits because `cached_snapshot(startup_now)` filters them in `ai-usage-core`), and updated on every render tick in Task C.
   - Verify BOTH `src-tauri/src/main.rs` and `src-tauri/src/tray_runtime.rs` are strictly under 1000 lines (`main.rs` ~420 lines, `tray_runtime.rs` ~620 lines).

4. **`src-tauri/tests/tray_icons_tests.rs`**:
   - Include `&r.kiro` in `assets_and_masks` check (`solid`, `interior`, `outline` non-empty; `cumulative_interior_by_row` monotonic).
   - Add Kiro fill progression (`[0.0, 0.05, 0.5, 1.0]`, pure black RGB `[0, 0, 0]` template alpha) and unavailable slash (`None != Some(0.0)`) assertions for `PieChartId::KiroCredit`.

5. **`src-tauri/tests/ipc_and_menu_tests.rs`**:
   - Add `resets_at: None` to existing `RateLimitCredits` struct literal.
   - Add tests verifying:
     - `TrayViewModel::build` with `PieChartId::KiroCredit` selected in `menu_bar_pie_charts` and `menu_bar_ratio_labels` produces a Kiro `MenuBarStatusEntry` with expected `fraction`, `show_icon: true`, `ratio_label`, tooltip entry (`"Kiro credit: ..."`), and `usage_icon_items` includes `PieChartId::KiroCredit`.
     - `format_provider_menu_lines` for `RateLimitProvider::Kiro` with `used_percent: Some(25.0)` and `resets_at: Some(...)` emits `"Kiro: Credit 25%"` on line 1 and `"  Reset: Credit <dt> (<countdown>)"` on line 2.

## Key Invariants and Pitfalls

- **`pie_chart_from_key` omission pitfall**: `Usage icons` and `Ratio text` menu click handlers parse `icon:<key>` and `ratio:<key>` through `pie_chart_from_key`. Missing `"kiroCredit"` there would make the Kiro submenu items silently ignore clicks!
- **Template icon RGB invariant**: macOS template images in `TrayIconRenderer` MUST keep RGB bytes `[0, 0, 0]` and encode shape strictly in the alpha channel (enforced by `tray_icons_tests.rs`).
- **Frame-0 expired-credit safety**: `setup_tray` passes `startup_now` into `svc.cached_snapshot(startup_now)` — do not bypass `cached_snapshot` by reading `rate-limits.json` directly in `src-tauri`.
- **File size limit**: every `.rs` file in `src-tauri/src/` must be strictly `< 1000` lines.

## Test Cases

- `src-tauri/tests/tray_icons_tests.rs`:
  - `TrayIconRenderer::new().kiro` -> non-empty `solid`, `interior`, `outline`; monotonic `cumulative_interior_by_row`.
  - `render_strip` for `PieChartId::KiroCredit` at `0.0, 0.05, 0.5, 1.0` -> non-decreasing alpha sum, all RGB `[0, 0, 0]`; `None` differs from `Some(0.0)` (diagonal slash).
- `src-tauri/tests/ipc_and_menu_tests.rs`:
  - `TrayViewModel::build` with Kiro provider + `PieChartId::KiroCredit` selected -> entry fraction matches `used_percent / 100.0`, ratio label matches `"25%"`, tooltip contains `"Kiro credit: 25%"`, `usage_icon_items` includes `KiroCredit`.
  - `format_provider_menu_lines` for `RateLimitProvider::Kiro` with `resets_at` -> line 1 `"Kiro: Credit 25%"`, line 2 `"  Reset: Credit 12/03 09:00 (5d)"` (for the deterministic test clock/tz).
  - `format_provider_menu_lines` for unavailable Kiro (`status: Unavailable`, `credits: None`) -> line 1 `"Kiro: Unavailable"`, line 2 `"  Reset: -"`.

## Verification Commands and Acceptance Criteria

```bash
rustfmt --edition 2021 --check src-tauri/src/main.rs src-tauri/src/tray_runtime.rs src-tauri/src/tray_icons.rs src-tauri/src/tray_menu.rs src-tauri/tests/tray_icons_tests.rs src-tauri/tests/ipc_and_menu_tests.rs
cargo test --locked -p ai-usage-gauge-app
cargo clippy --locked -p ai-usage-gauge-app --all-targets -- -D warnings
wc -l src-tauri/src/*.rs
```

Done when:
- All commands exit `0`.
- All `tray_icons_tests` and `ipc_and_menu_tests` pass.
- Every `.rs` file in `src-tauri/src/` is strictly under 1000 lines.

## Amendment 2026-12-02 (blocked-wave-scope-or-contract, round 1)

- Authorized the repository's configured default Cargo output directory `target` (gitignored via `.gitignore`) in `writePaths` and `artifactRoots`, replacing `tmp/cargo-target/kiro-04-tauri-tray-and-icons`.
- Removed `CARGO_TARGET_DIR` redirection from the verification commands so Cargo writes directly to `target`.
- Added `kiro-03-cli-rate-limits` to `dependsOn` so `kiro-04-tauri-tray-and-icons` runs in its own wave with sole ownership of `target` (preventing same-wave write clashes). Never stage or commit `target/`.

## Amendment 2026-12-02 (blocked-wave-scope-or-contract, round 2)

- Amended the standalone `rustfmt` verification command to pass `--edition 2021` (`rustfmt --edition 2021 --check ...`), matching `[workspace.package] edition = "2021"` in `Cargo.toml`, so existing `async` code in `src-tauri/src/main.rs` and `src-tauri/src/tray_runtime.rs` parses cleanly without hitting the Rust 2015 default blocker.
- Note: formatting the 6 owned `src-tauri` files with `rustfmt --edition 2021` resolves all pre-existing `cargo fmt -p ai-usage-gauge-app` diffs in `src-tauri`.

## Progress Log

Record progress only in this worker's own progress note; read each target file fresh before editing, verify pre/post content hashes to detect drift, never modify `impl-plans/active/` or run concurrent git operations, and keep all edits strictly within `writePaths`.

### Implementation progress 2026-12-02

- Extracted tray setup and chart key helpers into `src-tauri/src/tray_runtime.rs`; Kiro rows initialize from the cached snapshot and refresh on render, with both submenu key mappings.
- Added Kiro template artwork, credit fraction and reset formatting, and focused artwork, menu, view-model and key-roundtrip tests.
- Verification evidence is recorded under `tmp/kiro-usage-20261202/kiro-04-tauri-tray-and-icons/`; formal review and downstream workspace gates remain separate workflow steps.
- Assigned completion criteria met: rustfmt, app tests (13 passed), app clippy, and source line counts all exit 0; the largest Tauri source is `tray_runtime.rs` at 650 lines.
