import AVFoundation
import CoreMedia
import Foundation
import Testing
#if canImport(MacBRAWCore)
@testable import MacBRAWCore
#endif

@Suite("TwoStageProxy")
struct TwoStageProxyTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-braw-twostage-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Computes quick-start frame count for long clips and skips Stage 1 for short clips")
    func quickStartFrameCalculation() {
        // 4 frames @ 60fps (profile.braw = 0.067s) -> no separate quick stage
        #expect(ProxyStatus.quickStartFrameCount(totalFrames: 4, frameRate: 60.0) == nil)
        // 48 frames @ 24fps (2.0s) -> already short, no separate quick stage
        #expect(ProxyStatus.quickStartFrameCount(totalFrames: 48, frameRate: 24.0) == nil)
        // 655 frames @ 24fps (27.3s) -> 2.0s = 48 frames
        #expect(ProxyStatus.quickStartFrameCount(totalFrames: 655, frameRate: 24.0) == 48)
        // 262 frames @ 60fps (4.37s) -> capped at 90 frames (1.5s) to hit <= ~1s first play
        #expect(ProxyStatus.quickStartFrameCount(totalFrames: 262, frameRate: 60.0) == 90)
    }

    @Test("CacheStore manages quick proxy (.quick.mp4) atomically alongside full proxy without touching foreign files")
    func cacheStoreQuickProxyLifecycle() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CacheStore(rootDirectory: dir, maxBytes: 100_000)
        let key = CacheStore.makeKey(for: CacheKeyInput(path: "/clip.braw", fileSize: 500, modificationTime: 100, maxWidth: 1280))

        let quickURL = try store.storeQuickProxyAtomically(forKey: key) { tmp in
            #expect(tmp.lastPathComponent.hasSuffix(".tmp"))
            try Data("quick-mp4".utf8).write(to: tmp)
        }
        #expect(quickURL.lastPathComponent == "\(key).quick.mp4")
        #expect(store.existingQuickProxy(forKey: key) == quickURL)
        #expect(store.existingProxy(forKey: key) == nil)

        let fullURL = try store.storeProxyAtomically(forKey: key) { tmp in
            try Data("full-mp4".utf8).write(to: tmp)
        }
        #expect(store.existingProxy(forKey: key) == fullURL)

        store.removeQuickProxyIfExists(forKey: key)
        #expect(store.existingQuickProxy(forKey: key) == nil)
        #expect(store.existingProxy(forKey: key) == fullURL)
    }

    @Test("H264ProxyEncoder two-stage single-pass emits playable quick MP4 before full MP4 completes")
    func twoStageSinglePassEncoding() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let quickURL = dir.appendingPathComponent("stage1.quick.mp4")
        let fullURL = dir.appendingPathComponent("stage2.mp4")
        let width = 320
        let height = 180
        let totalFrames: Int64 = 36
        let quickFrames: Int64 = 12
        let fps = 24.0

        final class Observer: @unchecked Sendable {
            let lock = NSLock()
            var quickReadyBeforeFull = false
            var decodedFrames = 0
            var lastProgress: Int64 = 0
        }
        let obs = Observer()

        try H264ProxyEncoder.encodeTwoStageMP4FromRawBuffers(
            fullOutputURL: fullURL,
            quickOutputURL: quickURL,
            quickFrameCount: quickFrames,
            width: width,
            height: height,
            frameRate: fps,
            frameCount: totalFrames,
            onQuickReady: {
                obs.lock.lock()
                obs.quickReadyBeforeFull = FileManager.default.fileExists(atPath: quickURL.path) && obs.decodedFrames < Int(totalFrames)
                obs.lock.unlock()
            },
            onProgress: { done, _ in
                obs.lock.lock()
                obs.lastProgress = done
                obs.lock.unlock()
            },
            isCancelled: { false },
            streamFrame: { idx, consume in
                obs.lock.lock()
                obs.decodedFrames += 1
                obs.lock.unlock()
                let frame = Data(repeating: UInt8(clamping: 20 + Int(idx) * 5), count: width * height * 4)
                try frame.withUnsafeBytes { try consume($0) }
            }
        )

        // Single-pass guarantee: each frame decoded exactly once (36, NOT 36 + 12)
        #expect(obs.decodedFrames == Int(totalFrames))
        #expect(obs.quickReadyBeforeFull == true)
        #expect(obs.lastProgress == totalFrames)

        let quickAsset = AVURLAsset(url: quickURL)
        let fullAsset = AVURLAsset(url: fullURL)
        #expect(try await quickAsset.load(.isPlayable))
        #expect(try await fullAsset.load(.isPlayable))
        let quickDur = CMTimeGetSeconds(try await quickAsset.load(.duration))
        let fullDur = CMTimeGetSeconds(try await fullAsset.load(.duration))
        #expect(quickDur >= 0.45 && quickDur <= 0.6)
        #expect(fullDur >= 1.4 && fullDur <= 1.6)
    }

    @Test("BRAWDServiceCore exposes startProxy/proxyStatus/cancelProxy and prewarms on thumbnail when enabled")
    func serviceCoreTwoStageAndPrewarm() async throws {
        final class SlowStubRealDecoder: BRAWDecoding, @unchecked Sendable {
            let backendName = "real"
            let isRealDecoder = true
            let lock = NSLock()
            var proxyCalls = 0

            func probe(fileURL: URL) throws -> ClipMetadata {
                ClipMetadata(width: 320, height: 180, frameRate: 24, frameCount: 72, scaleDivisor: 1, audioChannels: 0, decoderSource: "real")
            }

            func decodeRGBAFrame(fileURL: URL, frameIndex: Int64, scale: Int) throws -> DecodedFrame {
                DecodedFrame(width: 320, height: 180, rgbaBytes: Data(repeating: 0x55, count: 320 * 180 * 4), frameIndex: frameIndex)
            }

            func encodeTwoStageProxyMP4(
                fileURL: URL,
                maxWidth: Int,
                fullOutputURL: URL,
                quickOutputURL: URL?,
                onQuickReady: @escaping @Sendable () throws -> Void,
                onProgress: @escaping @Sendable (Int64, Int64) -> Void,
                isCancelled: @escaping @Sendable () -> Bool
            ) throws {
                lock.lock()
                proxyCalls += 1
                lock.unlock()
                try H264ProxyEncoder.encodeTwoStageMP4FromRawBuffers(
                    fullOutputURL: fullOutputURL,
                    quickOutputURL: quickOutputURL,
                    quickFrameCount: quickOutputURL != nil ? 24 : nil,
                    width: 320,
                    height: 180,
                    frameRate: 24,
                    frameCount: 72,
                    onQuickReady: onQuickReady,
                    onProgress: onProgress,
                    isCancelled: isCancelled
                ) { idx, consume in
                    let data = Data(repeating: UInt8(clamping: 10 + Int(idx) * 2), count: 320 * 180 * 4)
                    try data.withUnsafeBytes { try consume($0) }
                }
            }
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clip = dir.appendingPathComponent("long.braw")
        try Data(repeating: 0x99, count: 4096).write(to: clip)

        let cache = CacheStore(rootDirectory: dir.appendingPathComponent("cache", isDirectory: true))
        let decoder = SlowStubRealDecoder()
        let service = BRAWDServiceCore(
            decoderBridge: DecoderBridge(realBackend: decoder),
            cacheStore: cache,
            prewarmEnabledProvider: { true }
        )

        // Thumbnail should trigger background prewarm
        let (thumbData, thumbErr): (Data?, NSError?) = await withCheckedContinuation { cont in
            service.thumbnail(path: clip.path, maxPixelSize: 512) { d, e in cont.resume(returning: (d, e)) }
        }
        #expect(thumbErr == nil)
        #expect(thumbData != nil)

        // Wait for background prewarm to produce full proxy in cache
        var finalStatus: ProxyStatus?
        for _ in 0..<60 {
            let (statusData, err): (Data?, NSError?) = await withCheckedContinuation { cont in
                service.proxyStatus(path: clip.path, maxWidth: 1280) { d, e in cont.resume(returning: (d, e)) }
            }
            #expect(err == nil)
            if let statusData, let status = try? JSONDecoder().decode(ProxyStatus.self, from: statusData) {
                finalStatus = status
                if status.state == .fullReady { break }
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(finalStatus?.state == .fullReady)
        #expect(finalStatus?.fullProxyPath != nil)
        #expect(decoder.proxyCalls == 1)
    }

    @Test("Isolated BRAWDServiceCore prewarms using prewarmMaxWidth without leaking host UserDefaults and matches proxyStatus key")
    func isolatedPrewarmKeyMatchesConfiguredPrewarmMaxWidth() async throws {
        final class RecordingPrewarmDecoder: BRAWDecoding, @unchecked Sendable {
            let backendName = "real"
            let isRealDecoder = true
            private let lock = NSLock()
            private var _recordedMaxWidths: [Int] = []

            var recordedMaxWidths: [Int] {
                lock.lock()
                defer { lock.unlock() }
                return _recordedMaxWidths
            }

            func probe(fileURL: URL) throws -> ClipMetadata {
                ClipMetadata(width: 320, height: 180, frameRate: 24, frameCount: 12, scaleDivisor: 1, audioChannels: 2, decoderSource: "real")
            }

            func decodeRGBAFrame(fileURL: URL, frameIndex: Int64, scale: Int) throws -> DecodedFrame {
                DecodedFrame(width: 320, height: 180, rgbaBytes: Data(repeating: 0x44, count: 320 * 180 * 4), frameIndex: frameIndex)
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
                _recordedMaxWidths.append(maxWidth)
                lock.unlock()
                try H264ProxyEncoder.encodeTwoStageMP4FromRawBuffers(
                    fullOutputURL: fullOutputURL,
                    quickOutputURL: nil,
                    quickFrameCount: nil,
                    width: 320,
                    height: 180,
                    frameRate: 24,
                    frameCount: 12,
                    onQuickReady: onQuickReady,
                    onProgress: onProgress,
                    isCancelled: isCancelled
                ) { _, consume in
                    let frame = Data(repeating: 0x44, count: 320 * 180 * 4)
                    try frame.withUnsafeBytes { try consume($0) }
                }
            }
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clip = dir.appendingPathComponent("isolated-prewarm.braw")
        try Data(repeating: 0xAB, count: 4096).write(to: clip)

        let cache = CacheStore(rootDirectory: dir.appendingPathComponent("cache", isDirectory: true))
        let decoder = RecordingPrewarmDecoder()
        let service = BRAWDServiceCore(
            decoderBridge: DecoderBridge(realBackend: decoder),
            cacheStore: cache,
            prewarmMaxWidth: 1920,
            prewarmEnabledProvider: { true }
        )

        let expectedKey = try CacheStore.makeKey(
            forFileAt: clip,
            maxWidth: 1920,
            includeAudio: CacheSettings.defaultIncludeAudio,
            mode: .fullVideoPreview
        )
        let expectedProxyURL = try cache.proxyURL(forKey: expectedKey)

        let (thumbData, thumbErr): (Data?, NSError?) = await withCheckedContinuation { cont in
            service.thumbnail(path: clip.path, maxPixelSize: 256) { d, e in cont.resume(returning: (d, e)) }
        }
        #expect(thumbErr == nil)
        #expect(thumbData != nil)

        var explicitWidthStatus: ProxyStatus?
        for _ in 0..<60 {
            let (statusData, err): (Data?, NSError?) = await withCheckedContinuation { cont in
                service.proxyStatus(path: clip.path, maxWidth: 1920) { d, e in cont.resume(returning: (d, e)) }
            }
            #expect(err == nil)
            if let statusData, let status = try? JSONDecoder().decode(ProxyStatus.self, from: statusData) {
                explicitWidthStatus = status
                if status.state == .fullReady { break }
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(decoder.recordedMaxWidths == [1920])
        #expect(explicitWidthStatus?.state == .fullReady)
        #expect(explicitWidthStatus?.fullProxyPath == expectedProxyURL.path)

        let (configuredData, configuredErr): (Data?, NSError?) = await withCheckedContinuation { cont in
            service.proxyStatus(path: clip.path, maxWidth: BRAWDConstants.useConfiguredProxyMaxWidth) { d, e in
                cont.resume(returning: (d, e))
            }
        }
        #expect(configuredErr == nil)
        let configuredStatus = try JSONDecoder().decode(ProxyStatus.self, from: try #require(configuredData))
        #expect(configuredStatus.state == .fullReady)
        #expect(configuredStatus.fullProxyPath == expectedProxyURL.path)
    }

    @Test("cancelProxy aborts in-flight encoding cleanly and leaves no .tmp files in cache")
    func cancelProxyCleansUpTempFiles() async throws {
        final class CancellableStubDecoder: BRAWDecoding, @unchecked Sendable {
            let backendName = "real"
            let isRealDecoder = true
            let started = DispatchSemaphore(value: 0)

            func probe(fileURL: URL) throws -> ClipMetadata {
                ClipMetadata(width: 320, height: 180, frameRate: 24, frameCount: 200, scaleDivisor: 1, audioChannels: 0, decoderSource: "real")
            }

            func decodeRGBAFrame(fileURL: URL, frameIndex: Int64, scale: Int) throws -> DecodedFrame {
                DecodedFrame(width: 320, height: 180, rgbaBytes: Data(repeating: 0x33, count: 320 * 180 * 4), frameIndex: frameIndex)
            }

            func encodeTwoStageProxyMP4(
                fileURL: URL,
                maxWidth: Int,
                fullOutputURL: URL,
                quickOutputURL: URL?,
                onQuickReady: @escaping @Sendable () throws -> Void,
                onProgress: @escaping @Sendable (Int64, Int64) -> Void,
                isCancelled: @escaping @Sendable () -> Bool
            ) throws {
                started.signal()
                try H264ProxyEncoder.encodeTwoStageMP4FromRawBuffers(
                    fullOutputURL: fullOutputURL,
                    quickOutputURL: quickOutputURL,
                    quickFrameCount: 48,
                    width: 320,
                    height: 180,
                    frameRate: 24,
                    frameCount: 200,
                    onQuickReady: onQuickReady,
                    onProgress: onProgress,
                    isCancelled: isCancelled
                ) { _, consume in
                    Thread.sleep(forTimeInterval: 0.02)
                    let data = Data(repeating: 0x33, count: 320 * 180 * 4)
                    try data.withUnsafeBytes { try consume($0) }
                }
            }
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clip = dir.appendingPathComponent("cancel-me.braw")
        try Data(repeating: 0x77, count: 4096).write(to: clip)

        let cache = CacheStore(rootDirectory: dir.appendingPathComponent("cache", isDirectory: true))
        let decoder = CancellableStubDecoder()
        let service = BRAWDServiceCore(
            decoderBridge: DecoderBridge(realBackend: decoder),
            cacheStore: cache,
            prewarmEnabledProvider: { false }
        )

        let (startData, startErr): (Data?, NSError?) = await withCheckedContinuation { cont in
            service.startProxy(path: clip.path, maxWidth: 1280) { d, e in cont.resume(returning: (d, e)) }
        }
        #expect(startErr == nil)
        #expect(startData != nil)

        try await Task.sleep(for: .milliseconds(80))

        let cancelled: Bool = await withCheckedContinuation { cont in
            service.cancelProxy(path: clip.path, maxWidth: 1280) { ok in cont.resume(returning: ok) }
        }
        #expect(cancelled == true)

        // Wait briefly for worker cancellation & defer cleanup
        var finalState: ProxyState?
        for _ in 0..<40 {
            let (data, _): (Data?, NSError?) = await withCheckedContinuation { cont in
                service.proxyStatus(path: clip.path, maxWidth: 1280) { d, e in cont.resume(returning: (d, e)) }
            }
            if let data, let status = try? JSONDecoder().decode(ProxyStatus.self, from: data) {
                finalState = status.state
                if status.state == .cancelled { break }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(finalState == .cancelled)

        let proxiesDir = cache.proxiesDirectory
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: proxiesDir.path)) ?? []
        let tmpLeftovers = leftovers.filter { $0.hasSuffix(".tmp") }
        #expect(tmpLeftovers.isEmpty)
    }
}
