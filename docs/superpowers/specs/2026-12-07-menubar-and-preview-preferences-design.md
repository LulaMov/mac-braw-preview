# Design: Menu Bar Background Utility & Preview / Cache Preferences

Date: 2026-12-07  
Project: `mac-braw-preview`

## 1. Intent and Motivation

Users working with Blackmagic RAW (`.braw`) media frequently switch between browsing footage in Finder and running heavy creative workloads (such as DaVinci Resolve) or working on battery power. Previously, `MacBRAWPreview` ran only as a standard Dock onboarding window and always encoded full-length proxies into a fixed `~/Library/Caches/com.lulamov.BRAWPreview/` folder.

This project transforms `MacBRAWPreview` into:
1. A resident **macOS menu bar (taskbar) background app** that visually indicates whenever `BRAWD` is actively generating previews/thumbnails in the background and provides a one-click toggle to **pause preview creation** to save CPU/GPU resources.
2. A **Preferences window** accessible from the menu bar item with full control over **Preview Creation modes** (4 modes), **custom cache folder selection**, **automatic cache cleanup retention (default 30 days)**, and **manual cache cleanup**, with the entire user interface and documentation written in **English**.

---

## 2. Goals, Non-Goals, and Anti-Goals

### Goals
- Resident menu bar app (`LSUIElement = true`, no Dock clutter) displaying **Idle**, **Active in Background** (with clip name and progress percentage in the menu), and **Paused** states.
- Menu bar toggle to **enable/pause preview creation** (Option A: total pause of new BRAW decoding — no new video proxies, no background prewarm, and no new Finder thumbnails — immediately cancelling in-flight jobs for 0% CPU/GPU usage while continuing to serve previews already present in the cache).
- **Preferences window** opened from the menu bar item (`⌘,`) with all UI in English:
  - **Preview Creation** (4 mutually exclusive modes):
    1. *Only Thumbnails*: creates Finder icon/gallery thumbnails only (no video proxy, no background prewarm); pressing Space in Finder shows a single high-resolution static frame (up to 1920 px).
    2. *Scrubbing Thumbnails*: extracts up to 30 frames evenly spaced across the full duration of the clip and plays them in a continuous loop when pressing Space in Finder.
    3. *5s Video Preview*: generates an H.264 proxy (with optional stereo AAC audio) for only the first 5 seconds of the clip.
    4. *Full Video Preview*: generates an H.264 proxy (with optional stereo AAC audio) for the entire clip using the existing two-stage atomic fast-start pipeline.
  - **Cache**:
    - Folder chooser (`NSOpenPanel`) to pick a custom preview cache directory + button to reset to the default folder (`~/Library/Caches/com.lulamov.BRAWPreview`).
    - Selector (`Picker`) for **Auto Clean Cache** retention period with a default of **30 days**.
    - **Clean Cache** button for manual cache cleanup alongside live cache usage stats.
  - Existing controls preserved in English: proxy max resolution (`960`/`1280`/`1920 px`), stereo AAC audio downmix, thumbnail-triggered prewarm, `BRAWD` LaunchAgent installation/status, Quick Look extension status, and BRAW clip diagnostics.

### Non-Goals
- AVFoundation Media Extension (`MEFormatReaderExtension` / `MEVideoDecoderExtension`).
- Automatic migration of cached `.mp4` files across folders when changing the cache directory.
- External `.sidecar` look metadata support.

### Anti-Goals (Unacceptable Failures)
- **Never delete files not created by the app itself**, even if the user selects a shared folder (such as `~/Movies` or the root of an external SSD) as the cache directory.
- **Never burn CPU polling in a loop** while `BRAWD` is idle.
- **Never rely on private macOS SPI** (such as private `libsandbox` symbols) for cross-sandbox playback from custom cache directories.
- **Never hang Quick Look or Finder** when preview creation is paused or when a custom cache volume is unmounted/unavailable.

---

## 3. Constraints and Compatibility

