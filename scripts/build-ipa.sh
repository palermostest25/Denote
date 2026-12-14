#!/usr/bin/env bash
# Builds an UNSIGNED Denote.ipa for sideloading via Feather (which re-signs it with your certificate).
# Usage: scripts/build-ipa.sh [build-number]
# Env:   DENOTE_GIT_COMMIT (defaults to git HEAD), MARKETING_VERSION (optional override)
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"
BUILD_NUMBER="${1:-${BUILD_NUMBER:-1}}"
COMMIT="${DENOTE_GIT_COMMIT:-$(git rev-parse HEAD 2>/dev/null || echo local)}"
BUNDLE_ID="dev.denby.denote"
BUILD_DIR="$ROOT/build"
DIST_DIR="$ROOT/dist"
ARCHIVE="$BUILD_DIR/Denote.xcarchive"
STAGING="$BUILD_DIR/ipa"

log() { printf '\n==> %s\n' "$*"; }
fail() { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

log "Cleaning previous output"
rm -rf "$ARCHIVE" "$STAGING" "$DIST_DIR"
mkdir -p "$STAGING/Payload" "$DIST_DIR"

if [[ ! -d Denote.xcodeproj ]] || [[ project.yml -nt Denote.xcodeproj/project.pbxproj ]]; then
  command -v xcodegen >/dev/null || fail "xcodegen not found (see README: Building)"
  log "Generating Xcode project"
  xcodegen generate --spec project.yml
fi

EXTRA_SETTINGS=()
if [[ -n "${MARKETING_VERSION:-}" ]]; then
  EXTRA_SETTINGS+=("MARKETING_VERSION=$MARKETING_VERSION")
fi

log "Archiving (Release, generic iOS device, signing disabled) build=$BUILD_NUMBER commit=${COMMIT:0:12}"
xcodebuild archive \
  -project Denote.xcodeproj -scheme Denote -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  -derivedDataPath "$BUILD_DIR/DerivedData" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" DENOTE_GIT_COMMIT="$COMMIT" \
  "${EXTRA_SETTINGS[@]+"${EXTRA_SETTINGS[@]}"}" > "$BUILD_DIR/archive.log" 2>&1 || {
    grep -E 'error:|\*\* ARCHIVE' "$BUILD_DIR/archive.log" | head -80 >&2 || true
    fail "xcodebuild archive failed; see build/archive.log"
  }
grep -E '\*\* ARCHIVE' "$BUILD_DIR/archive.log" || true

APP="$ARCHIVE/Products/Applications/Denote.app"
[[ -d "$APP" ]] || fail "Archive did not produce Denote.app"

log "Packaging IPA"
cp -R "$APP" "$STAGING/Payload/"
# Remove any signing artefacts that could leak or confuse re-signing.
find "$STAGING/Payload" -name 'embedded.mobileprovision' -delete
find "$STAGING/Payload" -name '_CodeSignature' -type d -prune -exec rm -rf {} +
(cd "$STAGING" && /usr/bin/zip -qry "$DIST_DIR/Denote.ipa" Payload)

log "Verifying IPA"
/usr/bin/unzip -tq "$DIST_DIR/Denote.ipa" >/dev/null || fail "zip integrity check failed"
CHECK="$BUILD_DIR/verify"
rm -rf "$CHECK" && mkdir -p "$CHECK"
/usr/bin/unzip -q "$DIST_DIR/Denote.ipa" -d "$CHECK"
VAPP="$CHECK/Payload/Denote.app"
PLIST="$VAPP/Info.plist"
[[ -f "$PLIST" ]] || fail "Payload/Denote.app/Info.plist missing"

plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null; }
[[ "$(plist CFBundleIdentifier)" == "$BUNDLE_ID" ]] || fail "bundle id is $(plist CFBundleIdentifier), expected $BUNDLE_ID"
[[ "$(plist CFBundleVersion)" == "$BUILD_NUMBER" ]] || fail "CFBundleVersion is $(plist CFBundleVersion), expected $BUILD_NUMBER"
VERSION="$(plist CFBundleShortVersionString)"
[[ -n "$VERSION" ]] || fail "missing CFBundleShortVersionString"
[[ -n "$(plist NSMicrophoneUsageDescription)" ]] || fail "missing NSMicrophoneUsageDescription"
plist UIBackgroundModes | grep -q audio || fail "UIBackgroundModes does not include audio"
[[ "$(plist DenoteGitCommit)" == "$COMMIT" ]] || fail "commit not embedded"
plist CFBundleIcons >/dev/null || fail "app icon not declared (CFBundleIcons)"
[[ -f "$VAPP/Assets.car" ]] || fail "Assets.car (compiled icon/assets) missing"
[[ "$(plist DTPlatformName)" == "iphoneos" ]] || fail "DTPlatformName is $(plist DTPlatformName) — not a device build"

[[ "$(plist NSSupportsLiveActivities)" == "true" ]] || fail "NSSupportsLiveActivities missing"
plist CFBundleURLTypes:0:CFBundleURLSchemes:0 | grep -qx denote || fail "denote:// URL scheme missing"

APPEX="$VAPP/PlugIns/DenoteWidgets.appex"
[[ -d "$APPEX" ]] || fail "DenoteWidgets.appex (Live Activity / widgets) missing"
xplist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APPEX/Info.plist" 2>/dev/null; }
[[ "$(xplist CFBundleIdentifier)" == "$BUNDLE_ID.widgets" ]] || fail "extension bundle id is $(xplist CFBundleIdentifier)"
[[ "$(xplist CFBundleVersion)" == "$BUILD_NUMBER" ]] || fail "extension build number mismatch"
[[ "$(xplist CFBundleShortVersionString)" == "$VERSION" ]] || fail "extension version mismatch"
[[ "$(xplist NSExtension:NSExtensionPointIdentifier)" == "com.apple.widgetkit-extension" ]] || fail "extension point is not WidgetKit"
lipo -archs "$APPEX/$(xplist CFBundleExecutable)" | grep -qw arm64 || fail "extension is not arm64"

EXE="$VAPP/$(plist CFBundleExecutable)"
file "$EXE" | tee "$BUILD_DIR/file.txt"
lipo -archs "$EXE" | grep -qw arm64 || fail "executable is not arm64"
if xcrun vtool -show-build "$EXE" 2>/dev/null | grep -qi 'IOSSIMULATOR'; then fail "simulator binary detected"; fi
if find "$VAPP" -name 'embedded.mobileprovision' | grep -q .; then fail "provisioning profile found in IPA"; fi
if find "$VAPP" -iname '*.p12' -o -iname '*.mobileprovision' -o -iname '*.cer' | grep -q .; then fail "signing material found in IPA"; fi
# Every embedded binary must be device (not simulator).
while IFS= read -r -d '' bin; do
  if xcrun vtool -show-build "$bin" 2>/dev/null | grep -qi 'IOSSIMULATOR'; then fail "simulator slice in $bin"; fi
done < <(find "$VAPP" -type f -perm -111 -print0)

( cd "$DIST_DIR" && /usr/bin/shasum -a 256 Denote.ipa > Denote.ipa.sha256 )
SIZE=$(stat -f%z "$DIST_DIR/Denote.ipa")
log "OK: Denote $VERSION ($BUILD_NUMBER) commit ${COMMIT:0:12}, $SIZE bytes"
cat "$DIST_DIR/Denote.ipa.sha256"
{
  echo "version=$VERSION"
  echo "build=$BUILD_NUMBER"
  echo "commit=$COMMIT"
  echo "sha256=$(cut -d' ' -f1 "$DIST_DIR/Denote.ipa.sha256")"
  echo "size=$SIZE"
} > "$DIST_DIR/build-info.txt"
