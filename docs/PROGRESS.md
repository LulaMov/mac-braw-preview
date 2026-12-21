# Progress Log — mac-braw-preview

## Round 0 — Bootstrap (2026-12-06)

- Repository initialized at `~/workspace/mac-braw-preview` (no `git init` yet, per `AGENTS.md`).
- Vendored `AkBKukU/braw-decode` fork copied into `decoder/` (`src/`, `tests/`, `UPSTREAM.md`) with MIT license (`licenses/`).
- Initial architecture and environment inventory recorded.

## Round 1 — macOS Skeleton + Native Decoder Port (2026-12-06)

- Created `MacBRAWPreview.xcodeproj` + shared scheme (`MacBRAWPreview`, `BRAWPreviewExtension`, `BRAWThumbnailExtension`, `BRAWD`, `MacBRAWPreviewTests`) alongside zero-dependency `Package.swift`.
- Implemented initial `CacheStore`, `CacheSettings`, `MetadataParser`, `DecoderBridge`, `BRAWDProtocol` / `BRAWDServiceCore` / `BRAWDClient`, `ExtensionDiscovery`, and SwiftUI onboarding container (`22/22` unit tests).
- Ported `decoder/` to macOS (`libbrawdecode.a` + `brawprobe` + `c_api_test` `20/20` assertions) and verified bit-exact SHA-256 deterministic decoding against `profile.braw` and `3018_06011845_C005.braw` with Blackmagic RAW SDK 6.0.

## Round 2 — Bundle Packaging, Real Decoder in `BRAWD`, H.264 Proxy & Live Quick Look (2026-12-06)

- Fixed `BRAWD.xpc` embedding (`Contents/XPCServices/BRAWD.xpc`), linked `libbrawdecode.a` solely into unsandboxed `BRAWD`, and verified sandboxed extensions do not link native SDK binaries.
- Built `H264ProxyEncoder` (`AVAssetWriter` / VideoToolbox + `Accelerate/vImage` RGBA→BGRA) and user `LaunchAgent` Mach service transport fallback (`scripts/brawd-agent.sh`, `27/27` tests).
- Validated live Quick Look thumbnails (`qlmanage -t -x`, ~101–140 ms) and H.264 proxy playback (`qlmanage -p`).

## Round 3 — Sub-Second Preview (Thumbnail Prewarm + Two-Stage Atomic Pipelining) (2026-12-06)

- Empirically tested and ruled out growing fragmented MP4/MOV (`AVFragmentedAsset` kept `AVPlayerItem` duration frozen at 1.0 s on macOS 27.2.1).
- Implemented single-pass, two-stage atomic encoding (`<key>.quick.mp4` Stage 1 + `<key>.mp4` Stage 2) with a 3-buffer producer-consumer queue and `PrewarmScheduler` (`35/35` tests).
- Achieved `860.4 ms` cold time-to-first-play (`1.99 s` full proxy, `0.41 ms` cache hit) on 4K 262-frame `3018_06011845_C005.braw`.

## Round 4 — Aspect-Accurate Quick Look Window Sizing (2026-12-06)

- Added pure `PreviewLayout.preferredContentSize` (`42/42` tests) and edge-to-edge transparent `PreviewViewController` (`NSHostingView.sizingOptions = []`, floating controls, translucent metadata/progress pills), eliminating letterbox black bars on 16:9 and 4K DCI clips.

## Round 5 — TCC `FileHandle`/`braw_open_fd`, Stereo AAC `16→2` Downmix, Service Management & Universal Release (2026-12-06)

- Added `braw_open_fd` (`PosixFdRawFile` over `pread`), `braw_get_audio_info`, and `braw_read_audio_samples` (`41/41` C API assertions), passing `FileHandle` across XPC so protected TCC folders (`~/Library/CloudStorage/`, `~/Desktop`, `~/Documents`) work without Full Disk Access.
- Added `AudioDownmixer` (`1..64` PCM channels → stereo `Int16` → 192 kbps AAC), configurable proxy max width (`960` / `1280` / `1920 px`), `BRAWDServiceManager`, and universal `Release` builds (`x86_64 arm64`, `53/53` Swift tests).

## Round 6 — Menu Bar Background Utility, Resource Pause, 4 Preview Creation Modes, Custom Cache & English UI/Docs (2026-12-07)

### Completed and Validated

- **Resident macOS Menu Bar Agent (`app/Info.plist`, `app/MacBRAWPreviewApp.swift`, `app/MenuBarController.swift`, `shared/MenuBarStatusFormatter.swift`):**
  - `LSUIElement = true` + `NSStatusItem` displaying live `BRAWD` state (`Status: Idle`, `Rendering: <clip> (%)` / `Processing: <clip>`, or `Status: Paused (Cache Only)`).
  - Event-driven telemetry via `DistributedNotificationCenter` (`com.lulamov.BRAWPreview.activityDidChange`): polls progress at `250 ms` strictly while `activeJobCount > 0` and stops completely when idle (`0%` idle CPU).
  - Quick menu toggle **Enable Preview Creation** implementing **Option A Pause**: immediately cancels in-flight foreground and prewarm jobs, performs zero Blackmagic RAW SDK calls on uncached files, and continues serving already-cached previews.
