# Validation Log — mac-braw-preview

Record of **actual** executed commands and empirical outputs across development rounds.

## Environment Baseline (Round 0 — 2026-12-06)

| Item | Verified Result |
|---|---|
| macOS | `ProductVersion 27.2.1`, `arm64` |
| Xcode | `Xcode 27.2 (27B52)` at `/Applications/Xcode.app` (`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`) |
| Swift | `6.4.2 (swiftlang-6.4.2.1.9 clang-2100.4.1.1)` |
| Blackmagic RAW SDK | 6.0 (`60000.40.271`, universal `x86_64 arm64`) at `/Applications/Blackmagic RAW/Blackmagic RAW SDK` |
| Test clip 1 | `/Applications/Blackmagic RAW/Blackmagic RAW Speed Test.app/Contents/Resources/profile.braw` (4 frames, `4608×2592`, 60 fps, 16-ch 24-bit PCM) |
| Test clip 2 | `/path/to/sample-clip.braw` (262 frames, `4096×2160`, 60 fps, 2-ch PCM, 302 MB) |

---

## Summary of Rounds 1–5 (2026-12-06)

- **Round 1 (Native Decoder & Skeleton):**
  - `swift test` (`22/22` in 6 suites), `argparse-test.sh` ASan+UBSan (`9/9`), `c_api_test` (`20/20`), and bit-exact SHA-256 determinism verified on both `.braw` clips (`a1bc50b9...` at `scale=1`, `bb4459c5...` at `scale=8` on `profile.braw`; `6d935e80...` across all 262 frames of `C005.braw`).
  - Pre-existing upstream warnings in `decoder/src/argparse.cpp` (3 `-Wsign-compare`), `decoder/src/main.cpp` (1 `-Wc99-extensions`, 1 `-Wsign-compare`), and `decoder/src/braw.h` (1 `-Wunused-private-field` on `verbose`) documented and preserved without unnecessary upstream edits.
- **Round 2 (XPC Mach Fallback, H.264 VideoToolbox & Live Quick Look):**
  - `./scripts/build.sh` (`** BUILD SUCCEEDED **`) + `./scripts/test.sh` (`27/27` in `swift test` and `xcodebuild test`).
  - Verified `qlmanage -t -x -s 512` PNG thumbnails (`512×288` in `140.3 ms`, `512×270` in `100.9 ms`) and `qlmanage -p` playback via user LaunchAgent `com.lulamov.BRAWPreview.BRAWD`.
- **Round 3 (Two-Stage Atomic Fast-Start & Thumbnail Prewarm):**
  - Empirically proved `AVFragmentedAsset` freezes `AVPlayerItem` duration at `1.000 s` on macOS 27.2.1; adopted single-pass two-stage atomic `.quick.mp4` + `.mp4` pipelining (`35/35` tests).
  - Cold `3018_06011845_C005.braw` time-to-first-play dropped from `4,451 ms` to **`860.4 ms`** (`1,995 ms` full proxy, `0.41 ms` cache hit).
- **Round 4 (Aspect-Accurate Quick Look Sizing):**
  - `PreviewLayoutTests` (`7/7` → `42/42` total tests); live `qlmanage -p` window bounds measured via `CGWindowListCopyWindowInfo` matched exact `960×540` (`profile.braw`) and `960×506` (`C005.braw`) content areas with zero letterboxing.
- **Round 5 (TCC `FileHandle`/`braw_open_fd`, Stereo AAC `16→2` Downmix & Universal Release):**
  - Expanded `c_api_test` to **`41/41` assertions** (including `chmod 0000` directory FD decode and zero FD leaks) and Swift suite to **`53/53` tests** (`13` suites).
  - Verified live Quick Look inside TCC-protected `~/Library/CloudStorage/GoogleDrive-.../3018_06011845_C005.braw` with zero `System Policy: deny` messages, stereo AAC `48 kHz 2 ch` muxing (`625.1 ms` Stage 1 / `1.31 s` full on `C005.braw`), and universal `x86_64 arm64` `Release` binaries.

---

## Round 6 — Menu Bar Agent, Option A Pause, 4 Preview Modes, Custom Cache Folder & Auto-Clean (2026-12-07)

### 1. TDD Cycles (RED → GREEN)

