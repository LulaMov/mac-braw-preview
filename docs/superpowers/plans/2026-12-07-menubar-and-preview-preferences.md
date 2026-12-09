# Menu Bar & Preview Preferences Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn `MacBRAWPreview` into an English-language macOS menu bar utility that shows background `BRAWD` activity, pauses preview creation on demand (Option A: 0 CPU/GPU, cache-only), and provides a Preferences window with 4 preview creation modes (*Only Thumbnails*, *Scrubbing Thumbnails*, *5s Video Preview*, *Full Video Preview*), custom cache folder selection, automatic cache cleanup (default 30 days), and manual cache cleanup.

**Architecture:** `BRAWDServiceCore` centralizes the 4 preview modes, pause state (with immediate cancellation of in-flight jobs), dynamic `CacheStore` resolution, age-based auto-clean, cross-sandbox `FileHandle` delivery for custom cache directories, and `DistributedNotificationCenter` activity broadcasts. `BRAWPreviewExtension` renders high-resolution static frames (*Only Thumbnails*), seamlessly looping 30-frame MP4 overviews (*Scrubbing Thumbnails*), 5-second proxies, or full proxies — streaming via `FileHandleAssetResourceLoader` (`pread`) whenever the cache directory is outside `~/Library/Caches/com.lulamov.BRAWPreview/`. `MacBRAWPreview.app` runs as an `LSUIElement` menu bar agent (`NSStatusItem`) that polls progress only while `BRAWD` is active and hosts a 3-tab SwiftUI Preferences window.

**Tech Stack:** Swift 6 (`ObservableObject` / AppKit `NSStatusItem` / SwiftUI), AVFoundation / VideoToolbox / ImageIO, NSXPCConnection, `swift-testing` (`Package.swift` + `MacBRAWPreview.xcodeproj`).

**Spec:** `docs/superpowers/specs/2026-12-07-menubar-and-preview-preferences-design.md`

## Global Constraints

- Minimum deployment target: macOS 15.0; Swift 6 language mode (`ObservableObject` + `@Published`, not `@Observable`, so CLT `swiftc -typecheck` succeeds without macro plugins).
- Zero external build or runtime dependencies (no Homebrew, no `ffmpeg`, no private SPI such as private `libsandbox` functions).
- Dual build graph: every new file under `shared/` must be added to all 5 targets in `MacBRAWPreview.xcodeproj/project.pbxproj` (`MacBRAWPreview`, `BRAWPreviewExtension`, `BRAWThumbnailExtension`, `BRAWD`, `MacBRAWPreviewTests`); every new file under `tests/` must be added to `MacBRAWPreviewTests`; every new file under `app/` must be added to `MacBRAWPreview`.
- Never delete unknown files or follow symlinks outside `<cacheRoot>/proxies/`; only regular files matching `<64-lower-hex>.(mp4|quick.mp4|still.jpg)` (and stale `.<64-lower-hex>.*.tmp`) are managed.
- All user-facing UI strings (menu bar, Preferences window, Quick Look preview overlay/messages, service & extension status labels) and documentation must be in **English**.
- Per `AGENTS.md`, **do not** run `git init`, `git commit`, or copy/install to `/Applications` unless explicitly requested by the user.

## Review Focus

1. **Short clips (`frameCount < 30`, including 1-frame and 4-frame clips) in *Scrubbing Thumbnails* and *5s Video Preview*:** `scrubbingFrameIndices` must return `1...min(30, totalFrames)` monotonically non-decreasing valid indices without division-by-zero or out-of-bounds reads, and *5s Video Preview* must clamp frame count to `1...totalFrames` (covered in Task 2 & Task 4 tests).
2. **Custom cache folder containing unrelated user files/symlinks or pointing to an unplugged external volume:** `CacheStore` must ignore all non-managed files during `stats()`, `evictExpiredEntries()`, and `clearManagedCache()`, reject `"/"` or relative paths in settings, and fall back safely at runtime to `~/Library/Caches/com.lulamov.BRAWPreview` if a custom folder becomes unwritable (covered in Task 1, Task 2 & Task 4 tests).
3. **Pausing preview creation mid-encode (Option A):** `setPaused(true)` must cancel active foreground and prewarm jobs immediately (leaving zero `.tmp` files), still return already-cached previews on `startProxy`/`proxy`, return `ProxyStatus(state: .paused)` with zero decoder calls on cache miss, and return `previewCreationPaused` on uncached `thumbnail` requests (covered in Task 4 tests).
4. **Cross-sandbox `openCachedFile` path-traversal attempt or out-of-bounds byte-range read:** `openCachedFile` must reject paths outside the active `CacheStore.rootDirectory` or non-managed filenames, and `FileHandleAssetResourceLoader` must clamp `pread` to EOF and make a real H.264 `.mp4` playable in `AVURLAsset` (covered in Task 3 & Task 4 tests).
5. **Backward-compatible cache keys on upgrade:** `.fullVideoPreview` must keep the exact SHA-256 digest from Round 5 while `.videoPreview5s`, `.scrubbingThumbnails`, and `.onlyThumbnails` produce distinct keys so switching modes never serves the wrong preview (covered in Task 2 tests).

