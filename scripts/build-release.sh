#!/usr/bin/env bash
# Build an unsigned (ad-hoc signed) Release DMG — no Apple Developer license needed.
#
# Output: build/TrackNotch-<version>.dmg + SHA-256 printed to stdout.
#
# Requirements:
#   - Xcode + command line tools
#   - create-dmg (auto-installed via Homebrew if missing)

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_DIR="$ROOT_DIR/TrackNotch"
PROJECT="$PROJECT_DIR/TrackNotch.xcodeproj"
SCHEME="TrackNotch"
CONFIG="Release"
BUILD_DIR="$ROOT_DIR/build"
ARCHIVE_PATH="$BUILD_DIR/TrackNotch.xcarchive"
EXPORT_DIR="$BUILD_DIR/export"
EXPORT_OPTIONS="$ROOT_DIR/scripts/ExportOptions.plist"

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PROJECT_DIR/TrackNotch/Resources/Info.plist" 2>/dev/null || echo "0.0.0")"
DMG_NAME="TrackNotch-${VERSION}.dmg"
DMG_PATH="$BUILD_DIR/$DMG_NAME"

echo "==> TrackNotch release build"
echo "    Version : $VERSION"
echo "    Project : $PROJECT"
echo

# Ensure create-dmg is available.
if ! command -v create-dmg >/dev/null 2>&1; then
    echo "==> Installing create-dmg via Homebrew..."
    brew install create-dmg
fi

# Clean prior build artifacts.
echo "==> Cleaning $BUILD_DIR"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

# Archive Release — ad-hoc signed, no team required.
echo "==> Archiving ($CONFIG)"
xcodebuild \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration "$CONFIG" \
    -archivePath "$ARCHIVE_PATH" \
    -destination "platform=macOS" \
    CODE_SIGN_IDENTITY="-" \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGNING_ALLOWED=NO \
    archive 2>&1 | grep -E "error:|warning:|BUILD SUCCEEDED|BUILD FAILED|^==" || true

# Export the .app from the archive.
echo "==> Exporting .app"
xcodebuild \
    -exportArchive \
    -archivePath "$ARCHIVE_PATH" \
    -exportOptionsPlist "$EXPORT_OPTIONS" \
    -exportPath "$EXPORT_DIR" \
    CODE_SIGN_IDENTITY="-" \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGNING_ALLOWED=NO \
    2>&1 | grep -E "error:|warning:|succeeded|failed|^==" || true

APP_PATH="$EXPORT_DIR/TrackNotch.app"

# Fallback: grab .app directly from archive if export step didn't produce it.
if [[ ! -d "$APP_PATH" ]]; then
    ARCHIVE_APP="$ARCHIVE_PATH/Products/Applications/TrackNotch.app"
    if [[ -d "$ARCHIVE_APP" ]]; then
        echo "==> Export step skipped — using .app directly from archive"
        mkdir -p "$EXPORT_DIR"
        cp -R "$ARCHIVE_APP" "$APP_PATH"
    else
        echo "!! Build failed — TrackNotch.app not found"
        exit 1
    fi
fi

echo "==> App built at $APP_PATH"

# Strip Gatekeeper quarantine from the app bundle so it opens cleanly.
xattr -cr "$APP_PATH" 2>/dev/null || true

# Build the DMG. --volicon gives the mounted disk the TrackNotch icon; unlike
# the file icon set below, it lives inside the image, so it survives download.
ICNS="$APP_PATH/Contents/Resources/AppIcon.icns"
VOLICON_ARGS=()
[[ -f "$ICNS" ]] && VOLICON_ARGS=(--volicon "$ICNS")

echo "==> Packaging DMG"
create-dmg \
    --volname "TrackNotch $VERSION" \
    ${VOLICON_ARGS[@]+"${VOLICON_ARGS[@]}"} \
    --window-pos 200 120 \
    --window-size 600 380 \
    --icon-size 96 \
    --icon "TrackNotch.app" 160 180 \
    --app-drop-link 440 180 \
    --no-internet-enable \
    "$DMG_PATH" \
    "$APP_PATH"

# create-dmg copies .VolumeIcon.icns in without the hidden flag, so Finder lists
# it in the install window. Reopen the image read-write, hide it, recompress.
if [[ ${#VOLICON_ARGS[@]} -gt 0 ]]; then
    echo "==> Hiding .VolumeIcon.icns"
    RW_DMG="$BUILD_DIR/rw.dmg"
    rm -f "$RW_DMG"
    hdiutil convert "$DMG_PATH" -format UDRW -o "$RW_DMG" -quiet
    MNT="$(hdiutil attach -nobrowse -noautoopen "$RW_DMG" | grep -o '/Volumes/.*$' | tail -1)"
    chflags hidden "$MNT/.VolumeIcon.icns"
    hdiutil detach -quiet "$MNT"
    rm -f "$DMG_PATH"
    hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG_PATH" -quiet
    rm -f "$RW_DMG"
fi

# Set the DMG file icon to the app icon so Finder shows it with the TrackNotch
# icon instead of the generic document icon. This is Finder metadata, so it only
# shows on this Mac: downloads from GitHub drop it.
if [[ -f "$ICNS" ]]; then
    echo "==> Setting DMG file icon"
    # JavaScript for Automation ships with macOS and bridges to AppKit, so this
    # works on any Mac. The previous python3 version needed PyObjC, which most
    # Python installs (Homebrew, pyenv) don't have.
    osascript -l JavaScript - "$ICNS" "$DMG_PATH" <<'JSEOF'
ObjC.import("AppKit");
function run(argv) {
  const img = $.NSImage.alloc.initWithContentsOfFile(argv[0]);
  if (img.isNil()) { throw new Error("cannot read icon " + argv[0]); }
  if (!$.NSWorkspace.sharedWorkspace.setIconForFileOptions(img, argv[1], 0)) {
    throw new Error("setIcon failed for " + argv[1]);
  }
}
JSEOF
fi

echo
echo "==> Build complete"
echo "    DMG    : $DMG_PATH"
echo "    Size   : $(du -h "$DMG_PATH" | cut -f1)"
echo "    SHA256 : $(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
