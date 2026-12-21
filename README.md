# mac-braw-preview

Native macOS Quick Look preview, Finder thumbnails, and menu bar background controller for Blackmagic RAW (`.braw`) clips. Press **Space** in Finder to inspect or play `.braw` footage instantly, browse Finder icons/galleries with real frame thumbnails, and control resource usage directly from the macOS menu bar.

Open-source sister project of `rs-braw-preview` (ResourceSpace plugin), inheriting its battle-tested Blackmagic RAW SDK C++17 decoder wrapper.

## Features

- **Menu Bar Background Utility (`LSUIElement`):** Runs quietly in the macOS menu bar (0% CPU while idle), displays live background `BRAWD` decoding progress, and lets you **pause preview creation** in one click (Option A: stops all new BRAW decoding/CPU/GPU usage while continuing to serve already-cached previews).
- **Four Preview Creation Modes (Preferences → Preview Creation):**
  - **Only Thumbnails:** Generates Finder icon/gallery thumbnails only (no video proxy, no background prewarm); pressing Space in Finder displays a single high-resolution still frame (up to 1920 px).
  - **Scrubbing Thumbnails:** Extracts up to 30 frames evenly distributed across the entire clip duration and plays them in a continuous loop when pressing Space, with native Quick Look scrubbing.
  - **5s Video Preview:** Encodes an H.264 proxy (with optional stereo AAC downmix) for only the first 5 seconds of the clip.
  - **Full Video Preview:** Encodes a full-length H.264 proxy (with optional stereo AAC downmix) using a single-pass, two-stage atomic fast-start pipeline (< 1 s time-to-first-play on 4K clips).
- **Flexible & Safe Cache Management (Preferences → Cache):**
  - Choose any **custom preview cache folder** (including external SSDs; streamed across App Sandbox via XPC `FileHandle` + `AVAssetResourceLoaderDelegate` without private SPI) or use the default `~/Library/Caches/com.lulamov.BRAWPreview/`.
  - **Auto Clean Cache** retention selector (default: **30 days**; presets: `1 Day`, `7 Days`, `15 Days`, `30 Days`, `60 Days`, `90 Days`, `Never`).
  - Configurable max cache size (`GiB`, LRU eviction) and one-click manual **Clean Cache** button. Never deletes files not created by `BRAW Preview`.
- **TCC-Safe Protected Folder Support:** Works seamlessly inside `~/Desktop`, `~/Documents`, and `~/Library/CloudStorage/...` without requiring Full Disk Access (`FileHandle` passed over XPC to `braw_open_fd`).

## Installation & Setup (Step-by-Step)

### 1. Prerequisites

