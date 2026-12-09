import AVFoundation
import CoreMedia
import Darwin
import Foundation
import Testing
#if canImport(MacBRAWCore)
@testable import MacBRAWCore
#endif

@Suite("BRAWDServiceCore")
struct BRAWDServiceCoreTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-braw-service-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("probe(path:) returns JSON-encoded ClipMetadata and rejects empty or missing paths")
    func probeValidAndInvalidPaths() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clip = dir.appendingPathComponent("clip.braw")
        try Data(repeating: 0x11, count: 2048).write(to: clip)

        let service = BRAWDServiceCore(
            decoderBridge: DecoderBridge(realBackend: nil),
            cacheStore: CacheStore(rootDirectory: dir.appendingPathComponent("cache", isDirectory: true))
        )

        let (data, error): (Data?, NSError?) = await withCheckedContinuation { cont in
            service.probe(path: clip.path) { data, err in
                cont.resume(returning: (data, err))
            }
        }
        #expect(error == nil)
        let payload = try #require(data)
        let meta = try MetadataParser.parseProbeJSON(payload)
        #expect(meta.isSynthetic)
        #expect(meta.fileSizeBytes == 2048)

        let (missingData, missingError): (Data?, NSError?) = await withCheckedContinuation { cont in
            service.probe(path: "") { data, err in
                cont.resume(returning: (data, err))
            }
        }
        #expect(missingData == nil)
        #expect(missingError != nil)
    }

    @Test("proxy(path:maxWidth:) returns cached file on cache hit and reports realDecoderUnavailable on miss with FakeDecoder")
    func proxyCacheHitAndFakeMiss() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clip = dir.appendingPathComponent("clip.braw")
        try Data(repeating: 0x22, count: 1024).write(to: clip)

        let cache = CacheStore(rootDirectory: dir.appendingPathComponent("cache", isDirectory: true))
        let service = BRAWDServiceCore(decoderBridge: DecoderBridge(realBackend: nil), cacheStore: cache)

        // Miss with FakeDecoder must honestly report unavailable
        let (missURL, missErr): (URL?, NSError?) = await withCheckedContinuation { cont in
            service.proxy(path: clip.path, maxWidth: 1280) { url, err in
                cont.resume(returning: (url, err))
            }
        }
        #expect(missURL == nil)
        #expect(missErr != nil)
        #expect(missErr?.localizedDescription.contains("SDK") == true)

        // Pre-populate cache -> must hit immediately
        let key = try CacheStore.makeKey(forFileAt: clip, maxWidth: 1280)
        let expectedURL = try cache.storeProxyAtomically(forKey: key) { tmp in
            try Data("fake-mp4-bytes".utf8).write(to: tmp)
        }
        let (hitURL, hitErr): (URL?, NSError?) = await withCheckedContinuation { cont in
            service.proxy(path: clip.path, maxWidth: 1280) { url, err in
                cont.resume(returning: (url, err))
            }
        }
        #expect(hitErr == nil)
        #expect(hitURL == expectedURL)
    }

    @Test("thumbnail(path:maxPixelSize:) returns PNG image data for readable files")
    func thumbnailReturnsPNG() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clip = dir.appendingPathComponent("clip.braw")
        try Data(repeating: 0x33, count: 1024).write(to: clip)

        let service = BRAWDServiceCore(
            decoderBridge: DecoderBridge(realBackend: nil),
            cacheStore: CacheStore(rootDirectory: dir.appendingPathComponent("cache", isDirectory: true))
        )

        let (pngData, err): (Data?, NSError?) = await withCheckedContinuation { cont in
            service.thumbnail(path: clip.path, maxPixelSize: 512) { data, error in
                cont.resume(returning: (data, error))
            }
        }
        #expect(err == nil)
        let bytes = try #require(pngData)
        #expect(Array(bytes.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    @Test("proxy(path:maxWidth:) with real backend encodes H.264 MP4 atomically on miss and reuses cache without re-decoding on hit")
    func proxyRealBackendEncodesAndCaches() async throws {
        final class CountingRealDecoder: BRAWDecoding, @unchecked Sendable {
            let backendName = "real"
            let isRealDecoder = true
            private let lock = NSLock()
            private var _encodeCalls = 0
            var encodeCalls: Int {
                lock.lock()
                defer { lock.unlock() }
                return _encodeCalls
            }

            func probe(fileURL: URL) throws -> ClipMetadata {
                ClipMetadata(width: 320, height: 180, frameRate: 24, frameCount: 4, scaleDivisor: 1, audioChannels: 0, decoderSource: "real")
            }

            func decodeRGBAFrame(fileURL: URL, frameIndex: Int64, scale: Int) throws -> DecodedFrame {
                DecodedFrame(width: 320, height: 180, rgbaBytes: Data(repeating: 0x66, count: 320 * 180 * 4), frameIndex: frameIndex)
            }

            func encodeProxyMP4(fileURL: URL, maxWidth: Int, outputURL: URL) throws {
                lock.lock()
                _encodeCalls += 1
                lock.unlock()
                try H264ProxyEncoder.encodeMP4(
                    outputURL: outputURL,
                    width: 320,
                    height: 180,
                    frameRate: 24,
                    frameCount: 4
                ) { _ in
                    Data(repeating: 0x66, count: 320 * 180 * 4)
                }
            }
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clip = dir.appendingPathComponent("real.braw")
        try Data(repeating: 0x44, count: 4096).write(to: clip)

        let decoder = CountingRealDecoder()
        let cache = CacheStore(rootDirectory: dir.appendingPathComponent("cache", isDirectory: true))
        let service = BRAWDServiceCore(decoderBridge: DecoderBridge(realBackend: decoder), cacheStore: cache)

        let (url1, err1): (URL?, NSError?) = await withCheckedContinuation { cont in
            service.proxy(path: clip.path, maxWidth: 1280) { url, err in
                cont.resume(returning: (url, err))
            }
        }
        #expect(err1 == nil)
        let firstURL = try #require(url1)
        #expect(FileManager.default.fileExists(atPath: firstURL.path))
        #expect(decoder.encodeCalls == 1)

        // Second call must hit cache without re-encoding
        let (url2, err2): (URL?, NSError?) = await withCheckedContinuation { cont in
            service.proxy(path: clip.path, maxWidth: 1280) { url, err in
                cont.resume(returning: (url, err))
            }
        }
        #expect(err2 == nil)
        #expect(url2 == firstURL)
        #expect(decoder.encodeCalls == 1)
    }

    @Test("maxWidth == 0 resolves configured proxyMaxWidth dynamically and includeAudio separates cache keys")
    func dynamicMaxWidthAndAudioCacheSeparation() async throws {
        final class RecordingRealDecoder: BRAWDecoding, @unchecked Sendable {
            let backendName = "real"
            let isRealDecoder = true
            let lock = NSLock()
            var recordedWidths: [Int] = []

            func probe(fileURL: URL) throws -> ClipMetadata {
                ClipMetadata(width: 3840, height: 2160, frameRate: 24, frameCount: 4, scaleDivisor: 1, audioChannels: 16, decoderSource: "real")
            }

            func decodeRGBAFrame(fileURL: URL, frameIndex: Int64, scale: Int) throws -> DecodedFrame {
                DecodedFrame(width: 320, height: 180, rgbaBytes: Data(repeating: 0x55, count: 320 * 180 * 4), frameIndex: frameIndex)
            }

            func encodeProxyMP4(fileURL: URL, maxWidth: Int, outputURL: URL) throws {
                lock.lock()
                recordedWidths.append(maxWidth)
                lock.unlock()
                try H264ProxyEncoder.encodeMP4(outputURL: outputURL, width: 320, height: 180, frameRate: 24, frameCount: 4) { _ in
                    Data(repeating: 0x55, count: 320 * 180 * 4)
                }
            }
        }

        final class MutablePrefs: @unchecked Sendable {
            var width = 1920
            var audio = false
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clip = dir.appendingPathComponent("prefs.braw")
        try Data(repeating: 0x61, count: 4096).write(to: clip)

        let prefs = MutablePrefs()
        let decoder = RecordingRealDecoder()
        let cache = CacheStore(rootDirectory: dir.appendingPathComponent("cache", isDirectory: true))
        let service = BRAWDServiceCore(
            decoderBridge: DecoderBridge(realBackend: decoder),
            cacheStore: cache,
            prewarmEnabledProvider: { false },
            proxyMaxWidthProvider: { prefs.width },
            includeAudioProvider: { prefs.audio }
        )

        // maxWidth: 0 (useConfiguredProxyMaxWidth) must resolve to prefs.width (1920), NOT fail validation!
        let (silentURL, err1): (URL?, NSError?) = await withCheckedContinuation { cont in
            service.proxy(path: clip.path, maxWidth: BRAWDConstants.useConfiguredProxyMaxWidth) { u, e in
                cont.resume(returning: (u, e))
            }
        }
        #expect(err1 == nil)
        let firstURL = try #require(silentURL)
        #expect(decoder.recordedWidths == [1920])

        // Enabling audio must NOT return the silent cached proxy: it must generate a distinct cached MP4!
        prefs.audio = true
        let (audioURL, err2): (URL?, NSError?) = await withCheckedContinuation { cont in
            service.proxy(path: clip.path, maxWidth: BRAWDConstants.useConfiguredProxyMaxWidth) { u, e in
                cont.resume(returning: (u, e))
            }
        }
        #expect(err2 == nil)
        let secondURL = try #require(audioURL)
        #expect(secondURL != firstURL)
        #expect(decoder.recordedWidths == [1920, 1920])
    }

    @Test("Supports all 4 PreviewCreationModes: Only Thumbnails (.stillReady, no prewarm), Scrubbing (looping 30f MP4), 5s Preview, and Full Preview")
    func fourPreviewCreationModesEndToEnd() async throws {
        final class ModeTestDecoder: BRAWDecoding, @unchecked Sendable {
            let backendName = "real"
            let isRealDecoder = true
            let lock = NSLock()
            var proxyCalls = 0
            var scrubCalls = 0
            var decodeFrameCalls = 0

            func probe(fileURL: URL) throws -> ClipMetadata {
                ClipMetadata(width: 640, height: 360, frameRate: 24.0, frameCount: 240, scaleDivisor: 1, audioChannels: 0, decoderSource: "real")
            }

            func decodeRGBAFrame(fileURL: URL, frameIndex: Int64, scale: Int) throws -> DecodedFrame {
                lock.lock()
                decodeFrameCalls += 1
                lock.unlock()
                let w = max(2, 640 / scale)
                let h = max(2, 360 / scale)
                return DecodedFrame(width: w, height: h, rgbaBytes: Data(repeating: UInt8(clamping: 40 + Int(frameIndex % 100)), count: w * h * 4), frameIndex: frameIndex)
            }

            func encodeTwoStageProxyMP4(
                source: BRAWInputSource,
                maxWidth: Int,
                includeAudio: Bool,
                maxFrames: Int64?,
                fullOutputURL: URL,
                quickOutputURL: URL?,
                onQuickReady: @escaping @Sendable () throws -> Void,
                onProgress: @escaping @Sendable (Int64, Int64) -> Void,
                isCancelled: @escaping @Sendable () -> Bool
            ) throws {
                lock.lock()
                proxyCalls += 1
                lock.unlock()
                let total: Int64 = min(240, maxFrames ?? 240)
                try H264ProxyEncoder.encodeTwoStageMP4FromRawBuffers(
                    fullOutputURL: fullOutputURL,
                    quickOutputURL: nil,
                    quickFrameCount: nil,
                    width: 320,
                    height: 180,
                    frameRate: 24.0,
                    frameCount: total,
                    onQuickReady: onQuickReady,
                    onProgress: onProgress,
                    isCancelled: isCancelled
                ) { _, consume in
                    let frame = Data(repeating: 0x50, count: 320 * 180 * 4)
                    try frame.withUnsafeBytes { try consume($0) }
                }
            }

            func encodeScrubbingProxyMP4(
                source: BRAWInputSource,
                maxWidth: Int,
                outputURL: URL,
                onProgress: @escaping @Sendable (Int64, Int64) -> Void,
                isCancelled: @escaping @Sendable () -> Bool
            ) throws {
                lock.lock()
                scrubCalls += 1
                lock.unlock()
                try H264ProxyEncoder.encodeMP4(
                    outputURL: outputURL,
                    width: 320,
                    height: 180,
                    frameRate: H264ProxyEncoder.scrubbingLoopFrameRate,
                    frameCount: 30
                ) { _ in
                    Data(repeating: 0x70, count: 320 * 180 * 4)
                }
                onProgress(30, 30)
            }
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = "com.lulamov.BRAWPreview.task4modes.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let cacheDir = dir.appendingPathComponent("custom-cache", isDirectory: true)
        CacheSettings.saveCustomCacheDirectoryPath(cacheDir.path, to: defaults)
        CacheSettings.savePrewarmOnThumbnail(true, to: defaults)

        let clip = dir.appendingPathComponent("ten_sec.braw")
        try Data(repeating: 0x71, count: 4096).write(to: clip)

        let decoder = ModeTestDecoder()
        let service = BRAWDServiceCore(
            decoderBridge: DecoderBridge(realBackend: decoder),
            settingsDefaults: defaults,
            postDistributedNotifications: false
        )

        let listenerDelegate = ModeXPCDelegate(service: service)
        let listener = NSXPCListener.anonymous()
        listener.delegate = listenerDelegate
        listener.resume()
        defer { listener.invalidate() }
        let client = BRAWDClient(transportMode: .listenerEndpoint(listener.endpoint))

        // 1. Only Thumbnails: thumbnail succeeds WITHOUT triggering proxy prewarm; startProxy returns .stillReady JPEG
        CacheSettings.savePreviewMode(.onlyThumbnails, to: defaults)
        _ = try await client.thumbnailPNG(path: clip.path, maxPixelSize: 256)
        try await Task.sleep(for: .milliseconds(80))
        #expect(decoder.proxyCalls == 0)
        #expect(decoder.scrubCalls == 0)

        var stillStatus = try await client.startProxy(path: clip.path, maxWidth: 0)
        for _ in 0..<40 where stillStatus.state != .stillReady && stillStatus.state != .failed {
            try await Task.sleep(for: .milliseconds(30))
            stillStatus = try await client.proxyStatus(path: clip.path, maxWidth: 0)
        }
        #expect(stillStatus.state == .stillReady)
        #expect(stillStatus.previewMode == .onlyThumbnails)
        #expect(stillStatus.isOutsideDefaultSandboxCache == true)
        let stillPath = try #require(stillStatus.stillImagePath)
        #expect(stillPath.hasSuffix(".still.jpg"))
        #expect(FileManager.default.fileExists(atPath: stillPath))

        // 2. Scrubbing Thumbnails: produces looping 30-frame MP4 (@ 6 fps = 5.0s)
        CacheSettings.savePreviewMode(.scrubbingThumbnails, to: defaults)
        var scrubStatus = try await client.startProxy(path: clip.path, maxWidth: 0)
        for _ in 0..<60 where scrubStatus.state != .fullReady && scrubStatus.state != .failed {
            try await Task.sleep(for: .milliseconds(30))
            scrubStatus = try await client.proxyStatus(path: clip.path, maxWidth: 0)
        }
        #expect(scrubStatus.state == .fullReady)
        #expect(scrubStatus.shouldLoopPlayback == true)
        #expect(scrubStatus.previewMode == .scrubbingThumbnails)
        #expect(decoder.scrubCalls == 1)
        let scrubPath = try #require(scrubStatus.fullProxyPath)

        // 3. 5s Video Preview: caps 240f @ 24fps clip to 120 frames (5.0s) under distinct key from Full
        CacheSettings.savePreviewMode(.videoPreview5s, to: defaults)
        var status5s = try await client.startProxy(path: clip.path, maxWidth: 0)
        for _ in 0..<60 where status5s.state != .fullReady && status5s.state != .failed {
            try await Task.sleep(for: .milliseconds(30))
            status5s = try await client.proxyStatus(path: clip.path, maxWidth: 0)
        }
        #expect(status5s.state == .fullReady)
        #expect(status5s.shouldLoopPlayback == false)
        #expect(status5s.previewMode == .videoPreview5s)
        let path5s = try #require(status5s.fullProxyPath)
        #expect(path5s != scrubPath)
        let dur5s = CMTimeGetSeconds(try await AVURLAsset(url: URL(fileURLWithPath: path5s)).load(.duration))
        #expect(abs(dur5s - 5.0) < 0.25)

        // 4. Full Video Preview: encodes full 10.0s (240 frames) under distinct key
        CacheSettings.savePreviewMode(.fullVideoPreview, to: defaults)
        var statusFull = try await client.startProxy(path: clip.path, maxWidth: 0)
        for _ in 0..<60 where statusFull.state != .fullReady && statusFull.state != .failed {
            try await Task.sleep(for: .milliseconds(30))
            statusFull = try await client.proxyStatus(path: clip.path, maxWidth: 0)
        }
        #expect(statusFull.state == .fullReady)
        let pathFull = try #require(statusFull.fullProxyPath)
        #expect(pathFull != path5s)
        let durFull = CMTimeGetSeconds(try await AVURLAsset(url: URL(fileURLWithPath: pathFull)).load(.duration))
        #expect(abs(durFull - 10.0) < 0.3)
    }

    @Test("Option A Pause cancels in-flight jobs, reports activity telemetry, serves cached items, and blocks new decodes")
    func optionAPauseAndActivityTelemetry() async throws {
        final class SlowPausableDecoder: BRAWDecoding, @unchecked Sendable {
            let backendName = "real"
            let isRealDecoder = true
            private let lock = NSLock()
            private var probeCalls = 0
            private var frameCalls = 0
            private var _hasStarted = false

            var hasStartedEncoding: Bool {
                lock.lock()
                defer { lock.unlock() }
                return _hasStarted
            }

            func countsSnapshot() -> (probes: Int, frames: Int) {
                lock.lock()
                defer { lock.unlock() }
                return (probeCalls, frameCalls)
            }

            func probe(fileURL: URL) throws -> ClipMetadata {
                lock.lock()
                probeCalls += 1
                lock.unlock()
                return ClipMetadata(width: 320, height: 180, frameRate: 24.0, frameCount: 120, scaleDivisor: 1, audioChannels: 0, decoderSource: "real")
            }

            func decodeRGBAFrame(fileURL: URL, frameIndex: Int64, scale: Int) throws -> DecodedFrame {
                lock.lock()
                frameCalls += 1
                lock.unlock()
                return DecodedFrame(width: 320, height: 180, rgbaBytes: Data(repeating: 0x42, count: 320 * 180 * 4), frameIndex: frameIndex)
            }

            func encodeTwoStageProxyMP4(
                source: BRAWInputSource,
                maxWidth: Int,
                includeAudio: Bool,
                maxFrames: Int64?,
                fullOutputURL: URL,
                quickOutputURL: URL?,
                onQuickReady: @escaping @Sendable () throws -> Void,
                onProgress: @escaping @Sendable (Int64, Int64) -> Void,
                isCancelled: @escaping @Sendable () -> Bool
            ) throws {
                lock.lock()
                _hasStarted = true
                lock.unlock()
                try H264ProxyEncoder.encodeTwoStageMP4FromRawBuffers(
                    fullOutputURL: fullOutputURL,
                    quickOutputURL: nil,
                    quickFrameCount: nil,
                    width: 320,
                    height: 180,
                    frameRate: 24.0,
                    frameCount: 120,
                    onQuickReady: onQuickReady,
                    onProgress: onProgress,
                    isCancelled: isCancelled
                ) { _, consume in
                    Thread.sleep(forTimeInterval: 0.025)
                    let data = Data(repeating: 0x42, count: 320 * 180 * 4)
                    try data.withUnsafeBytes { try consume($0) }
                }
            }
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = "com.lulamov.BRAWPreview.task4pause.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let cacheDir = dir.appendingPathComponent("cache", isDirectory: true)
        CacheSettings.saveCustomCacheDirectoryPath(cacheDir.path, to: defaults)

        let inFlightClip = dir.appendingPathComponent("inflight.braw")
        let cachedClip = dir.appendingPathComponent("cached.braw")
        let uncachedClip = dir.appendingPathComponent("uncached.braw")
        try Data(repeating: 0x10, count: 2048).write(to: inFlightClip)
        try Data(repeating: 0x20, count: 2048).write(to: cachedClip)
        try Data(repeating: 0x30, count: 2048).write(to: uncachedClip)

        // Pre-seed cachedClip in cache
        let store = CacheStore(rootDirectory: cacheDir)
        let cachedKey = try CacheStore.makeKey(forFileAt: cachedClip, maxWidth: 1280, includeAudio: false, mode: .fullVideoPreview)
        _ = try store.storeProxyAtomically(forKey: cachedKey) { try Data("cached-mp4".utf8).write(to: $0) }

        let decoder = SlowPausableDecoder()
        let service = BRAWDServiceCore(
            decoderBridge: DecoderBridge(realBackend: decoder),
            settingsDefaults: defaults,
            postDistributedNotifications: false
        )
        let listenerDelegate = ModeXPCDelegate(service: service)
        let listener = NSXPCListener.anonymous()
        listener.delegate = listenerDelegate
        listener.resume()
        defer { listener.invalidate() }
        let client = BRAWDClient(transportMode: .listenerEndpoint(listener.endpoint))

        // Start in-flight encode and verify activityStatus reflects active background execution
        _ = try await client.startProxy(path: inFlightClip.path, maxWidth: 0)
        for _ in 0..<100 where !decoder.hasStartedEncoding {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(decoder.hasStartedEncoding == true)

        let activeSnap = try await client.activityStatus()
        #expect(activeSnap.isPaused == false)
        #expect(activeSnap.activeJobCount >= 1)
        #expect(activeSnap.currentFileName == "inflight.braw")

        // Pause preview creation -> cancels active job immediately
        let pausedSnap = try await client.setPaused(true)
        #expect(pausedSnap.isPaused == true)

        for _ in 0..<40 {
            let snap = try await client.activityStatus()
            if snap.activeJobCount == 0 { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        let settledSnap = try await client.activityStatus()
        #expect(settledSnap.activeJobCount == 0)

        let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: store.proxiesDirectory.path)) ?? []).filter { $0.hasSuffix(".tmp") }
        #expect(leftovers.isEmpty)

        // Record decoder counters after pause settled
        let beforePauseChecks = decoder.countsSnapshot()

        // Cached clip MUST still return .fullReady while paused with 0 decoder calls!
        let cachedStatus = try await client.startProxy(path: cachedClip.path, maxWidth: 0)
        #expect(cachedStatus.state == .fullReady)
        #expect(cachedStatus.fullProxyPath != nil)

        // Uncached clip MUST return .paused with 0 decoder calls!
        let uncachedStatus = try await client.startProxy(path: uncachedClip.path, maxWidth: 0)
        #expect(uncachedStatus.state == .paused)

        // Uncached thumbnail MUST return previewCreationPaused error with 0 decoder calls!
        do {
            _ = try await client.thumbnailPNG(path: uncachedClip.path, maxPixelSize: 256)
            Issue.record("Expected thumbnailPNG to throw while paused on uncached clip")
        } catch let err as NSError {
            #expect(err.code == BRAWDErrorCode.previewCreationPaused)
        }

        let afterPauseChecks = decoder.countsSnapshot()
        #expect(afterPauseChecks.probes == beforePauseChecks.probes)
        #expect(afterPauseChecks.frames == beforePauseChecks.frames)
    }

    @Test("Dynamic cache configuration, openCachedFile security validation, and unwritable custom folder fallback")
    func dynamicCacheConfigAndOpenCachedFileSecurity() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = "com.lulamov.BRAWPreview.task4cache.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let customDir = dir.appendingPathComponent("ssd-cache", isDirectory: true)
        let fallbackDir = dir.appendingPathComponent("default-fallback", isDirectory: true)

        let service = BRAWDServiceCore(
            decoderBridge: DecoderBridge(realBackend: nil),
            settingsDefaults: defaults,
            defaultCacheRootOverride: fallbackDir,
            postDistributedNotifications: false
        )
        let listenerDelegate = ModeXPCDelegate(service: service)
        let listener = NSXPCListener.anonymous()
        listener.delegate = listenerDelegate
        listener.resume()
        defer { listener.invalidate() }
        let client = BRAWDClient(transportMode: .listenerEndpoint(listener.endpoint))

        let overview = try await client.applyCacheConfiguration(
            customDirectoryPath: customDir.path,
            maxBytes: 1024 * 1024 * 1024,
            autoCleanDays: 15
        )
        #expect(overview.directoryPath == customDir.standardizedFileURL.path)
        #expect(overview.usingFallbackDirectory == false)
        #expect(overview.autoCleanDays == 15)

        // Store a managed file and a foreign file inside customDir/proxies/
        let store = CacheStore(rootDirectory: customDir)
        let key = CacheStore.makeKey(for: CacheKeyInput(path: "/clip.braw", fileSize: 10, modificationTime: 1, maxWidth: 1920, mode: .onlyThumbnails))
        let managedURL = try store.storeStillImageAtomically(forKey: key) {
            try Data("hello-still-jpeg".utf8).write(to: $0)
        }
        let foreignURL = store.proxiesDirectory.appendingPathComponent("secret.txt")
        try Data("do-not-expose".utf8).write(to: foreignURL)
        let outsideURL = dir.appendingPathComponent("outside.txt")
        try Data("outside-secret".utf8).write(to: outsideURL)

        let (handle, length) = try await client.openCachedFile(path: managedURL.path)
        defer { try? handle.close() }
        #expect(length == 16)
        #expect(try handle.readToEnd() == Data("hello-still-jpeg".utf8))

        // Must reject foreign file inside proxies/ and file outside cache root!
        await #expect(throws: Error.self) {
            _ = try await client.openCachedFile(path: foreignURL.path)
        }
        await #expect(throws: Error.self) {
            _ = try await client.openCachedFile(path: outsideURL.path)
        }

        // Manual clearCache wipes managed entries and leaves foreignURL intact
        let cleared = try await client.clearCache()
        #expect(cleared.entryCount == 0)
        #expect(FileManager.default.fileExists(atPath: foreignURL.path))

        // Simulate unplugged/unwritable custom directory configured in defaults -> falls back safely to fallbackDir
        let blockedParent = dir.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: blockedParent, withIntermediateDirectories: true)
        #expect(Darwin.chmod(blockedParent.path, 0o500) == 0)
        defer { _ = Darwin.chmod(blockedParent.path, 0o700) }
        let unwritableCache = blockedParent.appendingPathComponent("unplugged-drive", isDirectory: true)

        CacheSettings.saveCustomCacheDirectoryPath(unwritableCache.path, to: defaults)
        let fallbackOverview = try await client.cacheOverview()
        #expect(fallbackOverview.usingFallbackDirectory == true)
        #expect(fallbackOverview.directoryPath == fallbackDir.standardizedFileURL.path)

        // Updating autoCleanDays / maxBytes while the previously configured custom folder is offline must succeed!
        let updatedOffline = try await client.applyCacheConfiguration(
            customDirectoryPath: unwritableCache.path,
            maxBytes: 512 * 1024 * 1024,
            autoCleanDays: 7
        )
        #expect(updatedOffline.autoCleanDays == 7)
        #expect(updatedOffline.maxBytes == 512 * 1024 * 1024)
        #expect(updatedOffline.usingFallbackDirectory == true)

        // Selecting a DIFFERENT unwritable folder must still be rejected.
        let differentUnwritable = blockedParent.appendingPathComponent("brand-new-bad-dir", isDirectory: true)
        await #expect(throws: Error.self) {
            _ = try await client.applyCacheConfiguration(
                customDirectoryPath: differentUnwritable.path,
                maxBytes: 512 * 1024 * 1024,
                autoCleanDays: 15
            )
        }
    }

    @Test("proxyStatus returns terminal .paused or .cancelled after Stage 1 quickReady has committed when Stage 2 is interrupted")
    func proxyStatusReflectsStage2PauseAfterQuickReady() async throws {
        final class TwoStageInterruptibleDecoder: BRAWDecoding, @unchecked Sendable {
            let backendName = "real"
            let isRealDecoder = true
            private let lock = NSLock()
            private var _quickCommitted = false

            var quickCommitted: Bool {
                lock.lock()
                defer { lock.unlock() }
                return _quickCommitted
            }

            func probe(fileURL: URL) throws -> ClipMetadata {
                ClipMetadata(width: 320, height: 180, frameRate: 24.0, frameCount: 160, scaleDivisor: 1, audioChannels: 0, decoderSource: "real")
            }

            func decodeRGBAFrame(fileURL: URL, frameIndex: Int64, scale: Int) throws -> DecodedFrame {
                DecodedFrame(width: 320, height: 180, rgbaBytes: Data(repeating: 0x33, count: 320 * 180 * 4), frameIndex: frameIndex)
            }

            func encodeTwoStageProxyMP4(
                source: BRAWInputSource,
                maxWidth: Int,
                includeAudio: Bool,
                maxFrames: Int64?,
                fullOutputURL: URL,
                quickOutputURL: URL?,
                onQuickReady: @escaping @Sendable () throws -> Void,
                onProgress: @escaping @Sendable (Int64, Int64) -> Void,
                isCancelled: @escaping @Sendable () -> Bool
            ) throws {
                try H264ProxyEncoder.encodeTwoStageMP4FromRawBuffers(
                    fullOutputURL: fullOutputURL,
                    quickOutputURL: quickOutputURL,
                    quickFrameCount: 24,
                    width: 320,
                    height: 180,
                    frameRate: 24.0,
                    frameCount: 160,
                    onQuickReady: {
                        try onQuickReady()
                        self.lock.lock()
                        self._quickCommitted = true
                        self.lock.unlock()
                    },
                    onProgress: onProgress,
                    isCancelled: isCancelled
                ) { idx, consume in
                    if idx >= 24 {
                        Thread.sleep(forTimeInterval: 0.03)
                    }
                    let data = Data(repeating: 0x33, count: 320 * 180 * 4)
                    try data.withUnsafeBytes { try consume($0) }
                }
            }
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = "com.lulamov.BRAWPreview.task4stage2.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let cacheDir = dir.appendingPathComponent("cache", isDirectory: true)
        CacheSettings.saveCustomCacheDirectoryPath(cacheDir.path, to: defaults)

        let clip = dir.appendingPathComponent("stage2_interrupt.braw")
        try Data(repeating: 0x55, count: 2048).write(to: clip)

        let decoder = TwoStageInterruptibleDecoder()
        let service = BRAWDServiceCore(
            decoderBridge: DecoderBridge(realBackend: decoder),
            settingsDefaults: defaults,
            postDistributedNotifications: false
        )
        let listenerDelegate = ModeXPCDelegate(service: service)
        let listener = NSXPCListener.anonymous()
        listener.delegate = listenerDelegate
        listener.resume()
        defer { listener.invalidate() }
        let client = BRAWDClient(transportMode: .listenerEndpoint(listener.endpoint))

        _ = try await client.startProxy(path: clip.path, maxWidth: 0)
        for _ in 0..<150 where !decoder.quickCommitted {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(decoder.quickCommitted == true)

        // Pause mid-Stage-2 -> Stage 1 .quick.mp4 exists on disk, yet proxyStatus MUST report .paused, NOT stale .quickReady!
        _ = try await client.setPaused(true)
        var finalState: ProxyState?
        for _ in 0..<50 {
            let status = try await client.proxyStatus(path: clip.path, maxWidth: 0)
            finalState = status.state
            if status.state == .paused { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(finalState == .paused)
    }
}

private final class ModeXPCDelegate: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    let service: BRAWDServiceCore
    init(service: BRAWDServiceCore) { self.service = service }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: BRAWDProtocol.self)
        newConnection.exportedObject = service
        newConnection.resume()
        return true
    }
}