---

### Task 1: Preview Creation Modes & Extended Cache Settings (`CacheSettings`)

**Files:**
- Modify: `shared/CacheSettings.swift`
- Test: `tests/CacheSettingsTests.swift`

**Interfaces:**
- Produces:
  - `public enum PreviewCreationMode: String, CaseIterable, Codable, Equatable, Sendable` with cases `.onlyThumbnails = "only_thumbnails"`, `.scrubbingThumbnails = "scrubbing_thumbnails"`, `.videoPreview5s = "video_preview_5s"`, `.fullVideoPreview = "full"`, plus `displayTitle: String`, `displayDescription: String`, `supportsProxyResolution: Bool`, `supportsAudio: Bool`, `supportsPrewarm: Bool`
  - `CacheSettings.previewModeKey`, `defaultPreviewMode` (`.fullVideoPreview`), `loadPreviewMode(from:)`, `savePreviewMode(_:to:)`
  - `CacheSettings.previewPausedKey`, `defaultPreviewPaused` (`false`), `loadPreviewPaused(from:)`, `savePreviewPaused(_:to:)`
  - `CacheSettings.customCacheDirectoryKey`, `normalizedCustomCacheDirectoryPath(_: String?) -> String?`, `loadCustomCacheDirectoryURL(from:) -> URL?`, `saveCustomCacheDirectoryPath(_: String?, to:)`
  - `CacheSettings.autoCleanDaysKey`, `defaultAutoCleanDays` (`30`), `autoCleanDayPresets` (`[1, 7, 15, 30, 60, 90, 0]`), `clampedAutoCleanDays(_: Int) -> Int` (`0...3650`), `loadAutoCleanDays(from:) -> Int`, `saveAutoCleanDays(_: Int, to:)`

- [ ] **Step 1: Write the failing unit tests in `tests/CacheSettingsTests.swift`**

Add tests covering:
- `PreviewCreationMode` default (`.fullVideoPreview`), persistence of all 4 modes, unknown raw value fallback to `.fullVideoPreview`, and capability flags (`onlyThumbnails` → `supportsProxyResolution == false`, `supportsAudio == false`, `supportsPrewarm == false`; `scrubbingThumbnails` → `supportsProxyResolution == true`, `supportsAudio == false`, `supportsPrewarm == true`; `videoPreview5s` & `fullVideoPreview` → all `true`).
- `PreviewCreationPaused` default (`false`) and round-trip persistence.
- `CacheAutoCleanDays` default (`30`), `0` (Never) preservation, negative clamp to `0`, `>3650` clamp to `3650`, and persistence.
- `normalizedCustomCacheDirectoryPath` rejecting `nil`, `""`, `"   "`, `"relative/cache"`, `"/"`, and strings containing `"\0"`, while standardizing `"/Volumes/FastSSD/BRAWCache/../BRAWCache/"` to `"/Volumes/FastSSD/BRAWCache"`.

- [ ] **Step 2: Run SwiftPM tests to verify RED failure**

Run: `./scripts/test.sh --skip-xcode`
Expected: FAIL with missing `PreviewCreationMode` and new `CacheSettings` symbols.

- [ ] **Step 3: Implement `PreviewCreationMode` and new `CacheSettings` properties/methods in `shared/CacheSettings.swift`**

Use the exact English titles and descriptions:
- `.onlyThumbnails`: `"Only Thumbnails"` — `"Creates only the Finder video thumbnail; pressing Space shows a single high-resolution frame."`
- `.scrubbingThumbnails`: `"Scrubbing Thumbnails"` — `"Extracts 30 frames across the full video duration and loops them when pressing Space."`
- `.videoPreview5s`: `"5s Video Preview"` — `"Generates a video preview of only the first 5 seconds."`
- `.fullVideoPreview`: `"Full Video Preview"` — `"Creates a full-length proxy video for Quick Look preview."`

- [ ] **Step 4: Run SwiftPM tests to verify GREEN**

Run: `./scripts/test.sh --skip-xcode`
Expected: PASS (all existing + new `CacheSettingsTests` pass).

---

### Task 2: Mode-Scoped Cache Keys, HD Still Storage, Auto-Clean TTL & 30-Frame/5s Encoders

**Files:**
- Modify: `shared/CacheStore.swift`
- Modify: `shared/DecoderBridge.swift`
- Modify: `shared/H264ProxyEncoder.swift`
- Modify: `xpc/RealBRAWDecoder.swift`
- Test: `tests/CacheStoreTests.swift`
- Test: `tests/DecoderBridgeTests.swift`

