#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="FilenMount"
BUILD_DIR="$SCRIPT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"

echo "Building $APP_NAME..."

# Clean
rm -rf "$BUILD_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

# Compile
echo "Compiling Swift source..."
swiftc "$SCRIPT_DIR/Sources/$APP_NAME.swift" \
    -o "$MACOS_DIR/$APP_NAME" \
    -framework AppKit \
    -target x86_64-apple-macosx12.0 \
    -O

# Copy Info.plist
cp "$SCRIPT_DIR/Info.plist" "$CONTENTS/Info.plist"

# Copy vector menubar icon
cp "$SCRIPT_DIR/icons/logo.pdf" "$RESOURCES_DIR/menubar-icon.pdf"

# Convert app icon PNG to .icns
echo "Converting app icon..."
ICONSET="$BUILD_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"
sips -z 16 16 "$SCRIPT_DIR/icons/icon.png" --out "$ICONSET/icon_16x16.png" >/dev/null
sips -z 32 32 "$SCRIPT_DIR/icons/icon.png" --out "$ICONSET/icon_16x16@2x.png" >/dev/null
sips -z 32 32 "$SCRIPT_DIR/icons/icon.png" --out "$ICONSET/icon_32x32.png" >/dev/null
sips -z 64 64 "$SCRIPT_DIR/icons/icon.png" --out "$ICONSET/icon_32x32@2x.png" >/dev/null
sips -z 128 128 "$SCRIPT_DIR/icons/icon.png" --out "$ICONSET/icon_128x128.png" >/dev/null
sips -z 256 256 "$SCRIPT_DIR/icons/icon.png" --out "$ICONSET/icon_128x128@2x.png" >/dev/null
sips -z 256 256 "$SCRIPT_DIR/icons/icon.png" --out "$ICONSET/icon_256x256.png" >/dev/null
sips -z 512 512 "$SCRIPT_DIR/icons/icon.png" --out "$ICONSET/icon_256x256@2x.png" >/dev/null
sips -z 512 512 "$SCRIPT_DIR/icons/icon.png" --out "$ICONSET/icon_512x512.png" >/dev/null
sips -z 1024 1024 "$SCRIPT_DIR/icons/icon.png" --out "$ICONSET/icon_512x512@2x.png" >/dev/null
iconutil -c icns "$ICONSET" -o "$RESOURCES_DIR/AppIcon.icns"
rm -rf "$ICONSET"

# Make executable
chmod +x "$MACOS_DIR/$APP_NAME"

echo ""
echo "Build complete: $APP_BUNDLE"
echo ""
echo "To run:"
echo "  open \"$APP_BUNDLE\""
echo ""
echo "To install:"
echo "  cp -R \"$APP_BUNDLE\" /Applications/"
echo "  open /Applications/$APP_NAME.app"