- **macOS 15.0 (Sequoia) or later** (Universal binary: Apple Silicon `arm64` & Intel `x86_64`).
- **Blackmagic RAW runtime** installed on your Mac via **any** of these free Blackmagic Design packages (the proprietary SDK is never redistributed in this repository):
  - **DaVinci Resolve** (`/Applications/DaVinci Resolve/DaVinci Resolve.app`)
  - **Blackmagic RAW Player / Speed Test** (`/Applications/Blackmagic RAW/`)
  - **Blackmagic RAW SDK** (<https://www.blackmagicdesign.com/developer/products/braw>)

### 2. Download & Install the App

1. Download the latest `BRAW-Preview-*.dmg` from [GitHub Releases](https://github.com/LulaMov/mac-braw-preview/releases).
2. Open the `.dmg` and drag **BRAW Preview.app** into the **Applications** folder (`/Applications`).
3. **First-launch Gatekeeper note** (current builds are ad-hoc signed and not Apple-notarized yet):
   When downloaded from a browser, macOS attaches `com.apple.quarantine` and may block the first launch. Remove the quarantine attribute once in Terminal:
   ```bash
   xattr -cr "/Applications/BRAW Preview.app"
   ```
   *(Alternative without Terminal: try opening the app once, then go to **System Settings → Privacy & Security**, scroll to **Security**, and click **Open Anyway**.)*

### 3. First-Launch Setup (1 Minute)

1. Open **BRAW Preview** from `/Applications`. It runs quietly in the macOS menu bar at the top-right (no Dock icon).
2. On first launch, **Preferences → Service & Diagnostics** opens automatically:
   1. Click **Install / Update Service** to register the background `BRAWD` LaunchAgent (required so Quick Look can load `BlackmagicRawAPI.framework` outside the App Sandbox). Keep **BRAW Preview / BRAWD** allowed under **System Settings → General → Login Items & Extensions → Allow in the Background**.
   2. Click **Open Extensions Settings** (or go to **System Settings → General → Login Items & Extensions → Quick Look**) and enable both:
      - **BRAW Quick Look Preview**
      - **BRAW Quick Look Thumbnail**
   3. *(Optional)* Click **Test with BRAW File...** to confirm decoding works.

> **No Full Disk Access needed:** Extensions pass a read-only `FileHandle` over XPC to `BRAWD`, so `.braw` files in `~/Desktop`, `~/Documents`, iCloud Drive, and `~/Library/CloudStorage/...` work out of the box.

### 4. Using BRAW Preview

- **Finder:** Select any `.braw` clip and press **Space** to preview/play, or browse Finder icon/gallery views for frame thumbnails.
- **Menu Bar Icon:** Monitor live `BRAWD` rendering progress, uncheck **Enable Preview Creation** to pause all new decoding (cached previews keep opening), switch between the 4 **Preview Creation** modes, or open **Preferences… (`⌘,`)**.

### 5. Uninstall

1. Open **Preferences → Service & Diagnostics** from the menu bar icon and click **Remove Service**.
2. Quit **BRAW Preview** from the menu bar, then move `/Applications/BRAW Preview.app` to Trash.

### Building from Source

```bash
# Universal Release build (arm64 + x86_64)
CONFIGURATION=Release ./scripts/build.sh

# Full test suite
./scripts/test.sh
```

See [docs/INSTALACAO.md](docs/INSTALACAO.md) for the full developer setup guide.

## Status

Active development — Round 6 validated on macOS 27.2.1 (`arm64` + universal `x86_64 arm64` Release build). See [docs/PROGRESS.md](docs/PROGRESS.md) and [docs/VALIDACAO.md](docs/VALIDACAO.md).

## Requirements

- macOS 15.0+ (validated on macOS 27.2.1 arm64, Xcode 27.2, Swift 6.4.2).
- **Blackmagic RAW SDK for macOS** (free manual installation by the user):
  <https://www.blackmagicdesign.com/developer/products/braw> — headers in `.../Blackmagic RAW SDK/Mac/Include`, framework in `.../Mac/Libraries` (or `BlackmagicRawAPI.framework` bundled with DaVinci Resolve / Blackmagic RAW Player at runtime).
- Zero external build or runtime dependencies (no Homebrew, no `ffmpeg`).

## Architecture Overview

```text
Finder (Spacebar / Icons) + macOS Menu Bar Item ("BRAW Preview.app")
   ├─ QuickLook Preview Extension (SwiftUI / AVKit, App Sandboxed)
   └─ QuickLook Thumbnail Extension (QLThumbnailProvider, App Sandboxed)
        └─ BRAWD (User LaunchAgent Mach / XPC service, unsandboxed)
             └─ libbrawdecode.a (C++17, braw-decode fork) + BlackmagicRawAPI
                  └─ RGBA / PCM → VideoToolbox H.264 (+ AAC) / ImageIO JPEG → atomic cache
```

Full details in `docs/ARQUITETURA.md`, setup guide in `docs/INSTALACAO.md`, and architectural rulings in `docs/DECISOES.md`.

## License

Released under the [MIT License](LICENSE).

- Repository code: MIT (`LICENSE`).
- Vendored decoder fork (`decoder/`): MIT, Copyright (c) 2021 Shelby Jueden (`licenses/braw-decode-MIT.txt`).
- Blackmagic RAW SDK: Blackmagic Design license (external dependency, never redistributed in this repository — install it yourself in `/Library/Application Support/Blackmagic Design/Blackmagic RAW/Blackmagic RAW SDK/`).

## Contributing

Issues and pull requests are welcome. Please run the test suite
(`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild test -project MacBRAWPreview.xcodeproj -scheme MacBRAWPreview -destination 'platform=macOS'`)
before opening a PR. Note that the decoder links against the Blackmagic RAW SDK, which you must install locally.