- **English Preferences Window (`app/PreferencesView.swift`, `app/PreferencesViewModel.swift`) & 100% English UI/Docs:**
  - **Preview Creation** tab with 4 modes:
    1. *Only Thumbnails* — Finder thumbnails only (no video proxy, no prewarm); pressing Space displays a single high-resolution JPEG frame (`<key>.still.jpg`, up to ~2K/1920 px target).
    2. *Scrubbing Thumbnails* — samples up to 30 evenly spaced frames across the full clip duration into an all-intra silent H.264 `.mp4` at `6.0 fps` and loops continuously in Quick Look with native timeline scrubbing.
    3. *5s Video Preview* — caps video proxy (and optional stereo AAC audio) to the first 5 seconds under a dedicated cache key (`\0mode=5s`).
    4. *Full Video Preview* — full-length two-stage atomic H.264 (+ optional stereo AAC) proxy preserving Round 5 SHA-256 cache keys.
  - **Cache** tab:
    - Custom cache folder picker (`NSOpenPanel`) validated via `BRAWD.applyCacheConfiguration`, with automatic runtime fallback to `~/Library/Caches/com.lulamov.BRAWPreview` if an external volume becomes unavailable.
    - Cross-sandbox playback for custom cache folders via `BRAWD.openCachedFile` (`isManagedCacheFile` guard) + `FileHandleAssetResourceLoader` (`AVAssetResourceLoaderDelegate` over `pread`, zero private SPI, zero temp video copies).
    - **Auto Clean Cache** retention selector (default **30 Days**; `1` / `7` / `15` / `30` / `60` / `90` Days / `Never`) via `CacheStore.evictExpiredEntries(olderThanDays:now:)`.
    - Manual **Clean Cache** button and fix for cleaning `AVAssetWriter` `.<64-hex>.*.tmp.sb-*` safe-save staging companions on job cancellation and cache cleanup without touching `.DS_Store` or foreign files.
  - **Service & Diagnostics** tab preserving `BRAWD` LaunchAgent management, Quick Look extension status, and BRAW clip diagnostics in English.
- **Verification Results:**
  - `./scripts/build.sh` (`Debug`) and `CONFIGURATION=Release ./scripts/build.sh` (universal `x86_64 arm64` across all 5 binaries + `codesign --verify --deep --strict`) → `** BUILD SUCCEEDED **`.
  - `./scripts/test.sh` → **70/70** tests in **15 suites** in both `swift test` and `xcodebuild test` (`** TEST SUCCEEDED **`), plus **9/9** `argparse` ASan+UBSan and **41/41** C API assertions (including post-review RED → GREEN fixes for Stage 2 pause/cancel status priority, terminal `.stillReady`/`.fullReady` load failure handling, and offline custom cache retention updates).
  - Live Quick Look (`qlmanage -t -x` + `qlmanage -p`) verified all 4 modes, Option A Pause (cached hit + 0-file cold miss), custom cache folder playback via `FileHandleAssetResourceLoader`, and `LSUIElement` menu bar launch.
  - **Branding, Icon & Beta 0.1.0 DMG:** Renamed product to **`BRAW Preview`** (`com.lulamov.BRAWPreview`, default cache `~/Library/Caches/com.lulamov.BRAWPreview/`), added 2D `app/AppIcon.icns`, created bilingual `docs/BETA-README.txt` (EN/PT) and `scripts/package-beta-dmg.sh`, and built + verified `dist/BRAW-Preview-0.1.0-beta.dmg` (`3.8M`, `hdiutil verify` `VALID`).
  - **Hermetic `BRAWDServiceCore` Defaults Fix (2026-12-08):** Fixed `BRAWDServiceCore` leaking host `UserDefaults` (`com.lulamov.BRAWPreview` / `.standard`) when initialized without `settingsDefaults` (which ignored `prewarmMaxWidth` and caused prewarm vs. `proxyStatus` cache-key mismatches whenever host `ProxyMaxWidth != 1280`). Added regression test `isolatedPrewarmKeyMatchesConfiguredPrewarmMaxWidth` in `tests/TwoStageProxyTests.swift` (**71/71** tests in **15 suites** passing in both `swift test` and `xcodebuild test`).
  - **README Step-by-Step Guide & `v0.1.0` Release (2026-12-21):** Added user-facing step-by-step installation, Gatekeeper quarantine removal, and first-launch setup instructions to `README.md`; verified `./scripts/test.sh` (**71/71** SwiftPM + `9/9` `argparse` + `c_api_test` + **71/71** `xcodebuild test`) and packaged universal `dist/BRAW-Preview-0.1.0.dmg` (`3.8M`, `hdiutil verify` `VALID`).

### Open Items / Future Optional Work

- **Native SDK Anamorphic Ratio (`IBlackmagicRawClipGeometry::GetAnamorphicRatio`):** expose in `libbrawdecode.a` / `ClipMetadata` once a real unsqueezed anamorphic `.braw` test clip is available.
- **External Distribution Packaging (only on explicit user request):** `git init`, Developer ID signing + Apple notarization, and optional `SMAppService.agent` migration when installed in `/Applications`.
- **AVFoundation Media Extension (future phase):** `MEFormatReaderExtension` + `MEVideoDecoderExtension` documented in `docs/CONTINUE.md`.
- Pre-existing upstream compiler warnings in `decoder/src/argparse.cpp` (3 `-Wsign-compare`), `decoder/src/main.cpp` (1 `-Wc99-extensions`, 1 `-Wsign-compare`), and `decoder/src/braw.h` (1 `-Wunused-private-field` on `verbose`) remain intentionally untouched to avoid unnecessary divergence from upstream.
