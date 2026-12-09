#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKIP_XCODE=0

for arg in "$@"; do
    case "$arg" in
        --skip-xcode)
            SKIP_XCODE=1
            ;;
        -h|--help)
            echo "Usage: $0 [--skip-xcode]"
            echo "  Runs SwiftPM swift-testing unit tests, decoder tests, and (unless --skip-xcode) xcodebuild test."
            exit 0
            ;;
        *)
            echo "Unknown argument: $arg" >&2
            exit 2
            ;;
    esac
done

echo "==> Running MacBRAWCore unit tests (swift-testing)"
SWIFT_TEST_ARGS=()
CLT_TESTING_PLUGINS="/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
if [[ -d "$CLT_TESTING_PLUGINS" ]]; then
    SWIFT_TEST_ARGS+=(-Xswiftc -plugin-path -Xswiftc "$CLT_TESTING_PLUGINS")
fi
(cd "$ROOT_DIR" && swift test "${SWIFT_TEST_ARGS[@]}")

if [[ -f "$ROOT_DIR/decoder/Makefile" ]]; then
    echo "==> Running decoder tests (argparse ASan+UBSan, SDK syntax, C API)"
    make -C "$ROOT_DIR/decoder" test
else
    echo "==> Running decoder argparse tests (ASan+UBSan)"
    "$ROOT_DIR/decoder/tests/argparse-test.sh"
fi

if [[ "$SKIP_XCODE" -eq 1 ]]; then
    echo "==> Skipping xcodebuild test (--skip-xcode)"
    exit 0
fi

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
rc=0
xcodebuild -checkFirstLaunchStatus < /dev/null >/dev/null 2>&1 || rc=$?
if [[ "$rc" -ne 0 ]]; then
    echo "ERROR: Xcode first-launch/license check failed (exit $rc)." >&2
    echo "Run 'sudo xcodebuild -license accept' or pass --skip-xcode to run non-Xcode tests only." >&2
    exit "$rc"
fi

echo "==> Running xcodebuild test (MacBRAWPreview)"
xcodebuild test \
    -project "$ROOT_DIR/MacBRAWPreview.xcodeproj" \
    -scheme MacBRAWPreview \
    -destination 'platform=macOS' \
    -derivedDataPath "$ROOT_DIR/build/DerivedData" \
    CODE_SIGN_IDENTITY=-
