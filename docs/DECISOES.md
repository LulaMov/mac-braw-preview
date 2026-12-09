# Technical Decisions — mac-braw-preview

Log of architectural decisions, empirical findings, alternatives considered, and trade-offs across development rounds.

## 1. Dual UTI Declaration (`com.blackmagicdesign.braw` + `com.blackmagic-design.braw-movie`)
- **Finding (Round 1):** On Macs with Blackmagic RAW Player or DaVinci Resolve installed, Launch Services classifies `.braw` files as `com.blackmagic-design.braw-movie`.
- **Decision:** Export `com.blackmagicdesign.braw` and import `com.blackmagic-design.braw-movie` (`LSHandlerRank = Alternate`), registering both in `QLSupportedContentTypes` for Preview and Thumbnail extensions.
- **Cost:** Maintaining two UTI identifiers across `Info.plist` files; prevents Quick Look from ignoring `.braw` when Blackmagic apps are installed.

## 2. Local Zero-Dependency `Package.swift` Alongside `MacBRAWPreview.xcodeproj`
- **Decision:** Expose `shared/` as `MacBRAWCore` and `tests/` as `MacBRAWCoreTests` in a local `Package.swift` (`dependencies: []`), while compiling `shared/*.swift` directly into the 5 Xcode targets guarded with `#if canImport(MacBRAWCore)`.
- **Cost:** New files in `shared/` and `tests/` must be listed in `MacBRAWPreview.xcodeproj/project.pbxproj`; enables fast CLI `swift test` runs alongside full `xcodebuild test`.

## 3. CommandLineTools `TestingMacros` Plugin Workaround in `scripts/test.sh`
- **Decision:** `scripts/test.sh` passes `-Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing` when present so `swift test` resolves `@Suite`/`@Test`/`#expect` under CLT 27.2.

## 4. `ObservableObject` Instead of `@Observable` in SwiftUI Views
- **Decision:** Use `ObservableObject` + `@Published` so standalone `swiftc -typecheck` succeeds under CommandLineTools without `SwiftUIMacros` plugin lookup issues.

## 5. `CacheStore`: Strict Managed-File Scope, Symlink Protection & `.tmp.sb-*` Cleanup
- **Decision:** `CacheStore` only manages regular non-symlink files inside `<cacheRoot>/proxies/` matching `<64-lower-hex>.(mp4|quick.mp4|still.jpg)` and temporary staging files `.<64-lower-hex>.*.tmp` / `.<64-lower-hex>.*.tmp.sb-*` (created by macOS `AVAssetWriter` safe-save on mid-write cancellation). Foreign user files, `.DS_Store`, and symlinks are never counted or deleted.
- **Cost:** Unknown third-party files placed inside the cache folder are ignored rather than purged, upholding the strict safety invariant ("never delete unknown files").

