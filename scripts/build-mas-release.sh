#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

VERSION="$(tr -d '[:space:]' < VERSION)"
BUILD_NUMBER="${MAS_BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
BUNDLE_ID="${MAS_BUNDLE_ID:-com.tacogips.ai-usage-gauge.mas}"
APP_SIGN_ID="${APPLE_DISTRIBUTION_IDENTITY:-Apple Distribution: Yusuke Kawada (8PKFF2ML23)}"
PKG_SIGN_ID="${MAC_INSTALLER_IDENTITY:-3rd Party Mac Developer Installer: Yusuke Kawada (8PKFF2ML23)}"
PROVISION_PROFILE="${MAS_PROVISIONING_PROFILE:-}"

DRY_RUN=0
if [[ "${1:-}" == "--dry-run" ]]; then
  DRY_RUN=1
fi

OUT_DIR="$ROOT_DIR/dist/mas"
APP_BUNDLE="$OUT_DIR/AIUsageGauge.app"
PKG_PATH="$OUT_DIR/AIUsageGauge-${VERSION}.pkg"

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "Mac App Store build plan:"
  echo "  version:            $VERSION ($BUILD_NUMBER)"
  echo "  bundle id:          $BUNDLE_ID"
  echo "  app sign identity:  $APP_SIGN_ID"
  echo "  pkg sign identity:  $PKG_SIGN_ID"
  echo "  provisioning:       ${PROVISION_PROFILE:-<unset: set MAS_PROVISIONING_PROFILE>}"
  echo "  output pkg:         $PKG_PATH"
  exit 0
fi

if [[ -z "$PROVISION_PROFILE" || ! -f "$PROVISION_PROFILE" ]]; then
  echo "error: MAS_PROVISIONING_PROFILE must point to a downloaded Mac App Store .provisionprofile file" >&2
  exit 1
fi

rm -rf "$OUT_DIR"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Helpers" "$APP_BUNDLE/Contents/Resources"

echo "Building universal macOS MAS binaries (--features mas)..."
cargo build --locked --release --features mas -p ai-usage-gauge-app --target aarch64-apple-darwin
cargo build --locked --release --features mas -p ai-usage-gauge-app --target x86_64-apple-darwin

TARGET_DIR="$(cargo metadata --no-deps --format-version 1 | python3 -c 'import json,sys; print(json.load(sys.stdin)["target_directory"])')"

lipo -create \
  "$TARGET_DIR/aarch64-apple-darwin/release/ai-usage-gauge-app" \
  "$TARGET_DIR/x86_64-apple-darwin/release/ai-usage-gauge-app" \
  -output "$APP_BUNDLE/Contents/MacOS/ai-usage-gauge-app"

lipo -create \
  "$TARGET_DIR/aarch64-apple-darwin/release/ai-usage-gauge-ui" \
  "$TARGET_DIR/x86_64-apple-darwin/release/ai-usage-gauge-ui" \
  -output "$APP_BUNDLE/Contents/Helpers/ai-usage-gauge-ui"

chmod 755 "$APP_BUNDLE/Contents/MacOS/ai-usage-gauge-app" "$APP_BUNDLE/Contents/Helpers/ai-usage-gauge-ui"

cp Resources/mas/Info.plist "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP_BUNDLE/Contents/Info.plist"

cp Resources/AppIcon.icns "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp "$PROVISION_PROFILE" "$APP_BUNDLE/Contents/embedded.provisionprofile"

echo "Signing helper and app bundle with $APP_SIGN_ID..."
codesign --force --options runtime --timestamp \
  --entitlements Resources/mas/AIUsageGaugeUI.entitlements \
  --sign "$APP_SIGN_ID" \
  "$APP_BUNDLE/Contents/Helpers/ai-usage-gauge-ui"

codesign --force --options runtime --timestamp \
  --entitlements Resources/mas/AIUsageGauge.entitlements \
  --sign "$APP_SIGN_ID" \
  "$APP_BUNDLE"

codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

echo "Packaging installer with $PKG_SIGN_ID..."
productbuild \
  --component "$APP_BUNDLE" /Applications \
  --sign "$PKG_SIGN_ID" \
  "$PKG_PATH"

pkgutil --check-signature "$PKG_PATH"
echo "Built Mac App Store package: $PKG_PATH"
echo "Upload to App Store Connect / TestFlight with Transporter or:"
echo "  xcrun altool --upload-package \"$PKG_PATH\" --type macos --apiKey <KEY_ID> --apiIssuer <ISSUER_ID>"