**Interfaces:**
- Consumes: `PreviewCreationMode` from Task 1.
- Produces:
  - `CacheKeyInput.init(path:fileSize:modificationTime:maxWidth:includeAudio:mode:)` (default `mode: PreviewCreationMode = .fullVideoPreview`)
  - `CacheStore.makeKey(forFileAt:maxWidth:includeAudio:mode:fileManager:)` and `CacheStore.makeKey(forPath:fileDescriptor:maxWidth:includeAudio:mode:)`
  - `CacheStore.stillImageURL(forKey:) throws -> URL` (`<key>.still.jpg`), `existingStillImage(forKey:) -> URL?`, `storeStillImageAtomically(forKey:writer:) throws -> URL`, `isManagedCacheFile(_ url: URL) -> Bool`
  - `CacheStore.evictExpiredEntries(olderThanDays: Int, now: Date = Date()) throws -> Int`
  - `CacheStore.isInsideDefaultSandboxCache(_ url: URL, fileManager: FileManager = .default) -> Bool`
  - `DecodedFrame.encodeJPEG(quality: Double = 0.90) throws -> Data`
  - `DecoderBridge.scrubbingFrameIndices(totalFrames: Int64, maxSamples: Int = 30) -> [Int64]`
  - `DecoderBridge.preview5sFrameCount(totalFrames: Int64, frameRate: Double) -> Int64`
  - `DecoderBridge.stillPreviewJPEG(source: BRAWInputSource, maxPixelSize: Int = 1920) throws -> Data`
  - `H264ProxyEncoder.scrubbingLoopFrameRate: Double = 6.0` and optional `maxKeyFrameInterval: Int? = nil` on `H264ProxyEncoder.encodeTwoStageMP4FromRawBuffers(...)` / `encodeMP4FromRawBuffers(...)`
  - `BRAWDecoding` / `DecoderBridge` / `RealBRAWDecoder`:
    - `encodeTwoStageProxyMP4(source:maxWidth:includeAudio:maxFrames:fullOutputURL:quickOutputURL:onQuickReady:onProgress:isCancelled:) throws` (default `maxFrames: Int64? = nil`)
    - `encodeScrubbingProxyMP4(source:maxWidth:outputURL:onProgress:isCancelled:) throws`

- [ ] **Step 1: Write failing tests in `tests/CacheStoreTests.swift` and `tests/DecoderBridgeTests.swift`**

Pin tests for:
1. Backward compatibility: `CacheKeyInput(..., mode: .fullVideoPreview)` matches the exact digest of `CacheKeyInput(...)` without `mode`, whereas `.videoPreview5s`, `.scrubbingThumbnails`, and `.onlyThumbnails` each produce distinct 64-hex keys.
2. Still image storage: `storeStillImageAtomically` writes `<key>.still.jpg`, counts in `stats()`, touches mtime on `existingStillImage`, participates in LRU eviction and `clearManagedCache()`, and `isManagedCacheFile` rejects symlinks, foreign files, and paths outside `rootDirectory`.
3. Auto-clean TTL (`evictExpiredEntries(olderThanDays: 30, now:)`): removes `.mp4`, `.quick.mp4`, and `.still.jpg` older than 30 days + orphan `.<key>.full.uuid.tmp` older than 24h; keeps entries touched within 30 days; leaves foreign user files untouched; does nothing when `olderThanDays == 0`.
4. `scrubbingFrameIndices`: `totalFrames <= 0` → `[]`; `totalFrames == 1` → `[0]`; `totalFrames == 4` → `[0, 1, 2, 3]`; `totalFrames == 300, maxSamples == 30` → 30 indices starting at `0`, ending at `299`, strictly increasing.
5. `preview5sFrameCount`: `24 fps, 262 frames` → `120`; `24 fps, 4 frames` → `4`; invalid/zero fps falls back safely to `min(totalFrames, 120)`.
6. `DecodedFrame.encodeJPEG(quality: 0.90)` produces valid JPEG (`0xFF 0xD8 0xFF`) decodable by `CGImageSource`, and `encodeScrubbingProxyMP4` produces a playable silent H.264 `.mp4` with frame count `min(30, totalFrames)` at `6.0 fps`.

- [ ] **Step 2: Run SwiftPM tests to verify RED failure**

Run: `./scripts/test.sh --skip-xcode`
Expected: FAIL on missing methods in `CacheStore`, `DecodedFrame`, and `DecoderBridge`.

- [ ] **Step 3: Implement `CacheStore`, `DecoderBridge`, `H264ProxyEncoder`, and `RealBRAWDecoder` extensions**

