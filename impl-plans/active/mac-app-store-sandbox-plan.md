# Implementation Plan: Mac App Store Sandboxed Edition (`mas`)

Design spec: [design-mac-app-store-sandbox.md](../../design-docs/specs/design-mac-app-store-sandbox.md)

## Phase 1: Sandbox Feature Flag & Container Paths
- [ ] Add `mas` Cargo feature to `crates/ai-usage-core/Cargo.toml` and `crates/ai-usage-app/Cargo.toml`.
- [ ] Add `is_sandboxed()` runtime check (`APP_SANDBOX_CONTAINER_ID`) and sandbox-safe `AppPaths` resolution.
- [ ] Gate CLI-only rate-limit fetchers (`GeminiFetcher`, `MuseFetcher`, `KiroFetcher`), `/usr/bin/security` Keychain invocation, and remote SSH collector behind `#[cfg(not(feature = "mas"))]` (or runtime `!is_sandboxed()`).

## Phase 2: Security-Scoped Bookmarks & Folder Picker UI
- [ ] Implement macOS `NSOpenPanel` + security-scoped bookmark manager (`crates/ai-usage-app/src/sandbox_bookmarks.rs`) with RAII `SecurityScopedAccess` guard and `bookmarks.json` persistence.
- [ ] Wire granted directory paths (`claude_dir`, `codex_dir`, `antigravity_dir`) into `SnapshotService` and `RateLimitUsageService` (Codex `auth.json` + Claude `.credentials.json`).
- [ ] Add a **Data folders** card in Settings (and empty-state CTA in Dashboard) for MAS builds, replacing the **Command paths** UI.

## Phase 3: Sandbox-Safe IPC & Helper Binary
- [ ] Add Unix domain socket transport (`$TMPDIR/ai-usage-gauge-control.sock`) for resident <-> GPUI control IPC in `mas` mode so `com.apple.security.network.server` is not required.
- [ ] Add `ai-usage-gauge-ui` helper binary target (thin wrapper invoking GPUI UI mode) to be placed in `Contents/Helpers/` and signed with `com.apple.security.inherit`.

## Phase 4: MAS Entitlements, Packaging, and TestFlight Upload
- [ ] Add `Resources/mas/AIUsageGauge.entitlements`, `Resources/mas/AIUsageGaugeUI.entitlements`, and `Resources/mas/Info.plist` (`LSApplicationCategoryType`, `ITSAppUsesNonExemptEncryption`).
- [ ] Add `scripts/build-mas-release.sh` and `mise.toml` tasks (`build:mas`, `validate:mas`, `upload:mas`) using `lipo` universal binaries, `embedded.provisionprofile`, `codesign`, and `productbuild`.
- [ ] Create the App Store Connect app record, download the Mac App Store provisioning profile, build & upload `.pkg` to TestFlight, and verify sandbox behavior on a clean Mac account.
