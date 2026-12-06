#!/usr/bin/env bash
# Builds the native macOS SwiftUI app (InsurancePolicyExtractor.app) and DMG.
#
# Usage:
#   ./macos/build.sh [--universal] [--skip-dmg] [--version 1.0.0]
#
# Requirements:
#   macOS 13+ with Xcode Command Line Tools (swift, codesign, hdiutil)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

VERSION="1.0.0"
BUILD_UNIVERSAL=false
SKIP_DMG=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      VERSION="$2"
      shift 2
      ;;
    --universal)
      BUILD_UNIVERSAL=true
      shift
      ;;
    --skip-dmg)
      SKIP_DMG=true
      shift
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

echo "=== Building Insurance Policy Extractor (macOS Native SwiftUI) ==="
echo "Version: $VERSION"

cd "$SCRIPT_DIR"

# 1. Run Tests
echo "--- Running test suite ---"
swift test

# 2. Compile Release Binary
echo "--- Compiling release executable ---"
if [ "$BUILD_UNIVERSAL" = true ]; then
  echo "Building universal binary (arm64 + x86_64)..."
  swift build -c release --arch arm64 --arch x86_64
  BIN_PATH="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/InsurancePolicyExtractor"
else
  swift build -c release
  BIN_PATH="$(swift build -c release --show-bin-path)/InsurancePolicyExtractor"
fi

if [ ! -f "$BIN_PATH" ]; then
  echo "Error: Binary not found at $BIN_PATH" >&2
  exit 1
fi

# 3. Create .app Bundle Layout
APP_NAME="InsurancePolicyExtractor.app"
APP_DIR="$SCRIPT_DIR/dist/$APP_NAME"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$SCRIPT_DIR/dist"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

echo "--- Assembling $APP_NAME ---"
# Copy executable
cp "$BIN_PATH" "$MACOS_DIR/InsurancePolicyExtractor"
chmod +x "$MACOS_DIR/InsurancePolicyExtractor"

# Copy Info.plist and update version
sed -e "s/<string>1.0.0<\/string>/<string>$VERSION<\/string>/g" "$SCRIPT_DIR/Info.plist" > "$CONTENTS_DIR/Info.plist"

# Copy App Icon
if [ -f "$ROOT_DIR/assets/icon.icns" ]; then
  cp "$ROOT_DIR/assets/icon.icns" "$RESOURCES_DIR/icon.icns"
fi

# Copy SPM resource bundle if present
BIN_DIR="$(dirname "$BIN_PATH")"
if [ -d "$BIN_DIR/InsurancePolicyExtractor_InsurancePolicyExtractor.bundle" ]; then
  cp -R "$BIN_DIR/InsurancePolicyExtractor_InsurancePolicyExtractor.bundle" "$RESOURCES_DIR/"
fi

# 4. Ad-hoc code sign bundle
echo "--- Code signing bundle (ad-hoc) ---"
codesign --force --deep --sign - "$APP_DIR"

echo "Built: $APP_DIR"

# 5. Build .dmg Installer
if [ "$SKIP_DMG" = false ]; then
  echo "--- Packaging .dmg installer ---"
  DMG_OUT="$SCRIPT_DIR/dist/InsurancePolicyExtractor-macos.dmg"
  STAGE="$(mktemp -d)"

  cp -R "$APP_DIR" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"

  rm -f "$DMG_OUT"
  hdiutil create -volname "Insurance Policy Extractor" \
    -srcfolder "$STAGE" \
    -ov -format UDZO "$DMG_OUT"

  rm -rf "$STAGE"
  echo "Wrote DMG: $DMG_OUT"
fi

echo "=== macOS Build Complete ==="