Key details:
- In `CacheStore.makeKey(for:)`: append `""` for `.fullVideoPreview`, `"\0mode=5s"` for `.videoPreview5s`, `"\0mode=scrub30"` for `.scrubbingThumbnails`, and `"\0mode=still"` for `.onlyThumbnails`.
- In `H264ProxyEncoder.makeWriterPipeline`: if `maxKeyFrameInterval` is provided (e.g. `1` for scrubbing), set `AVVideoMaxKeyFrameIntervalKey: interval` in `AVVideoCompressionPropertiesKey`.
- In `RealBRAWDecoder.encodeTwoStageProxyMP4`: compute `effectiveFrameCount = min(info.frame_count, maxFrames ?? info.frame_count)` (clamped `>= 1`) and pass `effectiveFrameCount` to `ProxyStatus.quickStartFrameCount` and `H264ProxyEncoder.encodeTwoStageMP4FromRawBuffers` (which automatically caps audio samples to `Double(effectiveFrameCount) / frameRate`).
- In `RealBRAWDecoder.encodeScrubbingProxyMP4`: open clip at `targetScale` (probing at `scale=8` first), compute `indices = DecoderBridge.scrubbingFrameIndices(totalFrames: info.frame_count, maxSamples: 30)`, and call `H264ProxyEncoder.encodeTwoStageMP4FromRawBuffers` with `frameRate: H264ProxyEncoder.scrubbingLoopFrameRate` (`6.0`), `frameCount: Int64(indices.count)`, `audioSource: nil`, `maxKeyFrameInterval: 1`, streaming `braw_read_frame(clip, indices[Int(i)], ...)`. Provide default `BRAWDecoding.encodeScrubbingProxyMP4` using `decodeRGBAFrame` so `FakeDecoder`/mock decoders in tests execute the exact same encoder path.

- [ ] **Step 4: Run SwiftPM tests to verify GREEN**

Run: `./scripts/test.sh --skip-xcode`
Expected: PASS.

---

### Task 3: Cross-Sandbox Byte-Range Asset Loader (`FileHandleAssetResourceLoader`)

**Files:**
- Create: `shared/FileHandleAssetResourceLoader.swift`
- Create: `tests/FileHandleAssetResourceLoaderTests.swift`
- Modify: `MacBRAWPreview.xcodeproj/project.pbxproj`

**Interfaces:**
- Consumes: `OwnedFileDescriptor` from `shared/DecoderBridge.swift`, `H264ProxyEncoder` (in tests).
- Produces:
  - `public final class FileHandleAssetResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable`
    - `public init(ownedFD: OwnedFileDescriptor, fileSize: Int64, contentType: String = UTType.mpeg4Movie.identifier)`
    - `public static func makePlayableAsset(ownedFD: OwnedFileDescriptor, fileSize: Int64) -> (asset: AVURLAsset, loader: FileHandleAssetResourceLoader)`

- [ ] **Step 1: Create `tests/FileHandleAssetResourceLoaderTests.swift` with failing test**

Encode a real 6-frame `320×180` H.264 `.mp4` via `H264ProxyEncoder.encodeMP4`, open an `OwnedFileDescriptor` (`O_RDONLY`), unlink or `chmod 0000` its parent directory so path-based access is impossible, construct `(asset, loader) = FileHandleAssetResourceLoader.makePlayableAsset(ownedFD:fileSize:)`, and assert:
- `try await asset.load(.isPlayable) == true`
- `try await asset.loadTracks(withMediaType: .video).count == 1`
- `AVAssetImageGenerator(asset: asset)` decodes a `CGImage` (`320×180`) at `.zero` without error, and out-of-range byte requests clamp cleanly to `fileSize`.

- [ ] **Step 2: Run SwiftPM tests to verify RED failure**

Run: `./scripts/test.sh --skip-xcode`
Expected: FAIL (`Cannot find 'FileHandleAssetResourceLoader' in scope`).

- [ ] **Step 3: Implement `shared/FileHandleAssetResourceLoader.swift` and register both files in `MacBRAWPreview.xcodeproj/project.pbxproj`**

Implementation notes:
- Use a dedicated serial `DispatchQueue(label: "com.lulamov.BRAWPreview.assetLoader", qos: .userInitiated)` passed to `asset.resourceLoader.setDelegate(loader, queue: loaderQueue)`.
- Custom URL: `URL(string: "brawcache://proxy/\(UUID().uuidString).mp4")!`.
- Fill `loadingRequest.contentInformationRequest` (`contentType`, `contentLength = fileSize`, `isByteRangeAccessSupported = true`).
- Serve `loadingRequest.dataRequest` in chunks (e.g. `256 KiB`) via `Darwin.pread(ownedFD.rawValue, ...)`, respecting `requestsAllDataToEndOfResource`, clamping to `max(0, fileSize - startOffset)`, calling `dataRequest.respond(with:)` and `loadingRequest.finishLoading()`.

- [ ] **Step 4: Run SwiftPM tests and validate `project.pbxproj` syntax**

Run: `plutil -lint MacBRAWPreview.xcodeproj/project.pbxproj && ./scripts/test.sh --skip-xcode`
Expected: `MacBRAWPreview.xcodeproj/project.pbxproj: OK` and all tests PASS.

---

### Task 4: `BRAWD` 4-Mode Orchestration, Option A Pause, Dynamic Cache & Activity Telemetry

**Files:**
- Modify: `shared/ProxyStatus.swift`
- Modify: `shared/BRAWDProtocol.swift`
- Modify: `shared/BRAWDServiceCore.swift`
- Modify: `shared/BRAWDClient.swift`
- Test: `tests/BRAWDServiceCoreTests.swift`