- **Language & Toolchain:** Swift 6 (`ObservableObject` + `@Published` per Decision #4 in `docs/DECISOES.md` for CommandLineTools compatibility), C++17 unchanged, zero external runtime or build dependencies (no Homebrew, no `ffmpeg`).
- **Dual Build Graph:** Every new source/test file in `shared/` or `tests/` must work in both `Package.swift` (`swift test`) and `MacBRAWPreview.xcodeproj` (`xcodebuild`).
- **UI & Documentation Language:** All user-facing UI strings (menu bar, Preferences window, Quick Look overlay/status messages, service/extension status labels) and documentation must be in **English**.
- **Sandboxed `BRAWPreviewExtension`:** Its `files.home-relative-path.read-only` entitlement covers only `~/Library/Caches/com.lulamov.BRAWPreview/`. For custom cache folders outside that path, `BRAWD` supplies a read-only `FileHandle` over XPC so `BRAWPreviewExtension` reads HD stills directly and streams `.mp4` proxies via `AVAssetResourceLoaderDelegate` (`pread`).
- **Repository Rule Note:** Do not run `git commit` or install into `/Applications` without explicit user instruction (`AGENTS.md`). The user's explicit request for a custom cache folder relaxes the earlier fixed-cache-path constraint while keeping `~/Library/Caches/com.lulamov.BRAWPreview/` as the default and preserving all managed-file safety guards.

---

## 4. Approaches Considered

1. **Approach 1 (Selected) — `BRAWD` owns modes, pause state, auto-clean, dynamic cache store, and activity notifications; `MacBRAWPreview.app` runs as an `LSUIElement` menu bar controller driven by `DistributedNotificationCenter` + on-demand XPC.**
   - *Pros:* 0% idle CPU; pausing immediately cancels active `BRAWD` decode/encode jobs; works even when the Preferences window is closed; *Scrubbing Thumbnails* encoded as a compact `.mp4` reuses `AVPlayerView` with native Quick Look scrubbing and minimal memory footprint; XPC `FileHandle` + `AVAssetResourceLoaderDelegate` enables arbitrary custom cache folders using 100% public Apple APIs.
   - *Trade-off:* Expands `BRAWDProtocol` and introduces a byte-range `AVAssetResourceLoaderDelegate` for non-default cache folders.

2. **Approach 2 (Rejected) — Animate 30 loose bitmaps in SwiftUI inside `BRAWPreviewExtension` + watch `.tmp` files via `FSEvents`.**
   - *Why rejected:* High memory pressure inside Quick Look extension limits, loses the native Quick Look timeline scrub bar, and cannot detect or cancel thumbnail decodes when paused.

3. **Approach 3 (Rejected) — Host the decoder and Mach service inside the menu bar app process instead of the `BRAWD` LaunchAgent.**
   - *Why rejected:* Quitting the menu bar app would break Finder thumbnails/Quick Look, and any SDK crash would take down the app UI.

---

## 5. Detailed Design

### 5.1. Preferences Model (`shared/CacheSettings.swift`)

Persisted in the shared `UserDefaults` suite `com.lulamov.BRAWPreview`:

- `PreviewCreationMode` (`String`, key `"PreviewCreationMode"`, default `.fullVideoPreview`):
  - `.onlyThumbnails` (`"only_thumbnails"`)
  - `.scrubbingThumbnails` (`"scrubbing_thumbnails"`)
  - `.videoPreview5s` (`"video_preview_5s"`)
  - `.fullVideoPreview` (`"full"`)
- `PreviewCreationPaused` (`Bool`, key `"PreviewCreationPaused"`, default `false`).
- `CustomCacheDirectoryPath` (`String?`, key `"CustomCacheDirectoryPath"`, default `nil` → `~/Library/Caches/com.lulamov.BRAWPreview`):
  - Must be a non-empty absolute path other than `"/"` with no NUL bytes, standardized via `URL(fileURLWithPath:).standardizedFileURL.path`.
- `CacheAutoCleanDays` (`Int`, key `"CacheAutoCleanDays"`, default `30`):
  - Clamped to `0...3650` (`0` = Never / disabled). UI presets: `1`, `7`, `15`, `30` (Default), `60`, `90`, `0` (Never).

### 5.2. Cache Keys, Managed Formats, and Auto-Clean (`shared/CacheStore.swift`)

1. **Mode-Separated Cache Keys (`CacheKeyInput`):**
   - `.fullVideoPreview`: preserves the exact existing canonical input (`path\0size\0mtimeBits\0maxWidth[\0audio1]`) so previously cached proxies remain 100% valid.
   - `.videoPreview5s`: appends `\0mode=5s` (honors `maxWidth` and `includeAudio`).
   - `.scrubbingThumbnails`: appends `\0mode=scrub30` with `includeAudio = false` and configured `maxWidth`.
   - `.onlyThumbnails` (Spacebar HD still): appends `\0mode=still` with `maxWidth = 1920` and `includeAudio = false`.
2. **Managed Files Inside `<rootDirectory>/proxies/`:**
   - `<64-hex>.mp4` — final video proxy (Full, 5s, or 30-frame Scrubbing).
   - `<64-hex>.quick.mp4` — Stage 1 fast-start clip (Full and 5s modes).
   - `<64-hex>.still.jpg` — high-resolution JPEG still (`0.90` quality via `ImageIO`) for Spacebar preview in *Only Thumbnails* mode.
   - `.<64-hex>.<tag>.<uuid>.tmp` — atomic temporary files.
   - All foreign files and symlinks remain untouched by `stats()`, `evictIfNeeded()`, `evictExpiredEntries()`, and `clearManagedCache()`.
3. **Age-Based Auto-Clean (`evictExpiredEntries(olderThanDays:now:)`):**
   - No-op when `olderThanDays <= 0`.
   - When `olderThanDays > 0`, removes managed entries whose `contentModificationDate` is strictly older than `now - Double(olderThanDays) * 86_400`, plus stale `.<64-hex>.*.tmp` files older than 24 hours.
   - Cache hits (`existingProxy`, `existingQuickProxy`, `existingStillImage`) touch `modificationDate`, keeping actively used previews alive.
   - Triggered on `BRAWDServiceCore` startup, when cache settings change, and lazily at most once per hour after requests complete.
4. **Dynamic `CacheStore` & Safe Fallback:**
   - `BRAWDServiceCore` resolves `(rootDirectory, maxBytes)` dynamically from `CacheSettings`. If a configured custom folder is unreachable (e.g., an external drive was unplugged) and `<dir>/proxies` cannot be created/written, `BRAWDServiceCore` falls back at runtime to `~/Library/Caches/com.lulamov.BRAWPreview` and flags `usingFallbackCacheDirectory = true` in activity status.

### 5.3. Four Preview Creation Pipelines

1. **`onlyThumbnails`:**
   - Finder thumbnails (`ThumbnailProvider`) run normally (`scale=8` at ~10% duration) and **do not** schedule background prewarm.
   - Spacebar (`PreviewViewController`): `BRAWDServiceCore.startProxy` decodes a single high-resolution frame (`maxPixelSize = 1920`, ~10% duration) into `<key>.still.jpg` atomically and returns `ProxyStatus(state: .stillReady, stillImagePath: ..., previewMode: .onlyThumbnails)`. Quick Look renders the crisp static frame edge-to-edge without `AVPlayerView`.
2. **`scrubbingThumbnails`:**
   - Selects `N = min(30, totalFrames)` evenly distributed frame indices from `0` to `totalFrames - 1` (`0` when `N == 1`, `Int64((Double(i) * Double(totalFrames - 1) / Double(N - 1)).rounded())` when `N > 1`).
   - Encodes a silent H.264 `.mp4` at **`6.0 fps`** (30 frames = 5.0 s loop) with `maxKeyFrameInterval = 1` for instant scrubbing across all sampled moments.
   - Returns `ProxyStatus(state: .fullReady, fullProxyPath: ..., shouldLoopPlayback: true, previewMode: .scrubbingThumbnails)`. `ProxyPlayerContainer` observes `AVPlayerItemDidPlayToEndTime` and loops seamlessly back to `.zero` while preserving the native Quick Look scrub bar.
3. **`videoPreview5s`:**
   - Caps frame count to `min(totalFrames, max(1, Int64((5.0 * frameRate).rounded())))` (and caps optional AAC audio to the same 5-second window), reusing the two-stage pipelined encoder.
4. **`fullVideoPreview`:**
   - Existing full-clip two-stage pipelined H.264 (+ optional stereo AAC) proxy.
5. **Background Prewarm (`PrewarmScheduler`):**
   - Runs after `thumbnail(...)` only when `!isPaused && prewarmOnThumbnail && mode != .onlyThumbnails`, prewarming the artifact for the currently selected mode.

### 5.4. Option A Pause Semantics

- Calling `setPaused(true)` persists `PreviewCreationPaused = true`, cancels `PrewarmScheduler`, cancels all active foreground/background jobs in `BRAWDServiceCore` (discarding `.tmp` files), and broadcasts an activity notification.
- While paused:
  - `thumbnail(...)` never invokes the BRAW SDK; if a cached `.still.jpg` already exists for the clip it downscales/serves it, otherwise it immediately returns `previewCreationPaused` (`0` CPU/GPU).
  - `startProxy(...)` / `proxy(...)` serves existing cached artifacts for the active mode (or falls back to an existing `.still.jpg` if cached); on cache miss it immediately returns `ProxyStatus(state: .paused)` without calling `probe` or opening the SDK.
  - `PreviewViewController` checks pause/status and displays `"Preview creation is paused in the menu bar."` without spinning.

### 5.5. Cross-Sandbox Custom Cache Access (`FileHandleAssetResourceLoader`)

- Paths inside `~/Library/Caches/com.lulamov.BRAWPreview/` are opened directly by URL in `BRAWPreviewExtension`.
- For paths in a user-selected custom cache folder:
  - `BRAWDProtocol.openCachedFile(path:reply:)` verifies that `path` is a managed regular file strictly inside the active `CacheStore.rootDirectory` and returns a read-only `FileHandle` + byte length.
  - `.still.jpg` bytes are read from the `FileHandle` into `NSImage(data:)`.
  - `.mp4` files are played via `FileHandleAssetResourceLoader` (`AVAssetResourceLoaderDelegate` serving `brawcache://proxy/<id>.mp4` with `pread` byte-range reads, `UTType.mpeg4Movie`, and `isByteRangeAccessSupported = true`).

### 5.6. Menu Bar Controller & Preferences Window (`app/`)

- `app/Info.plist` sets `LSUIElement = true`.
- `MenuBarController` (`NSApplicationDelegate` + `NSStatusItem`) renders a template SF Symbol icon (`film` when idle, `film.stack.fill` when actively decoding in background, `pause.circle` when paused).
- Listens to `DistributedNotificationCenter` (`com.lulamov.BRAWPreview.activityDidChange`) and polls `activityStatus` every `250 ms` **only** while `activeJobCount > 0` (0% idle CPU).
- Menu bar items (English):
  - Status line (`BRAWD: Idle` / `Rendering: <clip> (45%)` / `Paused (Cache Only)`)
  - `✓ Enable Preview Creation` (toggles pause immediately)
  - `Preview Mode` submenu (`Only Thumbnails`, `Scrubbing Thumbnails`, `5s Video Preview`, `Full Video Preview`)
  - `Cache: <size> (<count> items)` + `Clean Cache Now`
  - `Preferences…` (`⌘,`)
  - `Quit MacBRAWPreview` (`⌘Q`)
- **Preferences Window** (`PreferencesView.swift`, 3 tabs in English: **Preview Creation**, **Cache**, **Service & Diagnostics**) implements all controls specified in Section 2.
