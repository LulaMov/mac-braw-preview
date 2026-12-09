# Development Setup & Installation Guide

Guide for building, ad-hoc signing, registering the `BRAWD` background service and Quick Look extensions, and running **MacBRAWPreview** locally on macOS.

## Prerequisites

1. **macOS 15.0+** (validated on macOS 27.2.1 `arm64`).
2. **Xcode** installed at `/Applications/Xcode.app` with first-launch license accepted once:
   ```bash
   sudo xcodebuild -license accept
   sudo xcodebuild -runFirstLaunch
   ```
   > `xcode-select -p` can remain pointed at `/Library/Developer/CommandLineTools`; build and test scripts automatically export `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
3. **Blackmagic RAW SDK for macOS** (free manual download from Blackmagic Design):
   - <https://www.blackmagicdesign.com/developer/products/braw>
   - Automatically detected by `decoder/Makefile` in:
     1. `$BRAW_SDK_DIR` (or `SDK_DIR=...`)
     2. `/Applications/Blackmagic RAW/Blackmagic RAW SDK`
     3. `/Library/Application Support/Blackmagic Design/Blackmagic RAW/Blackmagic RAW SDK`

Zero external package managers or tools are required (no Homebrew, no `ffmpeg`, no remote SwiftPM dependencies).

## 1. Build & Run Automated Tests

```bash
# Debug build (current architecture)
./scripts/build.sh

# Universal Release build (arm64 + x86_64)
CONFIGURATION=Release ./scripts/build.sh

# Full test suite (SwiftPM swift-testing + C/C++ decoder tests + xcodebuild test)
./scripts/test.sh
```

Built bundle layout under `build/DerivedData/Build/Products/Debug/BRAW Preview.app`:

```text
BRAW Preview.app                                       (LSUIElement menu bar app)
├── Contents/PlugIns/BRAWPreviewExtension.appex        (sandboxed Quick Look preview)
├── Contents/PlugIns/BRAWThumbnailExtension.appex      (sandboxed Quick Look thumbnail)
└── Contents/XPCServices/BRAWD.xpc                     (unsandboxed XPC / Mach decoder service)
```

## 2. Launch Menu Bar App, Register Extensions & Test Quick Look

```bash
# Install user LaunchAgent, register Quick Look extensions, and test thumbnail + preview
./scripts/ql-test.sh "/Applications/Blackmagic RAW/Blackmagic RAW Speed Test.app/Contents/Resources/profile.braw"

# Launch the resident macOS menu bar utility
open "build/DerivedData/Build/Products/Debug/BRAW Preview.app"
```

From the **BRAW icon in the macOS menu bar**, you can:
- Monitor live background rendering/thumbnail activity (`Status: Idle`, `Rendering: <clip> (%)`, or `Status: Paused (Cache Only)`).
- Toggle **Enable Preview Creation** off to save CPU/GPU resources immediately (cached previews still open).
- Switch **Preview Creation** modes (*Only Thumbnails*, *Scrubbing Thumbnails*, *5s Video Preview*, *Full Video Preview*) or open **Preferences… (`⌘,`)** to choose a custom cache folder, configure **Auto Clean Cache** (default **30 Days**), or click **Clean Cache**.

## Development Uninstall / Cleanup

```bash
APP="$PWD/build/DerivedData/Build/Products/Debug/BRAW Preview.app"
killall "BRAW Preview" 2>/dev/null || true
./scripts/brawd-agent.sh uninstall
pluginkit -r "$APP/Contents/PlugIns/BRAWPreviewExtension.appex"
pluginkit -r "$APP/Contents/PlugIns/BRAWThumbnailExtension.appex"
qlmanage -r
```