**Interfaces:**
- Consumes: Tasks 1–3 (`PreviewCreationMode`, `CacheSettings`, `CacheStore` extensions, `DecoderBridge` 4-mode methods).
- Produces:
  - `ProxyState` cases `.stillReady = "still_ready"` and `.paused = "paused"`
  - `ProxyStatus` fields: `stillImagePath: String?`, `shouldLoopPlayback: Bool`, `previewMode: PreviewCreationMode`, `isOutsideDefaultSandboxCache: Bool`
  - `public struct BRAWDActivityStatus: Codable, Equatable, Sendable` (`isPaused: Bool`, `activeJobCount: Int`, `currentFileName: String?`, `currentOperation: String?`, `progress: Double?`, `previewMode: PreviewCreationMode`, `cacheDirectoryPath: String`, `usingFallbackCacheDirectory: Bool`)
  - `public struct BRAWDCacheOverview: Codable, Equatable, Sendable` (`directoryPath: String`, `usingFallbackDirectory: Bool`, `totalManagedBytes: Int64`, `entryCount: Int`, `maxBytes: Int64`, `autoCleanDays: Int`)
  - `BRAWDConstants.activityNotificationName = "com.lulamov.BRAWPreview.activityDidChange"` and `BRAWDErrorCode.previewCreationPaused = 10`
  - `BRAWDProtocol` & `BRAWDClient` additions:
    - `activityStatus(reply:)` / `client.activityStatus() async throws -> BRAWDActivityStatus`
    - `setPaused(_ paused: Bool, reply:)` / `client.setPaused(_ paused: Bool) async throws -> BRAWDActivityStatus`
    - `openCachedFile(path: String, reply: @escaping @Sendable (FileHandle?, Int64, NSError?) -> Void)` / `client.openCachedFile(path: String) async throws -> (handle: FileHandle, byteLength: Int64)`
    - `cacheOverview(reply:)` / `client.cacheOverview() async throws -> BRAWDCacheOverview`
    - `clearCache(reply:)` / `client.clearCache() async throws -> BRAWDCacheOverview`
    - `applyCacheConfiguration(customDirectoryPath: String?, maxBytes: Int64, autoCleanDays: Int, reply:)` / `client.applyCacheConfiguration(...) async throws -> BRAWDCacheOverview`

- [ ] **Step 1: Write failing tests in `tests/BRAWDServiceCoreTests.swift`**

Add tests pinning:
1. **All 4 modes end-to-end through `BRAWDServiceCore.startProxy`:**
   - `.onlyThumbnails`: creates `<key>.still.jpg`, returns `.stillReady` with `stillImagePath`, schedules **zero** prewarm jobs on `thumbnail(...)`.
   - `.scrubbingThumbnails`: encodes `<key>.mp4` with `<= 30` frames, returns `.fullReady` with `shouldLoopPlayback == true`.
   - `.videoPreview5s`: caps encoded clip to 5 seconds (`120` frames @ `24 fps` on a `240`-frame source) under a distinct cache key from `.fullVideoPreview`.
   - `.fullVideoPreview`: encodes all `240` frames.
2. **Option A Pause (`setPaused(true)`):**
   - Cancels an active slow encode job mid-flight (zero `.tmp` left behind).
   - Serves already-cached `.mp4` (in video modes) and `.still.jpg` (in `onlyThumbnails`) on `startProxy` with **zero** new decoder calls.
   - Returns `ProxyStatus(state: .paused)` on uncached `startProxy` with **zero** `probe`/decode calls, and returns error code `BRAWDErrorCode.previewCreationPaused` on uncached `thumbnail(...)`.
3. **Custom cache folder + `openCachedFile` security:**
   - `applyCacheConfiguration` switches `BRAWDServiceCore` to a new temp directory dynamically, validates write access to `<dir>/proxies/`, runs `evictExpiredEntries`, and reports `isOutsideDefaultSandboxCache == true`.
   - `openCachedFile` returns a readable `FileHandle` + exact size for a managed `<key>.mp4` or `<key>.still.jpg` inside the active cache root, and **rejects** any path outside the cache root or any non-managed filename (e.g. `secret.txt` inside `proxies/`).
   - Unwritable custom directory configured in defaults falls back safely at runtime to the default cache store with `usingFallbackCacheDirectory == true`.
4. **Activity telemetry:** `activeJobCount` rises to `>= 1` with `currentFileName` during an active decode and returns to `0` upon completion.

- [ ] **Step 2: Run SwiftPM tests to verify RED failure**

Run: `./scripts/test.sh --skip-xcode`
Expected: FAIL on missing protocol/status symbols.

- [ ] **Step 3: Implement `ProxyStatus`, `BRAWDProtocol`, `BRAWDServiceCore`, and `BRAWDClient` updates**

