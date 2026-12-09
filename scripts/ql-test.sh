#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEFAULT_CLIP="/Applications/Blackmagic RAW/Blackmagic RAW Speed Test.app/Contents/Resources/profile.braw"
APP_BUNDLE="$ROOT_DIR/build/DerivedData/Build/Products/Debug/BRAW Preview.app"
CLIP_PATH="$DEFAULT_CLIP"
THUMBNAIL_ONLY=0
TIMEOUT_SECS="${QL_TIMEOUT_SECS:-30}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app)
            shift
            [[ $# -gt 0 ]] || { echo "Missing value for --app" >&2; exit 2; }
            APP_BUNDLE="$1"
            ;;
        --thumbnail-only)
            THUMBNAIL_ONLY=1
            ;;
        --timeout)
            shift
            [[ $# -gt 0 ]] || { echo "Missing value for --timeout" >&2; exit 2; }
            TIMEOUT_SECS="$1"
            ;;
        -h|--help)
            echo "Usage: $0 [--app '/path/to/BRAW Preview.app'] [--thumbnail-only] [--timeout 30] [/path/to/clip.braw]"
            exit 0
            ;;
        *)
            CLIP_PATH="$1"
            ;;
    esac
    shift
done

if [[ -z "$CLIP_PATH" ]]; then
    echo "ERROR: Empty BRAW clip path." >&2
    exit 1
fi
if [[ ! -r "$CLIP_PATH" ]]; then
    echo "NOTE: Current shell lacks direct read access to '$CLIP_PATH' (likely TCC-protected); Quick Look will pass FileHandle to BRAWD." >&2
fi

PREVIEW_APPEX="$APP_BUNDLE/Contents/PlugIns/BRAWPreviewExtension.appex"
THUMB_APPEX="$APP_BUNDLE/Contents/PlugIns/BRAWThumbnailExtension.appex"

if [[ ! -d "$PREVIEW_APPEX" || ! -d "$THUMB_APPEX" ]]; then
    echo "ERROR: Built Quick Look extensions not found under: $APP_BUNDLE" >&2
    echo "Run ./scripts/build.sh first." >&2
    exit 1
fi

echo "==> Ensuring BRAWD user LaunchAgent (Mach service for sandboxed .appex)"
"$ROOT_DIR/scripts/brawd-agent.sh" install --app "$APP_BUNDLE"

echo "==> Registering Quick Look extensions with pluginkit"
pluginkit -a "$PREVIEW_APPEX"
pluginkit -a "$THUMB_APPEX"
pluginkit -e use -i "com.lulamov.BRAWPreview.PreviewExtension" || true
pluginkit -e use -i "com.lulamov.BRAWPreview.ThumbnailExtension" || true
pluginkit -m -v -i "com.lulamov.BRAWPreview.PreviewExtension"
pluginkit -m -v -i "com.lulamov.BRAWPreview.ThumbnailExtension"

echo "==> Resetting Quick Look server and cache"
qlmanage -r
qlmanage -r cache

OUT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mac-braw-ql-test.XXXXXX")"
trap 'rm -rf "$OUT_DIR"' EXIT

echo "==> Testing Quick Look thumbnail generation (512 px via ThumbnailsAgent, timeout ${TIMEOUT_SECS}s)"
rc=0
timeout "$TIMEOUT_SECS" qlmanage -t -x -s 512 -o "$OUT_DIR" "$CLIP_PATH" || rc=$?
if [[ "$rc" -eq 124 ]]; then
    echo "ERROR: qlmanage -t TIMED OUT after ${TIMEOUT_SECS}s" >&2
    exit 124
elif [[ "$rc" -ne 0 ]]; then
    echo "ERROR: qlmanage -t exited with code $rc" >&2
    exit "$rc"
fi
ls -la "$OUT_DIR"
for f in "$OUT_DIR"/*; do
    [[ -f "$f" ]] && file "$f"
done

if [[ "$THUMBNAIL_ONLY" -eq 0 ]]; then
    echo "==> Launching Quick Look preview (timeout ${TIMEOUT_SECS}s; close window early or wait)"
    p_rc=0
    timeout "$TIMEOUT_SECS" qlmanage -p "$CLIP_PATH" || p_rc=$?
    if [[ "$p_rc" -eq 124 ]]; then
        echo "qlmanage -p ran for ${TIMEOUT_SECS}s and closed cleanly on timeout."
    elif [[ "$p_rc" -ne 0 ]]; then
        echo "ERROR: qlmanage -p exited with code $p_rc" >&2
        exit "$p_rc"
    fi
fi
