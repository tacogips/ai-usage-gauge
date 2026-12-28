#!/usr/bin/env bash
set -euo pipefail

# Build, Developer ID sign, notarize, staple, and package Odin macOS DMG
# archives for Homebrew Cask (`AIUsageGauge.app`).
#
# Usage:
#   kinko exec --env APPLE_SIGNING_IDENTITY,APPLE_ID,APPLE_PASSWORD,APPLE_TEAM_ID -- \
#     scripts/build_homebrew_cask_release.sh [darwin-arm64] [darwin-x64]

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
artifact_name="ai-usage-gauge"
version="$(tr -d '[:space:]' < "$repo_root/VERSION")"
minimum_macos_version="26.0"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  printf 'error: invalid VERSION: %s\n' "$version" >&2
  exit 1
fi

notarytool="${NOTARYTOOL:-/Applications/Xcode.app/Contents/Developer/usr/bin/notarytool}"
stapler="${STAPLER:-/Applications/Xcode.app/Contents/Developer/usr/bin/stapler}"

for key in APPLE_SIGNING_IDENTITY APPLE_ID APPLE_PASSWORD APPLE_TEAM_ID; do
  if [[ -z "${!key:-}" ]]; then
    printf 'error: missing required env var: %s\n' "$key" >&2
    exit 1
  fi
done
test -x "$notarytool"
test -x "$stapler"

out_root="${RELEASE_OUT_DIR:-$repo_root/.raven/release-v$version}"
mkdir -p "$out_root"

odin_target_for() {
  case "$1" in
    darwin-arm64) printf 'darwin_arm64' ;;
    darwin-x64)   printf 'darwin_amd64' ;;
    *) printf 'error: unsupported target: %s\n' "$1" >&2; exit 1 ;;
  esac
}

arch_grep_for() {
  case "$1" in
    darwin-arm64) printf 'arm64' ;;
    darwin-x64)   printf 'x86_64' ;;
  esac
}

write_info_plist() {
  local plist="$1" ver="$2"
  cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>AI Usage Gauge</string>
  <key>CFBundleExecutable</key><string>ai-usage-gauge-app</string>
  <key>CFBundleIdentifier</key><string>com.tacogips.ai-usage-gauge</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>AI Usage Gauge</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${ver}</string>
  <key>CFBundleVersion</key><string>${ver}</string>
  <key>LSMinimumSystemVersion</key><string>${minimum_macos_version}</string>
  <key>LSMultipleInstancesProhibited</key><true/>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSEnvironment</key>
  <dict>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
  </dict>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
EOF
  plutil -lint "$plist" >/dev/null
}

build_target() {
  local target="$1"
  local odin_target arch_pat work_dir staged_app bin_path app_zip dmg_path actual_minimum
  odin_target="$(odin_target_for "$target")"
  arch_pat="$(arch_grep_for "$target")"
  work_dir="$out_root/work/$artifact_name-$version-$target"
  staged_app="$work_dir/AIUsageGauge.app"
  bin_path="$staged_app/Contents/MacOS/ai-usage-gauge-app"
  app_zip="$out_root/$artifact_name-$version-$target-app.zip"
  dmg_path="$out_root/$artifact_name-$version-$target.dmg"

  rm -rf "$work_dir" "$app_zip" "$dmg_path" "$dmg_path.sha256"
  mkdir -p "$staged_app/Contents/MacOS" "$staged_app/Contents/Resources"

  printf '==> [%s] building Odin release binary (-target:%s -o:speed)\n' "$target" "$odin_target"
  (
    cd "$repo_root"
    odin build odin/gauge_app/app \
      -target:"$odin_target" \
      -minimum-os-version:"$minimum_macos_version" \
      -o:speed \
      -vet \
      -collection:gekko=vendor/gekko \
      -custom-attribute:raven_checked,raven_wrap \
      -out:"$bin_path"
  )
  chmod 0755 "$bin_path"
  strip -x "$bin_path"
  file "$bin_path" | grep -q "$arch_pat"
  actual_minimum="$(vtool -show-build "$bin_path" | awk '$1 == "minos" { print $2 }')"
  if [[ "$actual_minimum" != "$minimum_macos_version" ]]; then
    printf 'error: %s targets macOS %s; expected %s\n' "$bin_path" "$actual_minimum" "$minimum_macos_version" >&2
    exit 1
  fi
  if otool -L "$bin_path" | tail -n +2 | grep -qvE '^\s*(/System/Library/|/usr/lib/)'; then
    printf 'error: non-system dynamic library dependency in %s\n' "$bin_path" >&2
    otool -L "$bin_path" >&2
    exit 1
  fi

  cp "$repo_root/Resources/AppIcon.icns" "$staged_app/Contents/Resources/AppIcon.icns"
  write_info_plist "$staged_app/Contents/Info.plist" "$version"

  printf '==> [%s] signing AIUsageGauge.app\n' "$target"
  codesign --force --options runtime --timestamp --sign "$APPLE_SIGNING_IDENTITY" "$bin_path"
  codesign --force --options runtime --timestamp --sign "$APPLE_SIGNING_IDENTITY" "$staged_app"
  codesign --verify --deep --strict --verbose=2 "$staged_app"

  printf '==> [%s] notarizing & stapling AIUsageGauge.app\n' "$target"
  ditto -c -k --keepParent "$staged_app" "$app_zip"
  "$notarytool" submit "$app_zip" \
    --apple-id "$APPLE_ID" \
    --password "$APPLE_PASSWORD" \
    --team-id "$APPLE_TEAM_ID" \
    --wait
  rm -f "$app_zip"
  "$stapler" staple "$staged_app"
  "$stapler" validate "$staged_app"
  spctl --assess --type execute --verbose=4 "$staged_app"

  printf '==> [%s] building, signing, notarizing & stapling DMG\n' "$target"
  hdiutil create -quiet -fs HFS+ -format UDZO -volname "AI Usage Gauge" -srcfolder "$work_dir" "$dmg_path"
  codesign --force --timestamp --sign "$APPLE_SIGNING_IDENTITY" "$dmg_path"
  codesign --verify --strict --verbose=2 "$dmg_path"
  "$notarytool" submit "$dmg_path" \
    --apple-id "$APPLE_ID" \
    --password "$APPLE_PASSWORD" \
    --team-id "$APPLE_TEAM_ID" \
    --wait
  "$stapler" staple "$dmg_path"
  "$stapler" validate "$dmg_path"
  spctl --assess --type open --context context:primary-signature --verbose=4 "$dmg_path"
  shasum -a 256 "$dmg_path" > "$dmg_path.sha256"

  printf '==> [%s] DONE: %s\n' "$target" "$dmg_path"
  cat "$dmg_path.sha256"
}

targets=("$@")
if [[ "${#targets[@]}" -eq 0 ]]; then
  targets=(darwin-arm64 darwin-x64)
fi

for t in "${targets[@]}"; do
  build_target "$t"
done