## 6–9. Dual XPC Transport (`serviceName` + User `LaunchAgent` Mach Service Fallback)
- **Finding (Round 2):** Sandboxed `.appex` processes launched by `quicklookd` / `ThumbnailsAgent` cannot look up private `App.app/Contents/XPCServices/BRAWD.xpc` via `NSXPCConnection(serviceName:)` (`launchd` error `3: No such process`).
- **Decision:** `BRAWD` supports both `NSXPCListener.service()` and `--mach-service` via user LaunchAgent `~/Library/LaunchAgents/com.lulamov.BRAWPreview.BRAWD.plist` (managed by `BRAWDServiceManager` and `scripts/brawd-agent.sh` without `sudo`). `BRAWDClient` uses bounded timeouts and sticky automatic fallback (`stickyMachFallback`, Decision #14) to `machServiceName`.
- **Cost:** Requires the user LaunchAgent to be loaded for sandboxed Quick Look extensions; `temporary-exception.mach-lookup.global-name` is for non-App-Store distribution.

## 10 & 17. Dynamic Proxy Preferences (`960`/`1280`/`1920 px`) & Stereo AAC `16→2` Downmix
- **Decision:** `H264ProxyEncoder` uses `AVAssetWriter` + VideoToolbox H.264 (`shouldOptimizeForNetworkUse = true`, `AVVideoAllowFrameReorderingKey = false`) + `Accelerate/vImage` RGBA→BGRA. `BRAWDServiceCore` resolves `maxWidth == 0` dynamically from shared `UserDefaults` (`com.lulamov.BRAWPreview`) and optionally muxes stereo AAC (`192 kbps`) downmixed from 1..64 PCM channels (`AudioDownmixer`, unity gain on `ch0/ch1`, `-6 dB` on secondary pairs).

## 11 & 16. TCC-Protected Folder Access via XPC `FileHandle` + `braw_open_fd` (`pread`)
- **Finding (Rounds 2 & 5):** On macOS 27, `qlmanage -t -x` invokes `ThumbnailsAgent` reliably, while TCC blocks user LaunchAgents from opening paths inside `~/Desktop`, `~/Documents`, and `~/Library/CloudStorage/` directly.
- **Decision:** Extensions open a read-only `FileHandle` using Quick Look's security-scoped URL access and send the descriptor over XPC to `BRAWD`, which decodes via `PosixFdRawFile` (`IBlackmagicRawFile` over `pread` + `F_DUPFD_CLOEXEC`) and computes cache keys via `fstat(fd)`. Eliminates any need for Full Disk Access.

## 12 & 13. Single-Pass Two-Stage Atomic Fast-Start Encoding + Thumbnail Prewarm
- **Finding (Round 3):** Growing fragmented MP4/MOV files (`AVFragmentedAsset` + `AVFragmentedAssetMinder`) keep `AVPlayerItem` duration frozen at the initial fragment on macOS 27.2.1 and break atomic cache writes.
- **Decision:** `H264ProxyEncoder.encodeTwoStageMP4FromRawBuffers` decodes each BRAW frame once using a 3-buffer producer-consumer pipeline, atomically committing `<key>.quick.mp4` (~1.5–2.0 s, `<= 90` frames) for `< 1 s` time-to-first-play before promoting `<key>.mp4` and seamlessly swapping `AVPlayerItem` at `currentTime`. `PrewarmScheduler` (serial `.utility` queue, concurrency `1`) prewarms eligible modes after Finder thumbnails.

## 15. Aspect-Accurate Quick Look Panel Sizing (`PreviewLayout`)
- **Decision (Round 4):** Pure `PreviewLayout.preferredContentSize` targets `960 px` width (`640 px` minimum), clamps proportionally within `75%` screen height / `80%` width (preserving exact portrait `9:16`, 4K DCI `1.896:1`, and anamorphic aspect ratios), and sizes `PreviewViewController` edge-to-edge without black letterbox bars.

## 18. Universal Static Archiving (`libtool -static`) & `BRAWDServiceManager`
- **Decision (Round 5):** `decoder/Makefile` uses `/usr/bin/libtool -static` on Darwin and tracks `.arch_flags` so universal `Release` builds (`x86_64 arm64`) link cleanly across all 5 targets.

## 19. Resident Menu Bar Utility (`LSUIElement`), Idle-Zero Telemetry & Option A Pause
- **Context (Round 6):** Users need visibility into background `BRAWD` execution and an immediate way to pause preview generation to save CPU/GPU resources without losing access to already-cached previews.
- **Decision:**
  - Run `MacBRAWPreview.app` as an `LSUIElement` menu bar app (`NSStatusItem` via `MenuBarController`) hosting a 3-tab English `PreferencesView` (*Preview Creation*, *Cache*, *Service & Diagnostics*). Auto-open Preferences on the *Service & Diagnostics* tab only when `BRAWD` is `.notLoaded` on launch (or when re-opening the app icon in Finder).
  - `BRAWDServiceCore` broadcasts `DistributedNotificationCenter` (`com.lulamov.BRAWPreview.activityDidChange`) on job start/completion/pause transitions; `MenuBarController` polls progress every `250 ms` **only** while `activeJobCount > 0`, consuming 0% CPU when idle.
  - **Option A Pause (`PreviewCreationPaused`):** `setPaused(true)` immediately cancels all active foreground and prewarm jobs (cleaning `.tmp` and `.tmp.sb-*` files), blocks all new BRAW SDK opens (`probe`, `thumbnail`, proxy, still), and continues serving existing cache hits in Quick Look.

## 20. Four Preview Creation Modes & Backward-Compatible Mode Cache Keys
- **Decision (Round 6):**
  - *Only Thumbnails:* skips prewarm; Spacebar decodes/caches a single `<key>.still.jpg` (`<= 1920 px`, JPEG `0.90` at ~10% duration) rendered directly in Quick Look without `AVPlayerView`.
  - *Scrubbing Thumbnails:* samples `min(30, totalFrames)` evenly spaced frames (`0...totalFrames-1`) into an all-intra (`AVVideoMaxKeyFrameIntervalKey = 1`) silent H.264 `.mp4` at `6.0 fps` (5 s loop), looped via `AVPlayerItemDidPlayToEndTime` so Quick Look's native scrub bar remains functional.
  - *5s Video Preview:* caps `encodeTwoStageProxyMP4` to `min(totalFrames, round(5.0 * fps))` frames (and 5 s of optional stereo AAC audio).
  - *Full Video Preview:* preserves the exact Round 5 SHA-256 cache key digest (`modeTag = ""`), while `.videoPreview5s` (`\0mode=5s`), `.scrubbingThumbnails` (`\0mode=scrub30`), and `.onlyThumbnails` (`\0mode=still`) isolate their cached artifacts.

## 21. Custom Cache Folder Selection & Cross-Sandbox Streaming (`FileHandleAssetResourceLoader`)
- **Context (Round 6):** The user requested a custom cache folder selector in Preferences (relaxing the original fixed-cache-path rule in `AGENTS.md` while keeping `~/Library/Caches/com.lulamov.BRAWPreview` as default). However, `BRAWPreviewExtension` runs in App Sandbox with path read entitlement limited to `~/Library/Caches/com.lulamov.BRAWPreview/`.
- **Decision:**
  - Validate write access in `BRAWD.applyCacheConfiguration` before persisting a custom folder, and fall back safely at runtime to the default cache directory if an external drive is later unmounted (`usingFallbackCacheDirectory = true`).
  - For cached files outside the default sandbox-readable directory, `BRAWD.openCachedFile` verifies `store.isManagedCacheFile(url)` (preventing arbitrary file disclosure) and passes a read-only `FileHandle` over XPC; `BRAWPreviewExtension` loads `.still.jpg` from the descriptor and streams `.mp4` assets via `FileHandleAssetResourceLoader` (`AVAssetResourceLoaderDelegate` serving byte-range `pread` requests over `brawcache://`). Uses 100% public Apple APIs with zero video file copying.
