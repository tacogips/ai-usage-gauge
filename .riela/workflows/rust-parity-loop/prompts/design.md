# Rust-to-Odin Parity Design (Opus)

You are the design architect for `ai-usage-gauge` (Odin native macOS app).
Read `AGENTS.md`, `docs/migration/README.md`, and inspect the Rust reference at git commit `163980da7b7c6e8ac473dd12a56a056b564994a3` as well as the latest Odin commit (`HEAD`).

## Goal
Produce a concise, actionable design document at `docs/migration/rust-parity-design.md` covering the remaining user-facing Rust features NOT yet in Odin (excluding areas where Odin is already superior: native Metal Gekko UI ~14–37 MB RAM, stay-open NSVisualEffectView popover, pale-mint theme, 2-decimal USD display, 64 KiB streaming scanner + binary `usage-cache-v2.bin`, direct distribution without sandbox):

1. **Custom Model Colors (`chart-colors-v1`)**: allow user-configured per-model hex color overrides in `<state_dir>/chart-colors-v1.json`, applied in `odin/dashboard_scene/build.odin` swatches and stacked bars.
2. **Directory Display Name Overrides (`directory-names-v1`)**: allow custom friendly names for directories in `<state_dir>/directory-names-v1.json`, applied in `odin/gauge_app/app/dir_cache.odin` when interning directories.
3. **Selected Provider Persistence & Panel Collapse Persistence**: persist selected provider key and per-panel collapse flags cleanly alongside `dashboard-filters-v1` (with Lean 4 & Quint invariants updated or extended).
4. **Custom Date Range (start/end date pan/bounds)** or **Per-machine status/error surfacing** for `odin/gauge_app/app/remote_ssh.odin`.
5. **Audit of commit `138bbe6`**: note any edge cases or missing unit tests in Directory/Effort grouping, Clear Cache, Custom Hours cycle, Custom CLI paths, Unauthorized status, and Remote SSH sync.

## Hard Constraints
- Respect `tests/ui_boundary.py` (never mention `MTL`, `NSStatusBar`, `NSStatusItem`, `NSMenu`, `darwin/AppKit`, `darwin/Metal` anywhere under `odin/`).
- Keep `MAX_CELLS = MAX_SESSIONS = 1024`.
- Keep all existing Lean/Quint proofs passing and extend `FilterPrefs.lean` / `filter_prefs.qnt` if filter schema changes.
- Do NOT touch unrelated local edits in `odin/resident_app/neon_contract_test.odin` or `odin/resident_app/settings_test.odin`.

Write `docs/migration/rust-parity-design.md` with exact file paths, struct/API changes, invariants, and test cases.
