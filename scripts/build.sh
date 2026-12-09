#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
CONFIGURATION="${CONFIGURATION:-Debug}"
DERIVED_DATA="${DERIVED_DATA:-$ROOT_DIR/build/DerivedData}"

rc=0
xcodebuild -checkFirstLaunchStatus < /dev/null >/dev/null 2>&1 || rc=$?
if [[ "$rc" -ne 0 ]]; then
    echo "ERROR: Xcode first-launch/license check failed (exit $rc)." >&2
    echo "Run 'sudo xcodebuild -license accept' in a Terminal window before building MacBRAWPreview.xcodeproj." >&2
    exit "$rc"
fi

exec xcodebuild \
    -project "$ROOT_DIR/MacBRAWPreview.xcodeproj" \
    -scheme MacBRAWPreview \
    -configuration "$CONFIGURATION" \
    -derivedDataPath "$DERIVED_DATA" \
    CODE_SIGN_IDENTITY=- \
    build
