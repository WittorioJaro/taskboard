#!/bin/zsh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="taskboard"
BUNDLE_IDENTIFIER="com.wiktorjarochiewicz.taskboard.macos"
BUILD_DIR="$ROOT_DIR/.build"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ICON_SOURCE="$ROOT_DIR/Assets/taskboard-logo.png"
ICONSET_DIR="$DIST_DIR/taskboard.iconset"
ICNS_PATH="$RESOURCES_DIR/taskboard.icns"
RENDERED_ICON_SOURCE="$DIST_DIR/taskboard-icon.png"

cd "$ROOT_DIR"

# Command Line Tools ship macOS 27+ SDKs without the SwiftUI macro plugins
# (`@State` is a macro there), so fall back to the newest macOS 26 SDK.
CLT_SDKS="/Library/Developer/CommandLineTools/SDKs"
if [[ -z "${SDKROOT:-}" && "$(xcode-select -p)" == /Library/Developer/CommandLineTools* ]]; then
    FALLBACK_SDK="$(ls -d "$CLT_SDKS"/MacOSX26.*.sdk 2>/dev/null | sort -V | tail -1 || true)"
    [[ -n "$FALLBACK_SDK" ]] && export SDKROOT="$FALLBACK_SDK"
fi

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

mkdir -p "$MACOS_DIR"
mkdir -p "$RESOURCES_DIR"

cp "$BIN_DIR/$APP_NAME" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

if [[ -f "$ICON_SOURCE" ]]; then
    rm -rf "$ICONSET_DIR"
    mkdir -p "$ICONSET_DIR"

    swift "$ROOT_DIR/scripts/render-app-icon.swift" "$ICON_SOURCE" "$RENDERED_ICON_SOURCE"

    sips -z 16 16 "$RENDERED_ICON_SOURCE" --out "$ICONSET_DIR/icon_16x16.png" >/dev/null
    sips -z 32 32 "$RENDERED_ICON_SOURCE" --out "$ICONSET_DIR/icon_16x16@2x.png" >/dev/null
    sips -z 32 32 "$RENDERED_ICON_SOURCE" --out "$ICONSET_DIR/icon_32x32.png" >/dev/null
    sips -z 64 64 "$RENDERED_ICON_SOURCE" --out "$ICONSET_DIR/icon_32x32@2x.png" >/dev/null
    sips -z 128 128 "$RENDERED_ICON_SOURCE" --out "$ICONSET_DIR/icon_128x128.png" >/dev/null
    sips -z 256 256 "$RENDERED_ICON_SOURCE" --out "$ICONSET_DIR/icon_128x128@2x.png" >/dev/null
    sips -z 256 256 "$RENDERED_ICON_SOURCE" --out "$ICONSET_DIR/icon_256x256.png" >/dev/null
    sips -z 512 512 "$RENDERED_ICON_SOURCE" --out "$ICONSET_DIR/icon_256x256@2x.png" >/dev/null
    sips -z 512 512 "$RENDERED_ICON_SOURCE" --out "$ICONSET_DIR/icon_512x512.png" >/dev/null
    sips -z 1024 1024 "$RENDERED_ICON_SOURCE" --out "$ICONSET_DIR/icon_512x512@2x.png" >/dev/null

    iconutil -c icns "$ICONSET_DIR" -o "$ICNS_PATH"
fi

cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>taskboard</string>
    <key>CFBundleIdentifier</key>
    <string>com.wiktorjarochiewicz.taskboard.macos</string>
    <key>CFBundleIconFile</key>
    <string>taskboard</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>taskboard</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST
VERSION="$(<"$ROOT_DIR/VERSION")"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$CONTENTS_DIR/Info.plist"
plutil -replace CFBundleVersion -string "$VERSION" "$CONTENTS_DIR/Info.plist"

# Ships with the app so an agent on this Mac always has the matching version.
cp "$ROOT_DIR/scripts/taskboard-cli" "$RESOURCES_DIR/taskboard-cli"

if [[ -n "${TASKBOARD_SIGNING_IDENTITY:-}" ]]; then
    codesign \
        --force \
        --options runtime \
        --sign "$TASKBOARD_SIGNING_IDENTITY" \
        --identifier "$BUNDLE_IDENTIFIER" \
        --entitlements "$ROOT_DIR/macOS/taskboard.entitlements" \
        "$APP_DIR"
else
    # Keep a stable designated requirement across ad-hoc development builds.
    # Without it, macOS uses the changing binary hash as the requirement and
    # blocks each replacement build from reading its existing keychain session.
    codesign \
        --force \
        --sign - \
        --identifier "$BUNDLE_IDENTIFIER" \
        --requirements "=designated => identifier \"$BUNDLE_IDENTIFIER\"" \
        "$APP_DIR"
fi

echo "Built app bundle at: $APP_DIR"
