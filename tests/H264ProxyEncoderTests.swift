import AVFoundation
import CoreMedia
import Foundation
import Testing
#if canImport(MacBRAWCore)
@testable import MacBRAWCore
#endif

@Suite("H264ProxyEncoder")
struct H264ProxyEncoderTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-braw-h264-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Converts RGBA pixels to BGRA preserving red, green, blue, and alpha channels")
    func convertsRGBAToBGRA() throws {
        // 2x1 image: pixel 0 = pure red (255, 0, 0, 255), pixel 1 = pure blue (0, 0, 255, 128)
        let rgba: [UInt8] = [255, 0, 0, 255, 0, 0, 255, 128]
        var bgra = [UInt8](repeating: 0, count: 8)
        try rgba.withUnsafeBytes { src in
            try bgra.withUnsafeMutableBytes { dst in
                try H264ProxyEncoder.convertRGBAToBGRA(
                    rgba: src,
                    bgra: dst,
                    width: 2,
                    height: 1,
                    bgraBytesPerRow: 8
                )
            }
        }
        #expect(bgra == [0, 0, 255, 255, 255, 0, 0, 128])
    }

    @Test("Encodes RGBA frames into a valid playable H.264 MP4 file with AVAssetWriter")
    func encodesPlayableH264MP4() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let outURL = dir.appendingPathComponent("proxy.mp4")
        let width = 320
        let height = 180
        let frameCount: Int64 = 12
        let fps = 24.0

        try H264ProxyEncoder.encodeMP4(
            outputURL: outURL,
            width: width,
            height: height,
            frameRate: fps,
            frameCount: frameCount
        ) { idx in
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let r = UInt8(clamping: 40 + Int(idx) * 16)
            for p in 0..<(width * height) {
                bytes[p * 4 + 0] = r
                bytes[p * 4 + 1] = 120
                bytes[p * 4 + 2] = 200
                bytes[p * 4 + 3] = 255
            }
            return Data(bytes)
        }

        #expect(FileManager.default.fileExists(atPath: outURL.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: outURL.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        #expect(size > 500)

        let asset = AVURLAsset(url: outURL)
        let isPlayable = try await asset.load(.isPlayable)
        let duration = try await asset.load(.duration)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        #expect(isPlayable)
        #expect(tracks.count == 1)
        #expect(CMTimeGetSeconds(duration) > 0.4)

        let naturalSize = try await tracks[0].load(.naturalSize)
        #expect(Int(naturalSize.width) == width)
        #expect(Int(naturalSize.height) == height)
    }

    @Test("Encodes atomically into CacheStore (.tmp -> rename) and reuses cached MP4")
    func atomicWriteIntoCacheStore() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CacheStore(rootDirectory: dir, maxBytes: 100 * 1024 * 1024)
        let key = CacheStore.makeKey(for: CacheKeyInput(path: "/clip.braw", fileSize: 123, modificationTime: 1000, maxWidth: 1280))

        let finalURL = try store.storeProxyAtomically(forKey: key) { tmpURL in
            try H264ProxyEncoder.encodeMP4(
                outputURL: tmpURL,
                width: 320,
                height: 180,
                frameRate: 30,
                frameCount: 4
            ) { _ in
                Data(repeating: 0x80, count: 320 * 180 * 4)
            }
        }

        #expect(store.existingProxy(forKey: key) == finalURL)
        let asset = AVURLAsset(url: finalURL)
        #expect(try await asset.load(.isPlayable))
    }

    @Test("Rejects invalid dimensions, frame rate, and frame count")
    func rejectsInvalidParameters() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let outURL = dir.appendingPathComponent("bad.mp4")

        #expect(throws: H264ProxyEncoderError.invalidDimensions) {
            try H264ProxyEncoder.encodeMP4(outputURL: outURL, width: 0, height: 180, frameRate: 24, frameCount: 1) { _ in Data() }
        }
        #expect(throws: H264ProxyEncoderError.invalidFrameRate) {
            try H264ProxyEncoder.encodeMP4(outputURL: outURL, width: 320, height: 180, frameRate: 0, frameCount: 1) { _ in Data() }
        }
        #expect(throws: H264ProxyEncoderError.invalidFrameCount) {
            try H264ProxyEncoder.encodeMP4(outputURL: outURL, width: 320, height: 180, frameRate: 24, frameCount: 0) { _ in Data() }
        }
    }

    @Test("Muxes stereo AAC audio track alongside H.264 video in both Stage 1 quick MP4 and Stage 2 full MP4")
    func encodesPlayableH264AndStereoAACAudio() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let quickURL = dir.appendingPathComponent("audio-quick.mp4")
        let fullURL = dir.appendingPathComponent("audio-full.mp4")
        let width = 320
        let height = 180
        let fps = 60.0
        let totalFrames: Int64 = 180 // 3.0 s (> AVAssetWriter 1.0s MP4 interleave chunk!)
        let quickFrames: Int64 = 90  // 1.5 s
        let sampleRate = 48_000
        // Audio ends earlier than video (e.g. 0.8s audio on 3.0s video, or early EOF from camera SDK):
        let actualReadableAudioFrames: Int64 = 38_400
        let totalAudioFrames: Int64 = 144_000

        let audioSource = ProxyAudioSource(
            sampleRate: sampleRate,
            totalSampleFrames: totalAudioFrames
        ) { startFrame, maxFrames in
            let available = max(0, min(maxFrames, Int(actualReadableAudioFrames - startFrame)))
            var data = Data(capacity: available * 4)
            for i in 0..<available {
                let t = Double(startFrame + Int64(i)) / Double(sampleRate)
                let l = Int16((sin(2.0 * .pi * 440.0 * t) * 12_000.0).rounded())
                let r = Int16((cos(2.0 * .pi * 440.0 * t) * 12_000.0).rounded())
                var leL = l.littleEndian
                var leR = r.littleEndian
                withUnsafeBytes(of: &leL) { data.append(contentsOf: $0) }
                withUnsafeBytes(of: &leR) { data.append(contentsOf: $0) }
            }
            return data
        }

        try H264ProxyEncoder.encodeTwoStageMP4FromRawBuffers(
            fullOutputURL: fullURL,
            quickOutputURL: quickURL,
            quickFrameCount: quickFrames,
            width: width,
            height: height,
            frameRate: fps,
            frameCount: totalFrames,
            audioSource: audioSource,
            onQuickReady: {},
            onProgress: { _, _ in },
            isCancelled: { false }
        ) { idx, consume in
            let frame = Data(repeating: UInt8(clamping: 30 + Int(idx) * 4), count: width * height * 4)
            try frame.withUnsafeBytes { try consume($0) }
        }

        for url in [quickURL, fullURL] {
            let asset = AVURLAsset(url: url)
            #expect(try await asset.load(.isPlayable))
            let vTracks = try await asset.loadTracks(withMediaType: .video)
            let aTracks = try await asset.loadTracks(withMediaType: .audio)
            #expect(vTracks.count == 1)
            #expect(aTracks.count == 1)
        }
    }
}
