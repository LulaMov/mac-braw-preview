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

## Status

Active development — Round 6 validated on macOS 27.2.1 (`arm64` + universal `x86_64 arm64` Release build). See `docs/PROGRESS.md` and `docs/VALIDACAO.md`.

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
