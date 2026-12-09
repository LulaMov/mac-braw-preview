import Foundation
import Testing
#if canImport(MacBRAWCore)
@testable import MacBRAWCore
#endif

@Suite("AudioDownmixer")
struct AudioDownmixerTests {
    private func unpackInt16LE(_ data: Data) -> [Int16] {
        stride(from: 0, to: data.count, by: 2).map { offset in
            let lo = UInt16(data[data.startIndex + offset])
            let hi = UInt16(data[data.startIndex + offset + 1]) << 8
            return Int16(bitPattern: lo | hi)
        }
    }

    private func packInt24LE(_ value: Int32) -> [UInt8] {
        let clamped = max(-8_388_608, min(8_388_607, value))
        let u = UInt32(bitPattern: clamped)
        return [
            UInt8(truncatingIfNeeded: u),
            UInt8(truncatingIfNeeded: u >> 8),
            UInt8(truncatingIfNeeded: u >> 16),
        ]
    }

    @Test("Mono 16-bit PCM duplicates identically to left and right channels")
    func mono16BitDuplicatesToStereo() throws {
        let monoSamples: [Int16] = [12_000, -16_384, 0]
        var raw = Data()
        for var s in monoSamples {
            withUnsafeBytes(of: &s) { raw.append(contentsOf: $0) }
        }

        let stereoData = try raw.withUnsafeBytes { buf in
            try AudioDownmixer.downmixToStereoInt16(
                pcmLittleEndian: buf,
                channels: 1,
                bitDepth: 16,
                sampleFrameCount: 3
            )
        }
        let out = unpackInt16LE(stereoData)
        #expect(out.count == 6)
        #expect(abs(Int(out[0]) - 12_000) <= 1 && out[0] == out[1])
        #expect(abs(Int(out[2]) - (-16_384)) <= 1 && out[2] == out[3])
        #expect(out[4] == 0 && out[5] == 0)
    }

    @Test("24-bit signed little-endian stereo preserves sign extension and channel separation")
    func stereo24BitPreservesSignAndChannels() throws {
        // Frame 0: L = +0.5 (+4_194_304), R = -0.5 (-4_194_304)
        var rawBytes: [UInt8] = []
        rawBytes.append(contentsOf: packInt24LE(4_194_304))
        rawBytes.append(contentsOf: packInt24LE(-4_194_304))

        let stereoData = try rawBytes.withUnsafeBytes { buf in
            try AudioDownmixer.downmixToStereoInt16(
                pcmLittleEndian: buf,
                channels: 2,
                bitDepth: 24,
                sampleFrameCount: 1
            )
        }
        let out = unpackInt16LE(stereoData)
        #expect(out.count == 2)
        #expect(abs(Int(out[0]) - 16_384) <= 2)
        #expect(abs(Int(out[1]) - (-16_384)) <= 2)
    }

    @Test("16-channel 24-bit downmix preserves unity level on ch0/ch1 when ch2..15 are silent and clamps overload without wrap-around")
    func multichannel16To2DownmixAndClamping() throws {
        // Case 1: 16 channels (like profile.braw), ch0 = +0.5, ch1 = -0.25, ch2..15 = 0
        var frame1: [UInt8] = []
        frame1.append(contentsOf: packInt24LE(4_194_304))
        frame1.append(contentsOf: packInt24LE(-2_097_152))
        for _ in 2..<16 {
            frame1.append(contentsOf: [0, 0, 0])
        }

        let out1 = unpackInt16LE(try frame1.withUnsafeBytes {
            try AudioDownmixer.downmixToStereoInt16(pcmLittleEndian: $0, channels: 16, bitDepth: 24, sampleFrameCount: 1)
        })
        #expect(abs(Int(out1[0]) - 16_384) <= 2)
        #expect(abs(Int(out1[1]) - (-8_192)) <= 2)

        // Case 2: all 16 channels at max positive 24-bit (+8_388_607) -> must clamp at +32_767, never wrap negative!
        var overloadFrame: [UInt8] = []
        for _ in 0..<16 {
            overloadFrame.append(contentsOf: packInt24LE(8_388_607))
        }
        let out2 = unpackInt16LE(try overloadFrame.withUnsafeBytes {
            try AudioDownmixer.downmixToStereoInt16(pcmLittleEndian: $0, channels: 16, bitDepth: 24, sampleFrameCount: 1)
        })
        #expect(out2 == [Int16.max, Int16.max])
    }

    @Test("Rejects invalid channel counts, unsupported bit depths, and truncated buffers")
    func rejectsInvalidInputs() {
        let dummy = [UInt8](repeating: 0, count: 16)
        dummy.withUnsafeBytes { buf in
            #expect(throws: AudioDownmixerError.invalidChannelCount(0)) {
                _ = try AudioDownmixer.downmixToStereoInt16(pcmLittleEndian: buf, channels: 0, bitDepth: 16, sampleFrameCount: 1)
            }
            #expect(throws: AudioDownmixerError.unsupportedBitDepth(8)) {
                _ = try AudioDownmixer.downmixToStereoInt16(pcmLittleEndian: buf, channels: 2, bitDepth: 8, sampleFrameCount: 1)
            }
            #expect(throws: AudioDownmixerError.insufficientInputBytes) {
                _ = try AudioDownmixer.downmixToStereoInt16(pcmLittleEndian: buf, channels: 16, bitDepth: 24, sampleFrameCount: 2)
            }
        }
    }
}
