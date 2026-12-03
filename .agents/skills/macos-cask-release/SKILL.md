---
name: macos-cask-release
description: Use when building, signing, notarizing, validating, publishing, or tap-rendering macOS Homebrew Cask DMG releases for this Rust + Tauri v2 project, including Apple Developer ID signing, scripts/build-homebrew-cask-release.sh, scripts/render-homebrew-cask.sh, and release:homebrew-cask-local.
---

# macOS Cask Release

Use this skill for Cask releases installed with:

```bash
brew tap tacogips/tap
brew install --cask ai-usage-gauge
```

Use `.agents/skills/homebrew-release/SKILL.md` for Homebrew Formula tarballs (note: Formula macOS binaries must also be signed with Developer ID + hardened runtime and notarized when Apple credentials are available, otherwise macOS Gatekeeper flags them on other Macs).

## Credential Policy

- Keep Apple certificate material local.
- Never print, paste, commit, or summarize Apple passwords, app-specific
  passwords, private keys, `.p12` contents, or password-manager secret values.
- It is safe to mention secret key names such as `APPLE_SIGNING_IDENTITY`,
  `APPLE_ID`, `APPLE_PASSWORD`, and `APPLE_TEAM_ID`.
- Prefer `kinko exec --env ...` for commands that need secrets.

Required environment variables for real builds:

- `APPLE_SIGNING_IDENTITY`
- `APPLE_ID`
- `APPLE_PASSWORD`
- `APPLE_TEAM_ID`

## Local Workflow

Check version alignment:

```bash
version="$(tr -d '[:space:]' < VERSION)"
cargo run -p ai-usage-cli -- --version | tail -n 1 | grep -Fq "$version"
```

Check the release plan:

```bash
mise run build:homebrew-cask -- --dry-run darwin-arm64 darwin-x64
```

Build signed, notarized, and stapled DMGs (notarizes and staples `AIUsageGauge.app` first, then signs, notarizes, and staples each `.dmg`):

```bash
kinko exec --env APPLE_SIGNING_IDENTITY,APPLE_ID,APPLE_PASSWORD,APPLE_TEAM_ID -- \
  mise run build:homebrew-cask -- darwin-arm64 darwin-x64
```

Expected outputs:

```text
dist/homebrew-cask/ai-usage-gauge-<version>-darwin-arm64.dmg
dist/homebrew-cask/ai-usage-gauge-<version>-darwin-x64.dmg
```

Validate both the outer DMG and the inner `AIUsageGauge.app` bundle:

```bash
version="$(tr -d '[:space:]' < VERSION)"
for arch in darwin-arm64 darwin-x64; do
  dmg="dist/homebrew-cask/ai-usage-gauge-${version}-${arch}.dmg"
  /Applications/Xcode.app/Contents/Developer/usr/bin/stapler validate "$dmg"
  spctl --assess --type open --context context:primary-signature --verbose=4 "$dmg"
  mnt="$(mktemp -d)"
  hdiutil attach -nobrowse -readonly -mountpoint "$mnt" "$dmg" >/dev/null
  /Applications/Xcode.app/Contents/Developer/usr/bin/stapler validate "$mnt/AIUsageGauge.app"
  spctl --assess --type execute --verbose=4 "$mnt/AIUsageGauge.app"
  syspolicy_check distribution "$mnt/AIUsageGauge.app"
  hdiutil detach -quiet "$mnt"
  rmdir "$mnt"
done
```

## Inner App Stapling Requirement and Gatekeeper Recovery

- **Always notarize and staple `.app` bundles before packaging into a `.dmg`**. Homebrew Cask copies `AIUsageGauge.app` out of the DMG and discards the DMG; if the `.app` itself lacks a stapled ticket, macOS Gatekeeper can reject it as `Unnotarized Developer ID` on other Macs.
- **Cached rejection recovery (`syspolicyd`)**: If another Mac previously attempted to launch an unstapled/unnotarized version and cached a Gatekeeper rejection on that bundle, upgrading in place can reuse the cached verdict. Replacing `/Applications/AIUsageGauge.app` with a fresh copy from the notarized `.dmg` (or `brew uninstall --cask` followed by a fresh install) clears the cached rejection.

## Tagged Release

For a pushed `v<version>` tag:

```bash
kinko exec --env APPLE_SIGNING_IDENTITY,APPLE_ID,APPLE_PASSWORD,APPLE_TEAM_ID -- \
  mise run release:homebrew-cask-local -- v<version>
```

The wrapper checks the local and remote tag, verifies `VERSION`, uploads both
DMGs to `tacogips/ai-usage-gauge`, and renders
`../homebrew-tap/Casks/ai-usage-gauge.rb`.

After reviewing the rendered tap Cask:

```bash
cd ../homebrew-tap
git add Casks/ai-usage-gauge.rb Formula/ai-usage-gauge.rb
git diff --staged --stat
git commit -m "chore: release ai-usage-gauge <version>"
git push origin main
```

## Tap Verification

```bash
brew fetch --cask tacogips/tap/ai-usage-gauge
HOMEBREW_NO_GITHUB_API=1 brew audit --cask tacogips/tap/ai-usage-gauge
```

If `brew audit --online` fails with local GitHub credential errors, use
`HOMEBREW_NO_GITHUB_API=1` and report that online audit was blocked by local
credentials, not the Cask syntax.

## Tap API Metadata Gate

After pushing the tap Cask, require the tap's `update-api-metadata.yml`
workflow to succeed for that commit. Derive the GitHub tap repository from
`tacogips/tap`, wait for the matching workflow run, then
verify `api/cask/ai-usage-gauge.json` from GitHub
Raw. The JSON release is incomplete unless `.version` equals the release
version and `.ruby_source_checksum.sha256` equals the SHA-256 of the committed
Cask Ruby file.
