#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${BETA_VERSION:-0.1.0-beta}"
OUT_DIR="$ROOT_DIR/dist"
DMG_NAME="BRAW-Preview-${VERSION}.dmg"
DMG_PATH="$OUT_DIR/$DMG_NAME"
REL_APP="$ROOT_DIR/build/DerivedData/Build/Products/Release/BRAW Preview.app"
README_SRC="$ROOT_DIR/docs/BETA-README.txt"

echo "==> Building universal Release bundle (x86_64 + arm64)"
CONFIGURATION=Release "$ROOT_DIR/scripts/build.sh"

if [[ ! -d "$REL_APP" ]]; then
    echo "ERROR: Release app not found at $REL_APP" >&2
    exit 1
fi
if [[ ! -f "$README_SRC" ]]; then
    echo "ERROR: Beta README not found at $README_SRC" >&2
    exit 1
fi

echo "==> Verifying universal architectures & code signature"
lipo -archs "$REL_APP/Contents/MacOS/BRAW Preview"
codesign --verify --deep --strict "$REL_APP"

STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/braw-preview-dmg.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT

cp -R "$REL_APP" "$STAGING_DIR/BRAW Preview.app"
ln -s /Applications "$STAGING_DIR/Applications"
cp "$README_SRC" "$STAGING_DIR/README - Install & Setup (EN-PT).txt"

mkdir -p "$OUT_DIR"
rm -f "$DMG_PATH"

echo "==> Creating compressed disk image: $DMG_PATH"
hdiutil create \
    -volname "BRAW Preview Beta" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

echo "==> Verifying DMG integrity"
hdiutil verify "$DMG_PATH"
shasum -a 256 "$DMG_PATH"
ls -lh "$DMG_PATH"