- **Task 1 (`CacheSettingsTests` — `PreviewCreationMode`, `PreviewCreationPaused`, `CustomCacheDirectoryPath`, `CacheAutoCleanDays`):**
  - **RED:** `./scripts/test.sh --skip-xcode` failed compilation on missing `PreviewCreationMode` and `CacheSettings` methods.
  - **GREEN:** `57/57` SwiftPM tests + `9/9` `argparse` + `41/41` C API passed.
- **Task 2 (`CacheStoreTests` & `DecoderBridgeTests` — backward-compatible mode keys, `.still.jpg`, 30-day TTL auto-clean, 30-frame scrubbing & 5s cap):**
  - **RED:** `swift test` failed compilation on missing `mode:` key parameter, `storeStillImageAtomically`, `evictExpiredEntries`, `scrubbingFrameIndices`, and `encodeScrubbingProxyMP4`.
  - **GREEN:** `62/62` tests in 13 suites passed (`ffprobe`/`AVURLAsset` verified 30-frame `6.0 fps` = `5.0 s` scrubbing MP4 and capped `5s` MP4).
- **Task 3 (`FileHandleAssetResourceLoaderTests` — cross-sandbox `AVAssetResourceLoaderDelegate` over `pread`):**
  - **RED:** `swift test --filter FileHandleAssetResourceLoader` failed (`cannot find 'FileHandleAssetResourceLoader' in scope`).
  - **GREEN:** `1/1` passed in `0.333 s` — decoded a `320×180` H.264 frame via `AVAssetImageGenerator` from an `OwnedFileDescriptor` after setting its parent directory to `chmod 0000`.
- **Task 4 (`BRAWDServiceCoreTests` — 4 modes over XPC, Option A pause cancelling in-flight jobs, dynamic custom cache + `openCachedFile` guard & fallback):**
  - **RED:** `swift test --filter BRAWDServiceCore` failed on missing `ProxyState.stillReady`/`.paused`, `BRAWDActivityStatus`, and new XPC selectors.
  - **GREEN:** `15/15` tests across `BRAWDServiceCore`, `TCCFileHandle`, and `TwoStageProxy` passed in `1.619 s`.
- **Task 5 (`ExtensionDiscoveryTests` & `BRAWDServiceManagerTests` English UI labels + `PreviewViewController`):**
  - **RED:** `10` expectations failed against previous Portuguese labels (`"Ativada"`, `"Ativo (PID 41230)"`, etc.).
  - **GREEN:** `./scripts/build.sh` → `** BUILD SUCCEEDED **` and `4/4` tests passed (`0.003 s`).
- **Task 6 (`MenuBarPresentationTests` + `MenuBarController` / `PreferencesView` / `PreferencesViewModel`):**
  - **RED:** `swift test --filter MenuBarPresentation` failed (`cannot find 'MenuBarStatusFormatter' in scope`).
  - **GREEN:** `2/2` formatter tests passed (`0.080 s`), and full `./scripts/build.sh && ./scripts/test.sh` passed `68/68` tests across 15 suites.
- **Task 7 Empirical Fix (`cleansAVAssetWriterSandboxSidecarTempFiles` in `CacheStoreTests`):**
  - Discovered during live cache inspection that macOS `AVAssetWriter` creates `.<64-hex>.*.tmp.sb-<hash>` safe-save staging companions when cancelled mid-encode.
  - **RED:** `swift test --filter cleansAVAssetWriterSandboxSidecarTempFiles` failed (`2` issues: `.tmp.sb-*` remained after `discardTemporaryFile` and `clearManagedCache`).
  - **GREEN:** Updated `CacheStore.discardTemporaryFile`, `isManagedTemporaryFilename`, and `clearManagedCache` → **`69/69` tests in 15 suites passed** while leaving `.DS_Store` and foreign files untouched.

### 2. Full Automated Test Suite & Universal `Release` Build

Commands executed:
```bash
plutil -lint app/Info.plist MacBRAWPreview.xcodeproj/project.pbxproj
CONFIGURATION=Release ./scripts/build.sh
./scripts/build.sh
./scripts/test.sh
```

Real outputs:
- `app/Info.plist: OK` (`LSUIElement = true`) and `MacBRAWPreview.xcodeproj/project.pbxproj: OK`.
- Universal `Release` architectures (`lipo -archs`):
  ```text
  libbrawdecode.a: x86_64 arm64
  MacBRAWPreview:  x86_64 arm64
  PreviewExt:      x86_64 arm64
  ThumbnailExt:    x86_64 arm64
  BRAWD:           x86_64 arm64
  Release universal codesign: OK
  ```