Key details:
- Keep optional provider closures on `BRAWDServiceCore.init` (defaulting to `UserDefaults(suiteName: CacheSettings.suiteName)`) so unit tests remain isolated from host user defaults while production `BRAWD` reads live shared settings dynamically!
- Post `DistributedNotificationCenter.default().postNotificationName(.init(BRAWDConstants.activityNotificationName), object: nil, userInfo: nil, deliverImmediately: true)` whenever `activeJobCount` transitions `0 ↔ >0`, `isPaused` changes, or a job finishes (suppressing notification posting when `postDistributedNotifications: Bool = false` in isolated unit tests if desired, or posting safely).
- Run lazy auto-clean (`evictExpiredEntries`) on `init`, in `applyCacheConfiguration`, and at most once per hour after jobs complete.

- [ ] **Step 4: Run SwiftPM tests to verify GREEN**

Run: `./scripts/test.sh --skip-xcode`
Expected: PASS.

---

### Task 5: Quick Look Extensions — English UI, HD Still, Looping Scrub, Pause & Custom Cache Playback

**Files:**
- Modify: `shared/ExtensionDiscovery.swift`
- Modify: `shared/BRAWDServiceManager.swift`
- Modify: `extensions/preview/PreviewViewController.swift`

**Interfaces:**
- Consumes: Tasks 1–4 (`ProxyStatus`, `BRAWDClient.openCachedFile`, `FileHandleAssetResourceLoader`).
- Produces: English display strings across `ExtensionRegistrationState`, `BRAWDServiceState`, `BRAWDServiceManagerError`, and `PreviewViewController`, plus Quick Look rendering for `.stillReady`, `.paused`, `shouldLoopPlayback`, and `isOutsideDefaultSandboxCache`.

- [ ] **Step 1: Update `ExtensionDiscovery.swift` and `BRAWDServiceManager.swift` user-facing strings to English**

Exact labels:
- `ExtensionRegistrationState.displayLabel`: `.enabled` → `"Enabled"`, `.registered` → `"Registered"`, `.disabled` → `"Disabled"`, `.superseded` → `"Superseded"`, `.notRegistered` → `"Not Registered"`.
- `BRAWDServiceState.displayLabel`: `.loaded(let pid)` → `pid != nil ? "Running (PID \(pid!))" : "Installed (On Demand)"`, `.outdatedBinary` → `"Outdated Binary Path"`, `.notLoaded` → `"Not Installed"`, `.binaryMissing` → `"Binary Missing"`.
- `BRAWDServiceManagerError.errorDescription`: clear English messages.

- [ ] **Step 2: Update `extensions/preview/PreviewViewController.swift` for all 4 modes, pause, loop, custom cache, and English copy**

Exact behavior in `PreviewViewController`:
- Replace all Portuguese status/progress strings with English:
  - `"Loading first frame…"`, `"Preparing preview…"`, `"Preparing full preview \(pct)%"`, `"Generating H.264 proxy (\(pct)%)…"`, `"Generating initial seconds…"`, `"Proxy ready."`, `"Preview creation is paused in the menu bar."`, `"Timed out waiting for preview."`.
- Add `@Published var staticPreviewImage: NSImage?` and `@Published var shouldLoopVideo: Bool = false` on `PreviewDisplayState`, plus `activeResourceLoader: FileHandleAssetResourceLoader?` retention while playing a custom-cache `.mp4`!
- Add `@Published var activePlayerItemSource: ProxyPlaybackSource?` (either `.directURL(URL)` or `.streamedAsset(AVURLAsset, FileHandleAssetResourceLoader, id: String)`) on `PreviewDisplayState`:
  - When `status.isOutsideDefaultSandboxCache == false`: load directly from `URL(fileURLWithPath:)` as today.
  - When `status.isOutsideDefaultSandboxCache == true`: call `client.openCachedFile(path:)`, duplicate into `OwnedFileDescriptor`, build `(asset, loader) = FileHandleAssetResourceLoader.makePlayableAsset(ownedFD:fileSize:)`, verify `playableTrackInfo(asset:)` for sizing/audio, and pass `.streamedAsset` to `ProxyPlayerContainer`.
- In `ProxyPlayerContainer`: when `shouldLoop == true`, register a `NotificationCenter` observer for `.AVPlayerItemDidPlayToEndTime` on `player.currentItem` that seeks to `.zero` (`toleranceBefore: .zero, toleranceAfter: .zero`) and calls `player.play()`, removing the observer cleanly on item replacement and `dismantleNSView`.
- When `status.state == .stillReady`: load `NSImage` (directly from `stillImagePath` or via `openCachedFile` when `isOutsideDefaultSandboxCache`), update `preferredContentSize` from the image pixel dimensions, set `staticPreviewImage`, `isLoading = false`, and render the image edge-to-edge (`aspectRatio(contentMode: .fit)`) with no center loading card!
- When `status.state == .paused`: cancel thumbnail/probe work if uncached, set `isLoading = false`, `statusMessage = "Preview creation is paused in the menu bar."`.

- [ ] **Step 3: Build all targets with `./scripts/build.sh` and run full test suite `./scripts/test.sh` to verify compilation & tests**

Run: `./scripts/build.sh && ./scripts/test.sh`
Expected: `** BUILD SUCCEEDED **` and `** TEST SUCCEEDED **`.

---

