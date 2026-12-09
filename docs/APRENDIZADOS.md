# Lessons Inherited from `rs-braw-preview` & macOS Findings

Summary of empirically verified decoder behaviors inherited from the Linux ResourceSpace plugin (`rs-braw-preview`) and validated on macOS 27.2.1 (`arm64`) with Blackmagic RAW SDK 6.0.

## 1. Vendored Decoder (`AkBKukU/braw-decode` fork in `decoder/`)

- Patches preserved in `decoder/src`:
  - `ReadAudioComplete()` pure virtual callback implemented for Blackmagic RAW SDK 6.0.
  - `frameCount` promoted to `uint64_t` (upstream used `unsigned long`).
  - Fixed `ArgParse::checkArg()` missing return UB under Clang.
  - `std::mutex` around frame output, positive dimension/format checks in `ProcessComplete()`, `try/catch(...)` + RAII in COM callbacks, and `threads++` incremented prior to `Submit()`.
  - `--api-dir`, numeric JSON `--info`, and exact frame-count `--status-file`.
  - ASan+UBSan `argparse` tests (`9/9`) and bit-exact C API tests (`41/41`).
- `--threads 1` controls concurrent frame jobs submitted to the SDK (not internal SDK CPU worker threads) and guarantees deterministic frame ordering.
- Upstream compiler warnings in `decoder/src/argparse.cpp` (`-Wsign-compare`), `decoder/src/main.cpp` (`-Wc99-extensions`, `-Wsign-compare`), and `decoder/src/braw.h` (`-Wunused-private-field` on `verbose`) are intentionally kept untouched to minimize divergence from upstream.

## 2. Media Dimensions, Scale & Multichannel Audio

- Active decoded dimensions from the SDK can be slightly smaller than container sensor dimensions (e.g., `profile.braw` container `4640×2624` → active `4608×2592`; `C005.braw` container `4128×2176` → active `4096×2160`). Always validate `decoded <= container`.
- SDK `--scale` divisors are powers of two (`1`, `2`, `4`, `8`). `scale=8` (~9 ms open) is ideal for Finder thumbnails and fast resolution probing; `proxyScale` selects the smallest divisor keeping width `<= maxWidth`.
- Multichannel PCM audio is common in camera clips (`profile.braw` carries **16 channels of 24-bit / 48 kHz PCM** where channels 2..15 are silent). `AudioDownmixer` preserves unity gain on `(ch0, ch1)` and mixes secondary stereo pairs at `-6 dB` with clamping before encoding stereo AAC (`192 kbps`).

## 3. macOS Pipeline & Quick Look Specifics

- **No `ffmpeg`:** All H.264 (+ stereo AAC) encoding uses system `AVAssetWriter` / VideoToolbox + `Accelerate/vImage` RGBA→BGRA conversion, and HD still frames use `CoreGraphics` + `ImageIO`.
- **`AVAssetWriter` `.tmp.sb-*` staging files:** When `AVAssetWriter.cancelWriting()` aborts an in-flight `.mp4` write on macOS, CoreMedia's safe-save wrapper can leave a sibling `.<name>.tmp.sb-<hash>` file next to the `.tmp` URL. `CacheStore.discardTemporaryFile`, `evictExpiredEntries`, and `clearManagedCache` explicitly clean `.<64-hex>.*.tmp.sb-*` companions while ignoring unrelated dotfiles such as `.DS_Store`.
- **Environment verified on this machine:**
  - macOS `27.2.1` (`arm64`), Xcode `27.2` (`/Applications/Xcode.app`), Swift `6.4.2`; `xcode-select -p` points to CommandLineTools, so Xcode builds pass `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
  - Blackmagic RAW SDK installed at `/Applications/Blackmagic RAW/Blackmagic RAW SDK`.
  - Test clips: `/Applications/Blackmagic RAW/Blackmagic RAW Speed Test.app/Contents/Resources/profile.braw` (4 frames, 16-ch audio) and `3018_06011845_C005.braw` (262 frames, 4K DCI).
