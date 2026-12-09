# Architecture — mac-braw-preview

## Goals

1. Press **Space** on a `.braw` file in Finder to view or play the clip immediately with accurate aspect ratio and native Quick Look scrubbing.
2. Display real `.braw` frame thumbnails in Finder icons and gallery views.
3. Provide a lightweight **macOS menu bar background utility** showing active background decoding, a one-click pause switch to save CPU/GPU resources, and a **Preferences** window for preview modes and cache management.
4. Zero external runtime or build dependencies (no `ffmpeg`, no Homebrew).

## Layers

```text
┌──────────────────────────────────────────────────────────────────────┐
│ BRAW Preview.app (LSUIElement menu bar agent)                        │
│  • NSStatusItem menu (live BRAWD activity, Enable/Pause Previews,    │
│    quick Preview Mode switcher, cache usage & Clean Cache)           │
│  • Preferences window (Preview Creation, Cache, Service/Diagnostics) │
│  • Declares UTIs com.blackmagicdesign.braw + braw-movie              │
└───────────────┬──────────────────────────────────────────────────────┘
                │ embeds
   ┌────────────┴─────────────┬──────────────────────────┐
   │ BRAWPreviewExtension     │ BRAWThumbnailExtension   │
   │ (QLPreviewingController) │ (QLThumbnailProvider)    │
   │ App Sandboxed            │ App Sandboxed            │
   └────────────┬─────────────┴──────────────┬───────────┘
                │ NSXPCConnection + FileHandle│
        ┌───────┴────────────────────────────┴───────────┐
        │ BRAWD (XPC / user Mach LaunchAgent, unsandboxed)│
        │  • opens .braw via POSIX fd (braw_open_fd)      │
        │  • 4 preview modes (Still HD, Scrub 30f, 5s,    │
        │    Full two-stage pipelined H.264 + stereo AAC) │
        │  • Option A pause, dynamic cache dir, TTL clean │
        │  • broadcasts activity via DistributedNotif     │
        └───────┬────────────────────────────────────────┘
                │ static link
        ┌───────┴────────────────────────────────────────┐
        │ libbrawdecode.a (C++17, exception-free C ABI)  │
        │  vendored braw-decode fork + BlackmagicRawAPI  │
        └────────────────────────────────────────────────┘
```

### Why an unsandboxed XPC / Mach helper (`BRAWD`)

- Quick Look `.appex` bundles run inside App Sandbox and cannot load `BlackmagicRawAPI.framework` from `/Applications/...` directly.
- Extensions open a read-only `FileHandle` using Quick Look's security-scoped token and pass the descriptor over XPC to `BRAWD`, which decodes via `braw_open_fd` (`pread`) — working inside TCC-protected folders (`~/Desktop`, `~/Documents`, `~/Library/CloudStorage/`) without Full Disk Access.
- Isolates native SDK crashes from Finder and Quick Look.

## Preview Creation Modes

Configured in `UserDefaults` (`com.lulamov.BRAWPreview`) and executed by `BRAWDServiceCore`:

1. **Only Thumbnails (`only_thumbnails`):**
   - Finder icons receive `scale=8` PNG thumbnails (~10% duration). No background prewarm runs.
   - Pressing Space in Finder generates/reuses `<key>.still.jpg` (up to `1920 px`, JPEG quality `0.90`) and displays it edge-to-edge in Quick Look with zero video encoding.
2. **Scrubbing Thumbnails (`scrubbing_thumbnails`):**
   - Samples `min(30, totalFrames)` evenly distributed frames across `0%...100%` of the clip and encodes an all-intra silent H.264 `.mp4` at `6.0 fps` (5-second overview loop), played continuously in `AVPlayerView` with native timeline scrubbing.
3. **5s Video Preview (`video_preview_5s`):**
   - Caps video decoding (and optional stereo AAC audio downmix) to the first `5.0` seconds of the clip under a mode-specific cache key (`\0mode=5s`).
4. **Full Video Preview (`full`):**
   - Single-pass, two-stage atomic fast-start H.264 (+ optional stereo AAC `16→2` downmix) proxy: emits `<key>.quick.mp4` (~1.5–2.0 s) for sub-second first play, then seamlessly swaps to `<key>.mp4` preserving `currentTime`.

## Resource Pause (Option A) & Idle-Zero Telemetry

- Toggling **Enable Preview Creation** off sets `PreviewCreationPaused = true` and calls `BRAWD.setPaused(true)`, cancelling all active foreground and background prewarm jobs immediately and discarding temporary files.
- While paused, `BRAWD` performs **zero** Blackmagic RAW SDK calls: cached `.mp4` / `.still.jpg` entries continue to open in Quick Look, while uncached clips immediately report `Paused (Cache Only)`.
- `BRAWD` posts `DistributedNotificationCenter` events (`com.lulamov.BRAWPreview.activityDidChange`) when jobs start, finish, or pause. `MenuBarController` polls progress every `250 ms` strictly while `activeJobCount > 0` and stops completely when idle.

## Cache Safety, Custom Folders & Auto-Clean

- Default cache directory: `~/Library/Caches/com.lulamov.BRAWPreview/proxies/`.
- Users can choose any custom cache directory in Preferences. When the cache directory lies outside the default sandbox-entitled path, `BRAWD.openCachedFile` validates that the file is a managed regular file inside `<cacheRoot>/proxies/` and returns a read-only `FileHandle`; `BRAWPreviewExtension` streams `.mp4` assets directly via `FileHandleAssetResourceLoader` (`AVAssetResourceLoaderDelegate` over `pread`) without copying video files or calling private SPI.
- **Safety invariant:** `CacheStore` only manages regular non-symlink files matching `<64-hex>.(mp4|quick.mp4|still.jpg)` and temporary `.<64-hex>.*.tmp[.sb-*]` files inside `proxies/`. Unknown user files are never counted or deleted.
- **Auto Clean Cache:** Defaults to **30 days** (`evictExpiredEntries(olderThanDays:now:)`), complemented by configurable byte-size LRU eviction (default `2 GiB`) and manual **Clean Cache**.

## Native Decoder C API (`decoder/include/braw_decode.h`)

- `braw_open`, `braw_open_ex`, `braw_open_fd` (`PosixFdRawFile` over `pread` + `F_DUPFD_CLOEXEC`)
- `braw_get_info`, `braw_read_frame` (tightly packed RGBA, `stride = width * 4`)
- `braw_get_audio_info`, `braw_read_audio_samples` (16/24/32-bit signed LE PCM)
- `braw_close`, `braw_last_error` (no C++ exceptions cross the C ABI boundary).

## Out of Scope (Current Phase)

- AVFoundation Media Extension (`MEFormatReaderExtension` / `MEVideoDecoderExtension`) for system-wide on-the-fly playback outside Quick Look.
- External `.sidecar` color metadata files.
- Mac App Store submission / Apple Developer ID notarization (local development uses ad-hoc signing `CODE_SIGN_IDENTITY=-`).
