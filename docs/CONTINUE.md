# Continue From Here

Updated on 2026-12-08 (Round 6 complete + App rename to `BRAW Preview` / `com.lulamov.BRAWPreview`, custom 2D `AppIcon.icns`, bilingual `docs/BETA-README.txt`, `dist/BRAW-Preview-0.1.0-beta.dmg` packaged, and hermetic `BRAWDServiceCore` prewarm key fix verified).

## Current State

- **All Round 6 tasks, branding, icon, Beta 0.1.0 DMG packaging, and hermetic `BRAWDServiceCore` tests are complete and verified:**
  - `./scripts/build.sh` (`Debug`) and `CONFIGURATION=Release ./scripts/build.sh` (`Release` universal `x86_64 arm64`) → **`** BUILD SUCCEEDED **`**.
  - `swift test` and `xcodebuild test` → **`71/71` tests across 15 suites** (`** TEST SUCCEEDED **`), independent of host `com.lulamov.BRAWPreview` `UserDefaults` preferences (plus `9/9` `argparse` ASan+UBSan and `41/41` C API `libbrawdecode.a`).
  - **Menu Bar App (`LSUIElement = true`):**
    - `BRAW Preview.app` (`com.lulamov.BRAWPreview`) runs quietly in the macOS menu bar (`MenuBarController`), listening to `DistributedNotificationCenter` events from `BRAWD` (`0%` idle CPU) and displaying live background decoding status, a quick **Enable Preview Creation** toggle (Option A pause), a **Preview Creation** mode submenu, cache usage + **Clean Cache**, and **Preferences… (`⌘,`)**.
  - **Preferences Window (3 tabs, 100% English):**
    - *Preview Creation:* `Only Thumbnails`, `Scrubbing Thumbnails`, `5s Video Preview`, and `Full Video Preview`, plus max resolution (`960`/`1280`/`1920 px`), stereo AAC audio downmix, and thumbnail prewarm toggles.
    - *Cache:* custom cache folder chooser (`NSOpenPanel`, cross-sandbox streaming via `BRAWD.openCachedFile` + `FileHandleAssetResourceLoader`), **Auto Clean Cache** retention selector (default **30 Days**), max cache size (`GiB`), and manual **Clean Cache** (including `.tmp.sb-*` cleanup).
    - *Service & Diagnostics:* `BRAWD` LaunchAgent installer/status, Quick Look extension status, and BRAW clip diagnostic viewer.

## Launching & Testing Interactively

```bash
open "build/DerivedData/Build/Products/Debug/BRAW Preview.app"
```

## Optional Future Steps

1. Version control (`git init` + `.gitignore`) and Developer ID notarization (only upon explicit user request, per `AGENTS.md`).
2. Native SDK anamorphic metadata (`IBlackmagicRawClipGeometry::GetAnamorphicRatio`) when an unsqueezed anamorphic `.braw` test clip is available.
3. Optional companion `.sidecar` file descriptor support and future AVFoundation `MediaExtension` (`MEFormatReaderExtension` + `MEVideoDecoderExtension`).