### Task 6: Menu Bar Background Agent & English Preferences Window (`app/`)

**Files:**
- Create: `shared/MenuBarStatusFormatter.swift`
- Modify: `app/Info.plist`
- Modify: `app/MacBRAWPreviewApp.swift`
- Create: `app/MenuBarController.swift`
- Create: `app/PreferencesViewModel.swift`
- Create: `app/PreferencesView.swift`
- Delete or empty-retire: `app/OnboardingView.swift`, `app/OnboardingViewModel.swift` (remove references from `MacBRAWPreview.xcodeproj/project.pbxproj` and replace with `MenuBarController.swift`, `PreferencesViewModel.swift`, `PreferencesView.swift`)
- Modify: `MacBRAWPreview.xcodeproj/project.pbxproj`
- Create: `tests/MenuBarPresentationTests.swift` (pure formatting/presentation logic for menu bar titles, icon selection, and status strings)

**Interfaces:**
- Consumes: Tasks 1–5 (`CacheSettings`, `PreviewCreationMode`, `BRAWDClient`, `BRAWDActivityStatus`, `BRAWDCacheOverview`, `BRAWDServiceManager`, `ExtensionDiscovery`).
- Produces:
  - `public enum MenuBarStatusFormatter` in `shared/MenuBarStatusFormatter.swift` tested by `tests/MenuBarPresentationTests.swift`: pure functions mapping `BRAWDActivityStatus` + `BRAWDCacheOverview` → SF Symbol name (`"film"`, `"film.stack.fill"`, `"pause.circle"`), status menu title (`"Status: Idle"`, `"Rendering: C005.braw (42%)"`, `"Status: Paused (Cache Only)"`), and cache summary line (`"Cache: 1.42 GB (18 items)"`).
  - `MenuBarController` (`@MainActor final class MenuBarController: NSObject, NSApplicationDelegate, NSMenuDelegate`)
  - `PreferencesViewModel` (`@MainActor final class PreferencesViewModel: ObservableObject`)
  - `PreferencesView` (`struct PreferencesView: View`)

- [ ] **Step 1: Write failing unit tests for `MenuBarStatusFormatter` in `tests/MenuBarPresentationTests.swift`**

Verify pure formatting for:
- Idle state (`isPaused: false, activeJobCount: 0`) → symbol `"film"`, status `"Status: Idle"`.
- Active state with progress (`activeJobCount: 1, currentFileName: "C005.braw", progress: 0.42`) → symbol `"film.stack.fill"`, status `"Rendering: C005.braw (42%)"`.
- Active state without progress (e.g. thumbnail/still) → `"Processing: C005.braw"`.
- Paused state (`isPaused: true`) → symbol `"pause.circle"`, status `"Status: Paused (Cache Only)"`.
- Fallback cache directory warning indicator when `usingFallbackCacheDirectory == true`.

- [ ] **Step 2: Run SwiftPM tests to verify RED failure, then implement `MenuBarStatusFormatter` to reach GREEN**

Run: `./scripts/test.sh --skip-xcode`
Expected: RED before adding `MenuBarStatusFormatter`, GREEN after.

- [ ] **Step 3: Implement `PreferencesViewModel.swift`, `PreferencesView.swift`, `MenuBarController.swift`, `MacBRAWPreviewApp.swift`, `app/Info.plist`, and update `project.pbxproj`**

Exact UI requirements (all in English):
1. `app/Info.plist`: add `<key>LSUIElement</key><true/>`.
2. `MacBRAWPreviewApp.swift`: uses `@NSApplicationDelegateAdaptor(MenuBarController.self) private var appDelegate` and a lightweight `Settings { EmptyView() }` scene so SwiftUI never opens an unwanted Dock window on launch.
3. `MenuBarController.swift`:
   - Configures `NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)` with template SF Symbol image + subtle active badge when `activeJobCount > 0`.
   - Subscribes to `DistributedNotificationCenter` (`BRAWDConstants.activityNotificationName`); runs a `250 ms` `Task` refresh loop **only** while `activeJobCount > 0` (stops as soon as `activeJobCount == 0`). Also refreshes cache overview whenever the user opens the menu (`menuWillOpen(_:)`).
   - Menu items:
     - Disabled status row (`Status: Idle` / `Rendering: …` / `Status: Paused (Cache Only)`)
     - `Enable Preview Creation` (`state = isPaused ? .off : .on`, action toggles `setPaused(!isPaused)`)
     - Separator
     - `Preview Creation` submenu with radio checkmarks for `Only Thumbnails`, `Scrubbing Thumbnails`, `5s Video Preview`, `Full Video Preview`
     - Disabled cache stats row (`Cache: …`) + `Clean Cache` item
     - Separator
     - `Preferences…` (`keyEquivalent: ","`) → opens/activates `NSWindow` hosting `PreferencesView(model: viewModel)` (`minSize: 620×520`, title `"MacBRAWPreview Preferences"`).
     - `Quit MacBRAWPreview` (`keyEquivalent: "q"`).
   - On launch, queries `BRAWDServiceManager.queryStatus()`: if `.notLoaded`, automatically opens the Preferences window on the **Service & Diagnostics** tab once so first-time users see how to install the service.
