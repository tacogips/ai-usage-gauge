# Design: Mac App Store Sandboxed Edition (`mas`)

## 1. Goal

Distribute `ai-usage-gauge` on the **Mac App Store** while preserving the full unsandboxed **Developer ID / Homebrew Cask** edition.

The Mac App Store requires **App Sandbox (`com.apple.security.app-sandbox = true`)**, strict entitlement justification, a universal (`arm64` + `x86_64`) signed `.pkg`, and App Store Connect / TestFlight validation.

## 2. Capability Matrix: Homebrew vs. Mac App Store

| Feature | Homebrew / Developer ID | Mac App Store (`mas`) | Notes |
| --- | --- | --- | --- |
| Zero-GPU resident menu bar + on-demand GPUI windows | Yes | Yes | Uses `AIUsageGaugeUI` helper with `com.apple.security.inherit` and container Unix socket IPC |
| Local Claude Code / Codex / Antigravity token & cost history | Automatic (`~/.claude`, `~/.codex`, `~/.gemini`) | User-granted folders via `NSOpenPanel` + security-scoped bookmarks | Onboarding / Settings folder picker with hidden files shown |
| Codex subscription rate limits (`chatgpt.com/backend-api/wham/usage`) | Yes (`~/.codex/auth.json` + JSONL fallback) | Yes (via user-granted `~/.codex` bookmark + HTTPS client) | Direct HTTPS; no external CLI required |
| Claude Code subscription rate limits (`api.anthropic.com/api/oauth/usage`) | Yes (Keychain via `/usr/bin/security` or `~/.claude/.credentials.json`) | Yes when `~/.claude/.credentials.json` is present in granted folder | Sandboxed apps cannot read Claude Code's Keychain item via `/usr/bin/security` |
| External CLI rate limits (`agy`, `muse`, `kiro-cli`) & custom command paths | Yes | Disabled | App Sandbox forbids executing arbitrary user-installed external binaries |
| Remote SSH machine collection (`ssh`) | Yes | Disabled | App Sandbox forbids spawning `/usr/bin/ssh` with `~/.ssh` keys |
| Launch at Login | Yes (`SMAppService.mainApp`) | Yes (`SMAppService.mainApp`) | Fully App Sandbox compliant |
| Embedded CLI (`ai-usage-gauge`) | Bundled & symlinked by Homebrew | Omitted | Mac App Store apps do not install `/usr/local/bin` CLI symlinks |

## 3. Sandbox Architecture

### 3.1 Compile-Time Feature & Runtime Detection

- Add a `mas` Cargo feature on `ai-usage-core` and `ai-usage-gauge-app` (`#[cfg(feature = "mas")]`).
- Also provide a runtime helper `is_sandboxed()` checking `std::env::var_os("APP_SANDBOX_CONTAINER_ID").is_some()` so sandbox-safe behavior is enforced whenever running inside an App Sandbox container.
- In `mas` builds:
  - `AppPaths` resolves config, state, cache, and logs inside the sandbox container (`dirs::data_local_dir()` / `Library/Application Support/ai-usage-gauge` and `Library/Caches/ai-usage-gauge`).
  - CLI-only providers (`Gemini` rate limits via `agy`, `Muse` via `muse`, `Kiro` via `kiro-cli`) and `CommandPathsEditor` are hidden in UI and skipped by `RateLimitUsageService`.
  - Settings and Dashboard display a concise folder-access card (`Data folders`) instead of `Command paths`.

### 3.2 Security-Scoped Bookmarks for Local Log Folders

Sandboxed macOS apps cannot read `~/.claude`, `~/.codex`, or `~/.gemini/antigravity-cli` without explicit user consent.

1. **Folder selection (`NSOpenPanel`)**:
   - Present a native `NSOpenPanel` with:
     - `canChooseDirectories = true`, `canChooseFiles = false`
     - `showsHiddenFiles = true` (so `.claude`, `.codex`, `.gemini` are visible)
     - Default directory set to the user's real home directory (`NSHomeDirectory()` resolved outside container via `getpwuid`, or `/` fallback).
2. **Bookmark persistence**:
   - Create an app-scoped read-only security-scoped bookmark:
     `NSURLBookmarkCreationWithSecurityScope | NSURLBookmarkCreationSecurityScopeAllowOnlyReadAccess`.
   - Persist base64-encoded bookmark blobs per logical source (`claude_dir`, `codex_dir`, `antigravity_dir`) in `<container>/Library/Application Support/ai-usage-gauge/bookmarks.json` (mode `0600`).