- `./scripts/test.sh` (exit `0`):
  - SwiftPM (`swift-testing`): **`✔ Test run with 69 tests in 15 suites passed after 5.598 seconds.`**
  - `decoder/tests/argparse-test.sh` (ASan+UBSan): **`PASS argparse-test: valid parse (asan+ubsan)`** (`9/9`).
  - `decoder/build/c_api_test`: **`c_api_test PASSED`** (`41/41`).
  - `xcodebuild test` (`MacBRAWPreviewTests`): **`✔ Test run with 69 tests in 15 suites passed after 5.640 seconds.`** → **`** TEST SUCCEEDED **`**.

### 3. Live Quick Look Verification Across All 4 Modes, Option A Pause, Custom Cache Folder & Menu Bar App

Executed against `/Applications/Blackmagic RAW/Blackmagic RAW Speed Test.app/Contents/Resources/profile.braw` with `BRAWD` running as user LaunchAgent (`gui/501/com.lulamov.BRAWPreview.BRAWD`):

1. **Mode 1 — `only_thumbnails`:**
   - `qlmanage -t -x -s 512`: `* .../profile.braw produced one thumbnail` → `PNG image data, 512 x 288, 8-bit/color RGBA, non-interlaced` (zero `.mp4` prewarmed).
   - `timeout 5 qlmanage -p`: created `5dd2394479efd1a801e78ba8309525c4c9e6e882553431d8bd0375dfa4dea235.still.jpg` (`426 KB`, `JPEG image data, 2304x1296`), zero `.mp4` files, and `BRAWPreviewExtension` logged:
     ```text
     19:09:12.209 BRAWPreviewExtension preferredContentSize=960x540 for video=2304x1296 screen=2560x1410 source=still-hd
     ```
2. **Mode 2 — `scrubbing_thumbnails` (`6.0 fps` loop):**
   - `timeout 5 qlmanage -p`: created `3ce1b0a693ba4b377e730348e959f963a7f49995112c2b28979dbeb50faa04af.mp4`.
   - `ffprobe`: `codec_name=h264 width=1152 height=648 r_frame_rate=6/1 duration=0.666667 nb_frames=4` (silent all-intra H.264 loop).
3. **Mode 3 (`video_preview_5s`) & Mode 4 (`full`):**
   - `video_preview_5s` produced distinct key `07f0a187b628670d7e7d7a710c72440fadf4be58e1024c9fa6db4dcbca73eeca.mp4`.
   - `full` produced `2f2439d8ba5b9987733d159dfad88f61428017d876ecd6546ab7fa280fe0777d.mp4` (`codec_name=h264 width=1152 height=648 r_frame_rate=60/1 duration=0.066667 nb_frames=4`), matching the exact SHA-256 key from Rounds 3–5 (backward-compatible cache reuse confirmed).
4. **Option A Pause (`PreviewCreationPaused = true`):**
   - **Cache hit while paused:** `timeout 4 qlmanage -p` opened and played the existing cached `.mp4` (`19:09:33.595 BRAWPreviewExtension preferredContentSize=960x540 for video=1152x648 ... source=proxy-full`).
   - **Cold cache miss while paused:** `timeout 4 qlmanage -p` on an empty cache directory produced **`Files created on cold cache while paused: 0`** (zero BRAW SDK decode activity).
5. **Custom Cache Folder Outside `~/Library/Caches` (`/tmp/braw-custom-cache-live.*` via `FileHandleAssetResourceLoader`):**
   - Set `CustomCacheDirectoryPath` to `/tmp/braw-custom-cache-live.*` and ran `timeout 5 qlmanage -p`.
   - `BRAWD` wrote `2f2439d8...mp4` (`88 KB`) inside `/tmp/braw-custom-cache-live.*/proxies/`, and sandboxed `BRAWPreviewExtension` streamed it across XPC via `openCachedFile` + `FileHandleAssetResourceLoader`:
     ```text
     19:10:24.269 BRAWPreviewExtension preferredContentSize=960x540 for video=1152x648 screen=1512x892 source=proxy-full
     ```
- **Menu Bar `LSUIElement` Smoke Launch & Cleanup:**
  - `plutil -extract LSUIElement raw Debug/MacBRAWPreview.app/Contents/Info.plist` → `true`.
  - `open -g Debug/MacBRAWPreview.app` ran cleanly in background (`pgrep -fl` verified running process) and exited cleanly; defaults restored to `PreviewCreationMode = full`, `PreviewCreationPaused = false`, default cache folder, `CacheAutoCleanDays = 30`, `PrewarmProxyOnThumbnail = true`.
  - `test ! -d .git` → `OK` (no git repository initialized without user request).

