#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
CXX=${CXX:-c++}
TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

BIN="$TMPDIR/argparse_test"
SAN_FLAGS=""
if "$CXX" -std=c++17 -fsanitize=address,undefined -I"$ROOT/src" \
    "$ROOT/src/argparse.cpp" "$ROOT/tests/argparse_test.cpp" -o "$BIN" 2>/dev/null; then
    SAN_FLAGS="asan+ubsan"
else
    "$CXX" -std=c++17 -Wall -Wextra -I"$ROOT/src" \
        "$ROOT/src/argparse.cpp" "$ROOT/tests/argparse_test.cpp" -o "$BIN"
    SAN_FLAGS="plain"
fi

fail() {
    echo "FAIL argparse-test: $1" >&2
    exit 1
}

expect_clean_error() {
    label=$1
    shift
    stdout_file="$TMPDIR/out.txt"
    stderr_file="$TMPDIR/err.txt"
    set +e
    "$BIN" "$@" >"$stdout_file" 2>"$stderr_file"
    code=$?
    set -e
    if [ "$code" -ne 1 ]; then
        fail "$label: expected exit 1, got $code (stderr: $(cat "$stderr_file"))"
    fi
    if [ -s "$stdout_file" ]; then
        fail "$label: expected empty stdout on error, got: $(cat "$stdout_file")"
    fi
    if [ ! -s "$stderr_file" ]; then
        fail "$label: expected non-empty stderr message"
    fi
    echo "PASS argparse-test: $label"
}

# 1. Truncated value flags at end of argv must fail cleanly (exit 1, stderr, no crash/UB)
expect_clean_error "truncated --scale" --scale
expect_clean_error "truncated --out" --out
expect_clean_error "truncated -s" -s
expect_clean_error "truncated -o" -o

# 2. Invalid option and unknown argument must report to stderr, not stdout
expect_clean_error "invalid --scale value" --scale 99 clip.braw
expect_clean_error "unknown long argument" --does-not-exist clip.braw
expect_clean_error "unknown short argument" -z clip.braw

# 3. argc == 0 guard must not crash
set +e
"$BIN" --test-zero-argc >"$TMPDIR/zero_out.txt" 2>"$TMPDIR/zero_err.txt"
zero_code=$?
set -e
if [ "$zero_code" -ne 0 ]; then
    fail "zero argc: expected exit 0, got $zero_code (stderr: $(cat "$TMPDIR/zero_err.txt"))"
fi
echo "PASS argparse-test: argc == 0 guard"

# 4. Valid invocation still parses cleanly
valid_out=$("$BIN" --info --scale 4 --out 262 sample.braw)
if [ "$valid_out" != "scale=4;out=262;info=1;files=1;file0=sample.braw" ]; then
    fail "valid parse mismatch: $valid_out"
fi
echo "PASS argparse-test: valid parse ($SAN_FLAGS)"