3. **Scoped access guard**:
   - Introduce a small RAII guard `SecurityScopedAccess` in `crates/ai-usage-app` (macOS Objective-C/CoreFoundation bridge) that calls `startAccessingSecurityScopedResource()` before snapshot/rate-limit reads and `stopAccessingSecurityScopedResource()` on drop.
   - If a bookmark is stale (`isStale == true`), regenerate and re-save it automatically.
   - If a folder has not yet been granted, show a clear `"Grant access..."` button in Settings and the Dashboard sidebar/empty state.

### 3.3 Resident-to-GPUI IPC Without `network.server` Entitlement

Currently, the resident daemon binds `127.0.0.1:0` for `--ui dashboard` and `--ui settings` child processes. Requesting `com.apple.security.network.server` triggers extra App Review scrutiny.

- In `mas` mode, bind a **Unix domain socket** inside the app's sandbox container temporary directory (`$TMPDIR/ai-usage-gauge-control.sock`, mode `0600`) instead of a TCP loopback port, while keeping the same HTTP/1.1 + bearer token protocol over the Unix stream.
- Package the GPUI window binary as a dedicated helper (`Contents/Helpers/ai-usage-gauge-ui` or `Contents/MacOS/ai-usage-gauge-ui`) signed with `com.apple.security.app-sandbox = true` and `com.apple.security.inherit = true`, so it inherits the parent app's sandbox and can connect to the container socket.

## 4. Entitlements & `Info.plist`

### 4.1 Main App Entitlements (`Resources/mas/AIUsageGauge.entitlements`)

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.app-sandbox</key>
  <true/>
  <key>com.apple.security.network.client</key>
  <true/>
  <key>com.apple.security.files.user-selected.read-only</key>
  <true/>
  <key>com.apple.security.files.bookmarks.app-scope</key>
  <true/>
</dict>
</plist>
```

### 4.2 GPUI Helper Entitlements (`Resources/mas/AIUsageGaugeUI.entitlements`)

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.app-sandbox</key>
  <true/>
  <key>com.apple.security.inherit</key>
  <true/>
</dict>
</plist>
```

### 4.3 `Info.plist` Requirements

- `LSApplicationCategoryType`: `public.app-category.developer-tools`
- `ITSAppUsesNonExemptEncryption`: `false` (uses only standard Apple/TLS HTTPS)
- `CFBundleShortVersionString`: semantic version from `VERSION` (e.g. `0.9.1`)
- `CFBundleVersion`: strictly increasing numeric build number (e.g. `2026121201`)

## 5. Signing, Packaging, and Upload Pipeline

- **Certificates (already present locally)**:
  - `Apple Distribution: Yusuke Kawada (8PKFF2ML23)`
  - `3rd Party Mac Developer Installer: Yusuke Kawada (8PKFF2ML23)`
- **Provisioning Profile**:
  - Mac App Store distribution profile for the chosen bundle ID, downloaded locally (never committed to Git) and copied to `AIUsageGauge.app/Contents/embedded.provisionprofile` during build.
- **Universal Binary**:
  - Compile `aarch64-apple-darwin` and `x86_64-apple-darwin` with `--features mas`, then combine with `lipo -create`.
- **Installer Package**:
  - Sign helper binary -> sign main `.app` with `codesign --force --options runtime --entitlements ... --sign "Apple Distribution: ..."`.
  - Build `.pkg` with `productbuild --component AIUsageGauge.app /Applications --sign "3rd Party Mac Developer Installer: ..." dist/mas/AIUsageGauge-<version>.pkg`.
- **Validation & Upload**:
  - Validate and upload to App Store Connect / TestFlight using `xcrun altool --validate-app` / `--upload-app` (or `xcrun notarytool` / App Store Connect API key via `kinko exec`).

## 6. Open Decisions Before Implementation

1. **Bundle ID**: Reuse `com.tacogips.ai-usage-gauge` or use a distinct MAS bundle ID (e.g. `com.tacogips.ai-usage-gauge.mas`) so users can install both Homebrew and App Store builds side-by-side without LaunchServices/container collisions.
2. **App Store Connect listing**: Confirm public app name, privacy policy URL, and whether to distribute via TestFlight first before App Store submission.
