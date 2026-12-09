#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
: "${SDK_DIR:?Set SDK_DIR to the Blackmagic RAW SDK directory}"
CXX=${CXX:-c++}

OS=$(uname -s)
if [ "$OS" = "Darwin" ]; then
    SDK_INCLUDE="$SDK_DIR/Mac/Include"
else
    SDK_INCLUDE="$SDK_DIR/Linux/Include"
fi

for source in "$ROOT"/src/argparse.cpp "$ROOT"/src/braw.cpp "$ROOT"/src/main.cpp "$ROOT"/src/braw_c_api.cpp "$ROOT"/src/brawprobe_main.cpp "$SDK_INCLUDE/BlackmagicRawAPIDispatch.cpp"; do
    if [ -f "$source" ]; then
        "$CXX" -std=c++17 -Wall -Wextra -pedantic \
            -I"$ROOT/include" -I"$ROOT/src" -I"$SDK_INCLUDE" -fsyntax-only "$source"
    fi
done

echo "SDK 6.0 syntax check passed on $OS."