4. `PreferencesView.swift` (3 tabs via `TabView`):
   - **Tab 1: `Preview Creation`**
     - Selectable radio rows for all 4 modes with exact names & descriptions:
       - `Only Thumbnails`
       - `Scrubbing Thumbnails`
       - `5s Video Preview`
       - `Full Video Preview`
     - `Proxy & Playback Options` group:
       - `Max Proxy Resolution`: segmented picker `960 px (Fastest)`, `1280 px (Default)`, `1920 px (Full HD)` (disabled when `.onlyThumbnails`).
       - `Include stereo audio in video preview (AAC 16→2 downmix)` toggle (disabled unless `.videoPreview5s` or `.fullVideoPreview`).
       - `Prewarm preview in background when Finder requests a thumbnail` toggle (disabled when `.onlyThumbnails`).
   - **Tab 2: `Cache`**
     - `Preview Cache Folder`: monospaced path + `"Choose Folder…"` (`NSOpenPanel` directory chooser validated via `BRAWDClient.applyCacheConfiguration`), `"Reset to Default"`, and `"Reveal in Finder"`. Shows warning banner if `usingFallbackDirectory == true` or validation fails.
     - `Auto Clean Cache`: `Picker` with `1 Day` (`1`), `7 Days` (`7`), `15 Days` (`15`), `30 Days (Default)` (`30`), `60 Days` (`60`), `90 Days` (`90`), `Never` (`0`).
     - `Max Cache Size (GiB)`: numeric field + stepper + `"Apply"`.
     - `Cache Usage`: formatted byte count & item count + `"Clean Cache"` button.
   - **Tab 3: `Service & Diagnostics`**
     - English version of `BRAWD` service status (`Install / Update Service`, `Remove Service`), Quick Look extensions (`Open Extensions Settings`, `Refresh Status`), and BRAW clip diagnostic tester (`Test with File…`).

- [ ] **Step 4: Build Debug & Release and run the entire automated test suite**

Run: `./scripts/build.sh && ./scripts/test.sh`
Expected: `** BUILD SUCCEEDED **` and `** TEST SUCCEEDED **`.

---

### Task 7: Live Quick Look Verification & English Project Documentation

**Files:**
- Modify: `README.md`
- Modify: `docs/ARQUITETURA.md`
- Modify: `docs/DECISOES.md`
- Modify: `docs/VALIDACAO.md`
- Modify: `docs/PROGRESS.md`
- Modify: `docs/CONTINUE.md`

**Interfaces:**
- Consumes: Built `MacBRAWPreview.app`, `BRAWD`, and Quick Look extensions from Tasks 1–6.
- Produces: Empirically verified results for all 4 modes, pause toggle, custom cache directory, auto-clean, and menu bar utility, recorded in English documentation while preserving all unresolved upstream warnings/notes per `AGENTS.md`.

- [ ] **Step 1: Reinstall local `BRAWD` LaunchAgent from newly built `Debug` and `Release` bundles and verify end-to-end with real `.braw` clips**

Run live verification against `/Applications/Blackmagic RAW/Blackmagic RAW Speed Test.app/Contents/Resources/profile.braw` and `/path/to/sample-clip.braw`:
1. Verify universal `Release` build: `CONFIGURATION=Release ./scripts/build.sh` + `lipo -archs` + `codesign --verify --deep --strict`.
2. Verify all 4 modes via `BRAWD` + `qlmanage -p` / `qlmanage -t -x`:
   - `only_thumbnails`: produces `.still.jpg` (<=1920 px), no `.mp4` created, Spacebar preview opens cleanly.
   - `scrubbing_thumbnails`: produces 30-frame `6.0 fps` (`5.00 s` on 262-frame clip, `4` frames `0.67 s` on 4-frame clip) silent H.264 `.mp4` verified with `ffprobe`.
   - `video_preview_5s`: produces capped 5s `.mp4`.
   - `full`: produces full `4.37 s` / `262`-frame `.mp4`.
3. Verify Option A Pause (`PreviewCreationPaused = true`): cached clip still opens immediately; uncached clip does zero decode (`0` new files created).
4. Verify Custom Cache Folder outside `~/Library/Caches/com.lulamov.BRAWPreview/` (e.g. a dedicated folder in `/tmp/braw-custom-cache-test`) with `qlmanage -p` playing through `FileHandleAssetResourceLoader`, then reset preferences back to clean defaults (`full`, unpaused, default cache folder, `30` days auto-clean).

- [ ] **Step 2: Update `README.md` and `docs/` (`ARQUITETURA.md`, `DECISOES.md`, `VALIDACAO.md`, `PROGRESS.md`, `CONTINUE.md`) in English**

Translate/update `README.md` and the architecture/decisions/progress/continue/validation docs into clear English (preserving every recorded technical decision, benchmark table, and unresolved upstream compiler warning note required by `AGENTS.md`).