### 4. Final Code Review & Fix Pass (2026-12-08)

- Independent `Final Code Reviewer` pass returned `Critical: 0`, `Important: 3`, `Minor: 4`.
- **TDD RED → GREEN fixes applied:**
  1. `PreviewViewController.applyProxyStatus`: fail terminally (instead of spinning 180 s in `proxyStatus` polling) if `.stillReady` or `.fullReady` fails to load from disk or `openCachedFile`.
  2. `BRAWDServiceCore.currentStatusSnapshot`: check `recentStatuses[key]` for `.failed`/`.cancelled`/`.paused` before falling back to an existing Stage 1 `.quick.mp4` (`proxyStatusReflectsStage2PauseAfterQuickReady` RED → GREEN).
  3. `BRAWDServiceCore.applyCacheConfiguration` & `PreferencesViewModel.updateAutoCleanDays`: allow updating `autoCleanDays` and `maxBytes` when an already-configured custom cache folder is temporarily offline, while still rejecting newly selected unwritable folders (`Dynamic cache configuration...` RED → GREEN).
- **Post-fix verification (`./scripts/build.sh`, `CONFIGURATION=Release ./scripts/build.sh`, `./scripts/test.sh`):**
  - `swift test` (`MacBRAWCoreTests`): **`70/70` tests in 15 suites passed (`5.505 s`)**.
  - `decoder`: `argparse-test` (`9/9` ASan+UBSan), `c_api_test` (`41/41`).
  - `xcodebuild test` (`MacBRAWPreviewTests`): **`70/70` tests in 15 suites passed (`5.450 s`)** → **`** TEST SUCCEEDED **`**.

### 5. App & Bundle Identifier Rename (`BRAW Preview` / `com.lulamov.BRAWPreview`) (2026-12-08)

- Renamed application bundle/product name to **`BRAW Preview`** (`BRAW Preview.app`, `CFBundleDisplayName = "BRAW Preview"`) and migrated all bundle identifiers, Mach/XPC service label, `UserDefaults` suite, entitlements, LaunchAgent plist, and default cache path (`~/Library/Caches/com.lulamov.BRAWPreview/`) from `com.lulamov.BRAWPreview*` to **`com.lulamov.BRAWPreview*`**.
- `plutil -lint` on all 4 `Info.plist` files, both extension entitlements, and `MacBRAWPreview.xcodeproj/project.pbxproj` → `OK`.
- `./scripts/build.sh` (`Debug`) and `CONFIGURATION=Release ./scripts/build.sh` (`Release` universal + `codesign --verify --deep --strict`) → **`** BUILD SUCCEEDED **`**.
- `./scripts/test.sh` → **`70/70` SwiftPM (`5.380 s`)**, **`9/9` `argparse`**, **`41/41` `c_api_test`**, **`70/70` `xcodebuild test` (`5.450 s`)** → **`** TEST SUCCEEDED **`**.
- `./scripts/ql-test.sh --timeout 5` + `open -g "BRAW Preview.app"`: verified `com.lulamov.BRAWPreview.BRAWD` LaunchAgent, `com.lulamov.BRAWPreview.PreviewExtension` / `ThumbnailExtension` registration, `~/Library/Caches/com.lulamov.BRAWPreview/proxies/` population, and `BRAW Preview.app` menu bar launch.
- Added transparent macOS squircle `app/AppIcon.icns` (`16×16` through `512×512@2x`), wired via `CFBundleIconFile = AppIcon` in `app/Info.plist` and `PBXResourcesBuildPhase` in `MacBRAWPreview.xcodeproj/project.pbxproj`; verified in both `Debug` and `Release` `BRAW Preview.app` bundles with `codesign --verify --deep --strict`.
- `./scripts/package-beta-dmg.sh` → generated `dist/BRAW-Preview-0.1.0-beta.dmg` (`3.8M`, volume `BRAW Preview Beta`, universal `x86_64 arm64`, `codesign --verify --deep --strict` OK), containing `BRAW Preview.app`, `/Applications` symlink, and `README - Install & Setup (EN-PT).txt` (`docs/BETA-README.txt`). `hdiutil verify` → `VALID`; SHA-256: `66643174120084f2fb1386c417a89b96c0061958ccb5012f7fd6ef209e859220`.

