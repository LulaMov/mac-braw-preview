# Upstream provenance

This directory contains a focused, vendored fork of:

- Project: https://github.com/AkBKukU/braw-decode
- Upstream master: `ad9b5042ab99d0441e71c5520060343e7fb3bcfb` (2023-07-28).
- Incorporated PR #6: `c5b38fa06bd1ab9ddecb68f16f56eb8e108639d5` (2023-09-04).
- Upstream license: MIT, Copyright (c) 2021 Shelby Jueden. See `../licenses/braw-decode-MIT.txt`.
- Blackmagic sample notice: `../licenses/BlackmagicRAW-Samples.txt`.

The fork is pinned and reviewed in this plugin. It is not downloaded at runtime.
The Blackmagic SDK is an external dependency and is not redistributed here.

## ResourceSpace integration patches

1. Add the SDK 6.0 `ReadAudioComplete` callback and use fixed-width frame types.
2. Preserve PR #6 and report factory/codec/clip/read/process failures without throwing through C callbacks.
3. Add `--api-dir` so the API can be loaded independently of the process cwd.
4. Emit numeric JSON for `--info`, including actual scaled dimensions.
5. Add `--status-file`; write the exact frame count only after all jobs and stdout complete.
6. Build against an external `SDK_DIR`; leave `build/` unversioned.
7. Return `false` when `ArgParse::checkArg` finds no match; the upstream undefined return could discard `--help` and other arguments before their action pass.
8. Bounds-check `ArgParse::checkArg` before indexing `args[iargs+1]`, guard `argc > 0`, and emit parser errors to `std::cerr` (covered by `tests/argparse-test.sh`).
9. Guard `std::cout.write()` with `std::mutex writeMutex`, enforce `format`/`width`/`height`/`size > 0` and `try/catch(...)` + RAII in COM callbacks, increment `info->threads` before `Submit()` with failure rollback, enforce digit-only `--threads`, and guard `std::isfinite()` in `printInfo()`.

## macOS port additions (`mac-braw-preview`)

10. Guard macOS CoreFoundation (`CFStringRef`) COM signatures and `CreateBlackmagicRawFactoryInstanceFromPath` / `OpenClip` calls with `#ifdef __APPLE__`, adding automatic `BlackmagicRawAPI.framework` discovery when `--api-dir` is omitted.
11. Query `IID_IBlackmagicRawClipAudio` to emit `audio_channels` in `--info` JSON without breaking clips without audio.
12. Add stable C library wrapper (`include/braw_decode.h`, `src/braw_c_api.cpp` → `build/libbrawdecode.a`), `brawprobe` CLI (`src/brawprobe_main.cpp`), `Makefile`, and C API tests (`tests/c_api_test.c`).

`--threads` retains its upstream meaning: maximum decode jobs in flight. The
ResourceSpace setting `decode_jobs` defaults to 1 to preserve frame order.
It does not configure `IBlackmagicRawConfiguration::SetCPUThreads`.

## Verification boundary

`make test` performs a C++17 syntax check with the real SDK headers. It is not
a Linux link, SDK load or BRAW decode test. Those checks require a compatible
Linux environment and are documented separately in `source/braw_preview/`.
