import AVFoundation
import Foundation
import ImageIO
import Testing
#if canImport(MacBRAWCore)
@testable import MacBRAWCore
#endif

@Suite("DecoderBridge")
struct DecoderBridgeTests {
    private func makeDummyClip() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-braw-test-\(UUID().uuidString).braw")
        try Data(repeating: 0x42, count: 4096).write(to: url)
        return url
    }

    @Test("Falls back to FakeDecoder when no real decoder backend is provided and flags synthetic source")
    func fallbackToFakeDecoder() throws {
        let clip = try makeDummyClip()
        defer { try? FileManager.default.removeItem(at: clip) }

        let bridge = DecoderBridge(realBackend: nil)
        #expect(!bridge.isUsingRealDecoder)

        let meta = try bridge.probe(fileURL: clip)
        #expect(meta.isSynthetic)
        #expect(meta.decoderSource == "fake")
        #expect(meta.width > 0)
        #expect(meta.height > 0)
        #expect(meta.frameRate > 0)
        #expect(meta.frameCount > 0)
        #expect(meta.fileSizeBytes == 4096)
    }

    @Test("FakeDecoder rejects missing files, invalid scales, and out-of-range frame indexes")
    func fakeDecoderValidation() throws {
        let clip = try makeDummyClip()
        defer { try? FileManager.default.removeItem(at: clip) }
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("nonexistent-\(UUID().uuidString).braw")

        let fake = FakeDecoder()
        #expect(throws: DecoderBridgeError.fileNotFound) {
            _ = try fake.probe(fileURL: missing)
        }
        #expect(throws: DecoderBridgeError.invalidScale(3)) {
            _ = try fake.decodeRGBAFrame(fileURL: clip, frameIndex: 0, scale: 3)
        }
        #expect(throws: DecoderBridgeError.invalidFrameIndex(-1)) {
            _ = try fake.decodeRGBAFrame(fileURL: clip, frameIndex: -1, scale: 8)
        }
    }

    @Test("FakeDecoder produces RGBA frames with stride == width * 4 and valid PNG thumbnails")
    func fakeDecoderRGBAAndPNG() throws {
        let clip = try makeDummyClip()
        defer { try? FileManager.default.removeItem(at: clip) }

        let fake = FakeDecoder()
        let frame = try fake.decodeRGBAFrame(fileURL: clip, frameIndex: 0, scale: 8)
        #expect(frame.width > 0)
        #expect(frame.height > 0)
        #expect(frame.stride == frame.width * 4)
        #expect(frame.rgbaBytes.count == frame.width * frame.height * 4)

        let bridge = DecoderBridge(realBackend: nil)
        let png = try bridge.thumbnailPNG(fileURL: clip, maxPixelSize: 512)
        let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        #expect(png.count > 100)
        #expect(Array(png.prefix(8)) == pngMagic)
    }

    @Test("Selects ~10% thumbnail frame index and power-of-2 SDK scale divisor")
    func thumbnailFrameAndScaleSelection() {
        #expect(DecoderBridge.thumbnailFrameIndex(frameCount: 1) == 0)
        #expect(DecoderBridge.thumbnailFrameIndex(frameCount: 4) == 0)
        #expect(DecoderBridge.thumbnailFrameIndex(frameCount: 262) == 26)

        #expect(DecoderBridge.recommendedScale(sourceWidth: 4608, targetMaxWidth: 512) == 8)
        #expect(DecoderBridge.recommendedScale(sourceWidth: 4096, targetMaxWidth: 1024) == 4)
        #expect(DecoderBridge.recommendedScale(sourceWidth: 4096, targetMaxWidth: 2048) == 2)
        #expect(DecoderBridge.recommendedScale(sourceWidth: 1920, targetMaxWidth: 1920) == 1)

        // Proxy scale targets ~960-1280 px without exceeding maxWidth
        #expect(DecoderBridge.proxyScale(sourceWidth: 4608, maxWidth: 1280) == 4) // 1152x648
        #expect(DecoderBridge.proxyScale(sourceWidth: 4096, maxWidth: 1280) == 4) // 1024x540
        #expect(DecoderBridge.proxyScale(sourceWidth: 1920, maxWidth: 1280) == 2) // 960x540
        #expect(DecoderBridge.proxyScale(sourceWidth: 1280, maxWidth: 1280) == 1) // 1280x720
    }

    @Test("Prefers real backend whenever injected")
    func prefersRealBackend() throws {
        struct StubRealDecoder: BRAWDecoding {
            let backendName = "real"
            let isRealDecoder = true
            func probe(fileURL: URL) throws -> ClipMetadata {
                ClipMetadata(width: 4096, height: 2160, frameRate: 24, frameCount: 262, scaleDivisor: 1, audioChannels: 2, decoderSource: "real")
            }
            func decodeRGBAFrame(fileURL: URL, frameIndex: Int64, scale: Int) throws -> DecodedFrame {
                DecodedFrame(width: 4, height: 4, rgbaBytes: Data(repeating: 255, count: 64), frameIndex: frameIndex)
            }
        }

        let clip = try makeDummyClip()
        defer { try? FileManager.default.removeItem(at: clip) }

        let bridge = DecoderBridge(realBackend: StubRealDecoder())
        #expect(bridge.isUsingRealDecoder)
        let meta = try bridge.probe(fileURL: clip)
        #expect(!meta.isSynthetic)
        #expect(meta.width == 4096)
    }

    @Test("Scrubbing frame sampling and 5s frame cap handle 0, 1, 4, and long clips safely")
    func scrubbingSamplingAnd5sFrameCap() {
        #expect(DecoderBridge.scrubbingFrameIndices(totalFrames: 0, maxSamples: 30) == [])
        #expect(DecoderBridge.scrubbingFrameIndices(totalFrames: -5, maxSamples: 30) == [])
        #expect(DecoderBridge.scrubbingFrameIndices(totalFrames: 1, maxSamples: 30) == [0])
        #expect(DecoderBridge.scrubbingFrameIndices(totalFrames: 4, maxSamples: 30) == [0, 1, 2, 3])

        let sampled30 = DecoderBridge.scrubbingFrameIndices(totalFrames: 300, maxSamples: 30)
        #expect(sampled30.count == 30)
        #expect(sampled30.first == 0)
        #expect(sampled30.last == 299)
        for i in 1..<sampled30.count {
            #expect(sampled30[i] > sampled30[i - 1])
        }

        #expect(DecoderBridge.preview5sFrameCount(totalFrames: 262, frameRate: 24.0) == 120)
        #expect(DecoderBridge.preview5sFrameCount(totalFrames: 4, frameRate: 24.0) == 4)
        #expect(DecoderBridge.preview5sFrameCount(totalFrames: 300, frameRate: 0.0) == 120)
    }

    @Test("DecodedFrame encodes valid JPEG, stillPreviewJPEG targets HD width, and encodeScrubbingProxyMP4 + 5s maxFrames produce playable MP4s")
    func stillJPEGAndScrubbingAnd5sEncoding() async throws {
        let clip = try makeDummyClip()
        defer { try? FileManager.default.removeItem(at: clip) }

        let bridge = DecoderBridge(realBackend: nil)
        let jpegData = try bridge.stillPreviewJPEG(source: BRAWInputSource(fileURL: clip), maxPixelSize: 1920)
        #expect(jpegData.count > 200)
        #expect(Array(jpegData.prefix(3)) == [0xFF, 0xD8, 0xFF])
        let src = try #require(CGImageSourceCreateWithData(jpegData as CFData, nil))
        let cgImg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        #expect(cgImg.width == 1920)
        #expect(cgImg.height == 1080)

        let scrubURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("scrub-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: scrubURL) }

        try bridge.encodeScrubbingProxyMP4(
            source: BRAWInputSource(fileURL: clip),
            maxWidth: 960,
            outputURL: scrubURL,
            onProgress: { _, _ in },
            isCancelled: { false }
        )
        let scrubAsset = AVURLAsset(url: scrubURL)
        #expect(try await scrubAsset.load(.isPlayable) == true)
        let scrubDuration = try await scrubAsset.load(.duration)
        // FakeDecoder has 120 frames -> 30 sampled frames @ 6.0 fps == 5.0 seconds
        #expect(abs(CMTimeGetSeconds(scrubDuration) - 5.0) < 0.25)

        let capURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cap5s-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: capURL) }

        try bridge.encodeTwoStageProxyMP4(
            source: BRAWInputSource(fileURL: clip),
            maxWidth: 960,
            includeAudio: false,
            maxFrames: 24,
            fullOutputURL: capURL,
            quickOutputURL: nil,
            onQuickReady: {},
            onProgress: { _, _ in },
            isCancelled: { false }
        )
        let capAsset = AVURLAsset(url: capURL)
        #expect(try await capAsset.load(.isPlayable) == true)
        let capDuration = try await capAsset.load(.duration)
        #expect(abs(CMTimeGetSeconds(capDuration) - 1.0) < 0.2)
    }
}
