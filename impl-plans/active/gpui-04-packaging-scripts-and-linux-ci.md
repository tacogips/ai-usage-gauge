# GPUI-04: Packaging Scripts and Clean-Checkout Linux CI Workflow

**Plan ID**: `gpui-04-packaging-scripts-and-linux-ci`
**Status**: Pending
**Design Reference**: `design-docs/specs/design-pure-gpui-migration.md#clean-checkout-linux-release-resolution-githubworkflowslinux-amd64-buildyml`, `design-docs/specs/design-pure-gpui-migration.md#build-frontend-cleanup-packaging-and-release-changes`
**Wave**: 2 (parallel with `gpui-03-core-sessions-and-refresh-outcomes`)
**Depends On**: `gpui-01-workspace-and-app-scaffold`

## Purpose and Context

Decouple all macOS desktop app bundle and Homebrew packaging scripts from Tauri and `frontend/dist`, and update `.github/workflows/linux-amd64-build.yml` (`GPUI-DESIGN-01`) so clean Linux checkouts provision the pinned sibling `tacogips/emaki` checkout under Rust `1.100.0`, compile only headless `ai-usage-core` and `ai-usage-cli`, run the installed-assets smoke test, and upload the staged archive from the matching path.

## Non-Goals

- Do NOT run `cargo` or modify `target/` in this plan (keeps Wave 2 100% disjoint from `gpui-03`'s `target` artifact root).
- Do NOT execute live Apple notarization, signing, or GitHub release uploads.
- Do NOT remove `frontend/` asset staging from `.github/workflows/linux-amd64-build.yml` (Linux CLI release still ships optional browser assets for `ai-usage-gauge serve`).

## Target Files and Contracts

- `scripts/build-local-app.sh`:
  - Remove `$app/Contents/Resources/Web` directory creation and `cp -R "$project_root/frontend/dist"/. ...`.
  - Keep `cargo build --manifest-path "$project_root/Cargo.toml" --release -p ai-usage-cli -p ai-usage-gauge-app`, copying both binaries + `Resources/AppIcon.icns` + `Resources/MenuBarInfo.plist`, version replacement, `plutil -lint`, and ad-hoc `codesign`.
- `scripts/build-e2e-app.sh`:
  - Remove `$app/Contents/Resources/Web` directory creation and `cp -R "$project_root/frontend/dist"/. ...`.
  - Keep bundle staging, `com.tacogips.ai-usage-gauge.e2e` bundle ID, version replacement, `plutil -lint`, and ad-hoc `codesign`.
- `scripts/build-homebrew-cask-release.sh`:
  - Update usage text from `"pure Rust + Tauri v2 Homebrew Cask"` to `"pure Rust + GPUI Homebrew Cask"`.
  - Remove `$staged_app/Contents/Resources/Web` creation and `cp -R "$repo_root/frontend/dist/." ...`.
  - Preserve Developer ID signing, `notarytool`, `stapler`, `spctl`, DMG creation, and `.sha256` generation.
- `scripts/build-homebrew-release.sh`:
  - Update usage text from `"Rust + Tauri v2 macOS archives"` to `"Rust + GPUI macOS archives"`.
  - Move `mkdir -p "$work_dir/share/ai-usage-gauge/web"` (currently line 127) inside the `[[ -f "$repo_root/frontend/dist/index.html" ]]` guard and stage `frontend/dist` into `$work_dir/share/ai-usage-gauge/web/` ONLY when `frontend/dist/index.html` exists so formula builds succeed cleanly without `frontend/dist` and never emit an empty `share/ai-usage-gauge/web` directory.
- `scripts/render-homebrew-formula.sh`:
  - Guard `share.install "share/ai-usage-gauge" if File.directory?("share/ai-usage-gauge")` inside the rendered formula's `def install` block.
- `.github/workflows/linux-amd64-build.yml`:
  - Update Rust toolchain from `"1.98.1"` to `"1.100.0"`.
  - Replace single checkout with two pinned sibling checkouts under `${{ github.workspace }}`:
    - `ai-usage-gauge`: `path: ai-usage-gauge`, `persist-credentials: false`.
    - `tacogips/emaki`: `repository: tacogips/emaki`, `ref: 08e868bce4767f43306d97e4bcf165f21dde0c89`, `path: emaki`, `token: ${{ secrets.EMAKI_READ_TOKEN || github.token }}`, `persist-credentials: false`.
  - Set `working-directory: ai-usage-gauge/frontend` on `Build Frontend Assets`.
  - Set `working-directory: ai-usage-gauge` on `Build And Verify Linux amd64 CLI`, keeping `cargo test --locked -p ai-usage-core -p ai-usage-cli`, `cargo build --locked --release -p ai-usage-cli --target x86_64-unknown-linux-gnu`, staging `dist/linux-amd64`, running `scripts/smoke-dashboard.sh --port 18083 --binary dist/linux-amd64/bin/ai-usage-gauge --installed-assets`, and archiving `dist/ai-usage-gauge-linux-amd64.tar.gz`.
  - Update `actions/upload-artifact` `path` to `ai-usage-gauge/dist/ai-usage-gauge-linux-amd64.tar.gz` and keep `if-no-files-found: error`.

## Existing Code to Imitate

- Existing argument validation and dry-run plan output in `scripts/build-homebrew-cask-release.sh` and `scripts/build-homebrew-release.sh`.
- Existing action SHA pinning in `.github/workflows/linux-amd64-build.yml`.

## Key Pitfalls and Invariants

- Preserve exact action commit SHA pinning in `.github/workflows/linux-amd64-build.yml` (do not downgrade pinned action SHAs to floating tags).
- Ensure `scripts/build-local-app.sh`, `scripts/build-e2e-app.sh`, and `scripts/build-homebrew-cask-release.sh` contain ZERO references to `frontend/dist` or `Resources/Web`.
- Ensure the archive path written in the build step (`ai-usage-gauge/dist/ai-usage-gauge-linux-amd64.tar.gz`) matches `actions/upload-artifact` `path:` byte-for-byte.

## Test Cases and Verification

- Verification commands:
  - `bash -n scripts/build-local-app.sh scripts/build-e2e-app.sh scripts/build-homebrew-cask-release.sh scripts/build-homebrew-release.sh scripts/render-homebrew-formula.sh` (exit 0)
  - `rg -n 'frontend/dist|Resources/Web|Tauri' scripts/build-local-app.sh scripts/build-e2e-app.sh scripts/build-homebrew-cask-release.sh; test $? -eq 1` (zero matches)
  - `scripts/build-homebrew-cask-release.sh --dry-run` (exit 0, prints `0.9.0`)
  - `scripts/build-homebrew-release.sh --dry-run` (exit 0, prints `0.9.0`)
  - `rg -n 'toolchain: "1.100.0"|08e868bce4767f43306d97e4bcf165f21dde0c89|ai-usage-gauge/dist/ai-usage-gauge-linux-amd64.tar.gz|if-no-files-found: error' .github/workflows/linux-amd64-build.yml` (all 4 matches present)

## Completion Criteria

- [x] All four desktop/Homebrew build scripts pass `bash -n` and no longer require `frontend/dist` or Tauri.
- [x] Both Homebrew `--dry-run` commands exit 0 and reference version `0.9.0`.
- [x] `.github/workflows/linux-amd64-build.yml` uses Rust `1.100.0`, pins sibling `tacogips/emaki`, runs headless CLI build + installed-assets smoke in `ai-usage-gauge`, and uploads `ai-usage-gauge/dist/ai-usage-gauge-linux-amd64.tar.gz` with `if-no-files-found: error`.

## Progress Log

- 2026-12-11: Plan created.
- 2026-12-11: Refined `scripts/build-homebrew-release.sh` to guard `mkdir -p "$work_dir/share/ai-usage-gauge/web"` so absent `frontend/dist` leaves no empty `share/` directory.

## Amendment 2026-12-11 (blocked-wave-scope-or-contract, round 1)

- Advanced the pinned `tacogips/emaki` commit SHA in `.github/workflows/linux-amd64-build.yml` (and the verification grep command) from baseline `4153547fcbb444fc787ddab77b59d562a441f6bc` to `08e868bce4767f43306d97e4bcf165f21dde0c89` per `design-docs/specs/design-pure-gpui-migration.md:62` ("updated whenever `../emaki` advances") so clean Linux headless CLI builds match the `Cargo.lock` dependency graph (`serde =1.0.230`, `serde_json =1.0.157`) produced by `gpui-01-workspace-and-app-scaffold`. No `writePaths` changes required.

- 2026-12-11: Implemented GPUI packaging decoupling, optional formula browser assets, and pinned sibling Linux CI checkout. Final plan gates recorded under `tmp/gpui-migration-20261211/gpui-04-packaging-scripts-and-linux-ci/`; formal reviews and integration remain downstream.
