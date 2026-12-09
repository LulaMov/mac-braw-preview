import Foundation

public enum AudioDownmixerError: Error, Equatable, Sendable, LocalizedError {
    case invalidChannelCount(Int)
    case unsupportedBitDepth(Int)
    case insufficientInputBytes

    public var errorDescription: String? {
        switch self {
        case .invalidChannelCount(let ch):
            return "Invalid audio channel count: \(ch)."
        case .unsupportedBitDepth(let bits):
            return "Unsupported PCM bit depth: \(bits)."
        case .insufficientInputBytes:
            return "PCM buffer is smaller than channels * (bitDepth / 8) * sampleFrameCount."
        }
    }
}

public enum AudioDownmixer {
    /// Downmixes `sampleFrameCount` interleaved little-endian signed PCM frames (`16`, `24`, or `32` bit;
    /// `1...64` channels) into interleaved stereo Int16 little-endian PCM (`4 * sampleFrameCount` bytes).
    /// - Mono (`1 ch`): duplicated to left and right (`ch0`, `ch0`).
    /// - Stereo (`2 ch`): preserved (`ch0`, `ch1`).
    /// - Multichannel (`> 2 ch`, e.g. 16-channel BRAW): primary pair `(ch0, ch1)` at unity (`1.0`) plus
    ///   secondary even/odd pairs `(ch2k, ch2k+1)` mixed at `-6 dB` (`0.5`), clamped to `[-1.0, 1.0]`.
    public static func downmixToStereoInt16(
        pcmLittleEndian: UnsafeRawBufferPointer,
        channels: Int,
        bitDepth: Int,
        sampleFrameCount: Int
    ) throws -> Data {
        guard channels >= 1, channels <= 64 else {
            throw AudioDownmixerError.invalidChannelCount(channels)
        }
        guard bitDepth == 16 || bitDepth == 24 || bitDepth == 32 else {
            throw AudioDownmixerError.unsupportedBitDepth(bitDepth)
        }
        guard sampleFrameCount >= 0 else {
            throw AudioDownmixerError.insufficientInputBytes
        }
        if sampleFrameCount == 0 {
            return Data()
        }

        let bytesPerSample = bitDepth / 8
        let frameStride = channels * bytesPerSample
        let requiredBytes = sampleFrameCount * frameStride
        guard pcmLittleEndian.count >= requiredBytes,
              let srcBase = pcmLittleEndian.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
            throw AudioDownmixerError.insufficientInputBytes
        }

        var output = Data(count: sampleFrameCount * 4)
        output.withUnsafeMutableBytes { dstRaw in
            guard let dstBase = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }

            for frame in 0..<sampleFrameCount {
                let frameOffset = frame * frameStride
                let left: Float
                let right: Float

                if channels == 1 {
                    let mono = readNormalizedSample(base: srcBase, byteOffset: frameOffset, bitDepth: bitDepth)
                    left = mono
                    right = mono
                } else if channels == 2 {
                    left = readNormalizedSample(base: srcBase, byteOffset: frameOffset, bitDepth: bitDepth)
                    right = readNormalizedSample(base: srcBase, byteOffset: frameOffset + bytesPerSample, bitDepth: bitDepth)
                } else {
                    var sumL = readNormalizedSample(base: srcBase, byteOffset: frameOffset, bitDepth: bitDepth)
                    var sumR = readNormalizedSample(base: srcBase, byteOffset: frameOffset + bytesPerSample, bitDepth: bitDepth)
                    var ch = 2
                    while ch < channels {
                        sumL += 0.5 * readNormalizedSample(
                            base: srcBase,
                            byteOffset: frameOffset + ch * bytesPerSample,
                            bitDepth: bitDepth
                        )
                        if ch + 1 < channels {
                            sumR += 0.5 * readNormalizedSample(
                                base: srcBase,
                                byteOffset: frameOffset + (ch + 1) * bytesPerSample,
                                bitDepth: bitDepth
                            )
                        }
                        ch += 2
                    }
                    left = sumL
                    right = sumR
                }

                let l16 = floatToInt16LE(left)
                let r16 = floatToInt16LE(right)
                let outOffset = frame * 4
                dstBase[outOffset + 0] = UInt8(truncatingIfNeeded: l16)
                dstBase[outOffset + 1] = UInt8(truncatingIfNeeded: l16 >> 8)
                dstBase[outOffset + 2] = UInt8(truncatingIfNeeded: r16)
                dstBase[outOffset + 3] = UInt8(truncatingIfNeeded: r16 >> 8)
            }
        }
        return output
    }

    @inline(__always)
    private static func readNormalizedSample(base: UnsafePointer<UInt8>, byteOffset: Int, bitDepth: Int) -> Float {
        switch bitDepth {
        case 16:
            let u = UInt16(base[byteOffset]) | (UInt16(base[byteOffset + 1]) << 8)
            return Float(Int16(bitPattern: u)) / 32_768.0
        case 24:
            let b0 = Int32(base[byteOffset])
            let b1 = Int32(base[byteOffset + 1]) << 8
            let b2 = Int32(Int8(bitPattern: base[byteOffset + 2])) << 16
            return Float(b0 | b1 | b2) / 8_388_608.0
        default: // 32
            let u = UInt32(base[byteOffset])
                | (UInt32(base[byteOffset + 1]) << 8)
                | (UInt32(base[byteOffset + 2]) << 16)
                | (UInt32(base[byteOffset + 3]) << 24)
            return Float(Int32(bitPattern: u)) / 2_147_483_648.0
        }
    }

    @inline(__always)
    private static func floatToInt16LE(_ sample: Float) -> UInt16 {
        let scaled = (sample * 32_768.0).rounded()
        if scaled >= Float(Int16.max) {
            return UInt16(bitPattern: Int16.max)
        }
        if scaled <= Float(Int16.min) {
            return UInt16(bitPattern: Int16.min)
        }
        return UInt16(bitPattern: Int16(scaled))
    }
}