### 6. Hermetic `BRAWDServiceCore` Prewarm Key Isolation Fix (2026-12-08)

- **Root Cause Diagnosed (`TwoStageProxy.serviceCoreTwoStageAndPrewarm` & `TCCFileHandle.xpcFileHandleAllowsProtectedFolderAccess`):**
  - When `BRAWDServiceCore` was initialized without `settingsDefaults` or `proxyMaxWidthProvider`, `init` ignored `prewarmMaxWidth` (`1280`) and read the host machine's live `UserDefaults(suiteName: "com.lulamov.BRAWPreview")` (`ProxyMaxWidth = 960`).
  - Measured values during `swift test --filter serviceCoreTwoStageAndPrewarm`:
    - Prewarm (`schedulePrewarmIfEligible` / `runBackgroundPrewarm`): `effectiveMaxWidth=960`, `includeAudio=false`, `mode=full`, `key=cd6b43a48a2555525a39c6872bc3f629a4bae1d83ae5882b58efb7832a569059`, committed file `.../cache/proxies/cd6b43a48a2555525a39c6872bc3f629a4bae1d83ae5882b58efb7832a569059.mp4`.
    - Lookup (`proxyStatus(path:maxWidth: 1280)`): `effectiveMaxWidth=1280`, `includeAudio=false`, `mode=full`, `key=2c822ff7cef8a1563ffd8f343af09d02af1d49ed2fdf6153fb49cf8ab2abcd20` (`state=idle`, `fullProxyPath=nil`).
- **TDD Cycle (RED → GREEN):**
  - **RED (`isolatedPrewarmKeyMatchesConfiguredPrewarmMaxWidth` in `tests/TwoStageProxyTests.swift`):** `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter TwoStageProxy` failed with `decoder.recordedMaxWidths == [960]` instead of `[1920]` and mismatched cache keys (`7129fe7f...mp4` vs `e468ad07...mp4`).
  - **GREEN (`shared/BRAWDServiceCore.swift`):** When `settingsDefaults == nil`, `proxyMaxWidthProvider` falls back to `CacheSettings.normalizedProxyMaxWidth(prewarmMaxWidth)`, `includeAudioProvider` falls back to `CacheSettings.defaultIncludeAudio`, and `resolveActiveCacheStore` uses in-memory defaults without touching host `UserDefaults`. Production `BRAWDServiceDelegate` continues injecting `UserDefaults(suiteName: CacheSettings.suiteName) ?? .standard` via `settingsDefaults`.
- **Full Suite Verification:**
  ```bash
  DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
  DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild test -project MacBRAWPreview.xcodeproj -scheme MacBRAWPreview -destination 'platform=macOS'
  ```
  - `swift test`: **`✔ Test run with 71 tests in 15 suites passed after 5.384 seconds.`**
  - `xcodebuild test`: **`✔ Test run with 71 tests in 15 suites passed after 5.470 seconds.`** → **`** TEST SUCCEEDED **`**.

### 7. README Step-by-Step Guide & `v0.1.0` Release DMG (2026-12-21)

- Updated root `README.md` with step-by-step user installation instructions (Blackmagic RAW runtime prerequisites, `.dmg` install, `xattr -cr` Gatekeeper quarantine removal, `BRAWD` LaunchAgent & Quick Look extension activation, usage, uninstall, and source build).
- Commands executed:
  ```bash
  ./scripts/test.sh && BETA_VERSION=0.1.0 ./scripts/package-beta-dmg.sh
  ```
- Real outputs:
  - `swift test` (`MacBRAWCoreTests`): **`✔ Test run with 71 tests in 15 suites passed after 6.303 seconds.`**
  - `decoder` (`argparse-test` ASan+UBSan `9/9` + `c_api_test PASSED`).
  - `xcodebuild test` (`MacBRAWPreviewTests`): **`✔ Test run with 71 tests in 15 suites passed after 5.995 seconds.`** → **`** TEST SUCCEEDED **`**.
  - Universal `Release` build (`x86_64 arm64`, `codesign --verify --deep --strict` OK) → **`** BUILD SUCCEEDED **`**.
  - `dist/BRAW-Preview-0.1.0.dmg` (`3.8M`, `hdiutil verify` `VALID`), SHA-256: `ef4913321e3c6b712cd53b83405ce533663f3034534d541a38656f0b6ce96b57`.
