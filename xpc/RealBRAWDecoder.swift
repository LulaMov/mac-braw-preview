import Darwin
import Foundation
#if canImport(MacBRAWCore)
import MacBRAWCore
#endif

public enum RealBRAWDecoderError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case infoFailed(String)
    case decodeFailed(Int64, String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg):
            return "BRAW SDK open failed: \(msg)"
        case .infoFailed(let msg):
            return "BRAW SDK info failed: \(msg)"
        case .decodeFailed(let frame, let msg):
            return "BRAW SDK decode failed at frame \(frame): \(msg)"
        }
    }
}

/// Real Blackmagic RAW decoder backed by statically linked `libbrawdecode.a` (C API).
/// Compiled ONLY into the unsandboxed `BRAWD` XPC helper target.
public final class RealBRAWDecoder: BRAWDecoding, @unchecked Sendable {
    public let backendName = "real"
    public let isRealDecoder = true

    private let apiDirectory: String?

    public init(apiDirectory: String? = nil) {
        self.apiDirectory = apiDirectory
    }

    public func probe(fileURL: URL) throws -> ClipMetadata {
        try probe(source: BRAWInputSource(fileURL: fileURL))
    }

    public func probe(source: BRAWInputSource) throws -> ClipMetadata {
        let (clip, info, fileSize) = try openClip(source: source, scale: 1)
        defer { braw_close(clip) }

        return ClipMetadata(
            width: Int(info.width),
            height: Int(info.height),
            frameRate: info.fps,
            frameCount: info.frame_count,
            scaleDivisor: 1,
            audioChannels: Int(info.audio_channels),
            fileSizeBytes: fileSize,
            decoderSource: backendName
        )
    }

    public func decodeRGBAFrame(fileURL: URL, frameIndex: Int64, scale: Int) throws -> DecodedFrame {
        try decodeRGBAFrame(source: BRAWInputSource(fileURL: fileURL), frameIndex: frameIndex, scale: scale)
    }

    public func decodeRGBAFrame(source: BRAWInputSource, frameIndex: Int64, scale: Int) throws -> DecodedFrame {
        guard [1, 2, 4, 8].contains(scale) else {
            throw DecoderBridgeError.invalidScale(scale)
        }
        let (clip, info, _) = try openClip(source: source, scale: scale)
        defer { braw_close(clip) }

        guard frameIndex >= 0, frameIndex < info.frame_count else {
            throw DecoderBridgeError.invalidFrameIndex(frameIndex)
        }

        let width = Int(info.width)
        let height = Int(info.height)
        let byteCount = width * height * 4
        var buffer = Data(count: byteCount)
        let rc = buffer.withUnsafeMutableBytes { raw -> Int32 in
            braw_read_frame(clip, frameIndex, raw.baseAddress, raw.count)
        }
        guard rc == 0 else {
            throw RealBRAWDecoderError.decodeFailed(frameIndex, lastErrorString())
        }
        return DecodedFrame(width: width, height: height, rgbaBytes: buffer, frameIndex: frameIndex)
    }

    public func encodeProxyMP4(fileURL: URL, maxWidth: Int, outputURL: URL) throws {
        try encodeTwoStageProxyMP4(
            source: BRAWInputSource(fileURL: fileURL),
            maxWidth: maxWidth,
            fullOutputURL: outputURL,
            quickOutputURL: nil,
            onQuickReady: {},
            onProgress: { _, _ in },
            isCancelled: { false }
        )
    }

    public func encodeTwoStageProxyMP4(
        fileURL: URL,
        maxWidth: Int,
        fullOutputURL: URL,
        quickOutputURL: URL?,
        onQuickReady: @escaping @Sendable () throws -> Void,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws {
        try encodeTwoStageProxyMP4(
            source: BRAWInputSource(fileURL: fileURL),
            maxWidth: maxWidth,
            fullOutputURL: fullOutputURL,
            quickOutputURL: quickOutputURL,
            onQuickReady: onQuickReady,
            onProgress: onProgress,
            isCancelled: isCancelled
        )
    }

    public func encodeTwoStageProxyMP4(
        source: BRAWInputSource,
        maxWidth: Int,
        fullOutputURL: URL,
        quickOutputURL: URL?,
        onQuickReady: @escaping @Sendable () throws -> Void,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws {
        try encodeTwoStageProxyMP4(
            source: source,
            maxWidth: maxWidth,
            includeAudio: false,
            fullOutputURL: fullOutputURL,
            quickOutputURL: quickOutputURL,
            onQuickReady: onQuickReady,
            onProgress: onProgress,
            isCancelled: isCancelled
        )
    }

    public func encodeTwoStageProxyMP4(
        source: BRAWInputSource,
        maxWidth: Int,
        includeAudio: Bool,
        fullOutputURL: URL,
        quickOutputURL: URL?,
        onQuickReady: @escaping @Sendable () throws -> Void,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws {
        try encodeTwoStageProxyMP4(
            source: source,
            maxWidth: maxWidth,
            includeAudio: includeAudio,
            maxFrames: nil,
            fullOutputURL: fullOutputURL,
            quickOutputURL: quickOutputURL,
            onQuickReady: onQuickReady,
            onProgress: onProgress,
            isCancelled: isCancelled
        )
    }

    public func encodeTwoStageProxyMP4(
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
        // Open at scale=8 first (~9 ms vs ~88 ms at scale=1) to pick optimal proxy scale quickly.
        let (probeClip, probeInfo8, _) = try openClip(source: source, scale: 8)
        let estimatedFullWidth = Int(probeInfo8.width) * 8
        let targetScale = DecoderBridge.proxyScale(sourceWidth: estimatedFullWidth, maxWidth: maxWidth)

        let clip: OpaquePointer
        let info: braw_info
        if targetScale == 8 {
            clip = probeClip
            info = probeInfo8
        } else {
            braw_close(probeClip)
            let reopened = try openClip(source: source, scale: targetScale)
            clip = reopened.0
            info = reopened.1
        }
        defer { braw_close(clip) }

        let width = Int(info.width)
        let height = Int(info.height)
        let byteCount = width * height * 4
        let effectiveFrameCount = min(info.frame_count, max(Int64(1), maxFrames ?? info.frame_count))
        let quickCount = quickOutputURL != nil
            ? ProxyStatus.quickStartFrameCount(totalFrames: effectiveFrameCount, frameRate: info.fps)
            : nil

        var audioSource: ProxyAudioSource?
        if includeAudio {
            var audioInfo = braw_audio_info()
            if braw_get_audio_info(clip, &audioInfo) == 0,
               audioInfo.channels > 0,
               audioInfo.sample_rate > 0,
               audioInfo.sample_count > 0,
               (audioInfo.bit_depth == 16 || audioInfo.bit_depth == 24 || audioInfo.bit_depth == 32) {
                let channels = Int(audioInfo.channels)
                let bitDepth = Int(audioInfo.bit_depth)
                let sampleRate = Int(audioInfo.sample_rate)
                let totalSamples = audioInfo.sample_count
                let bytesPerFrame = channels * (bitDepth / 8)

                audioSource = ProxyAudioSource(
                    sampleRate: sampleRate,
                    totalSampleFrames: totalSamples
                ) { [self] startSample, maxFrames in
                    let clampedMax = max(0, maxFrames)
                    guard clampedMax > 0, startSample < totalSamples else {
                        return Data()
                    }
                    let capacity = clampedMax * bytesPerFrame
                    var rawPCM = Data(count: capacity)
                    var samplesRead: Int32 = 0
                    let rc = rawPCM.withUnsafeMutableBytes { raw -> Int32 in
                        braw_read_audio_samples(
                            clip,
                            startSample,
                            Int32(clampedMax),
                            raw.baseAddress,
                            raw.count,
                            &samplesRead
                        )
                    }
                    guard rc == 0 else {
                        throw RealBRAWDecoderError.decodeFailed(-1, self.lastErrorString())
                    }
                    guard samplesRead > 0 else {
                        return Data()
                    }
                    return try rawPCM.withUnsafeBytes { raw in
                        try AudioDownmixer.downmixToStereoInt16(
                            pcmLittleEndian: raw,
                            channels: channels,
                            bitDepth: bitDepth,
                            sampleFrameCount: Int(samplesRead)
                        )
                    }
                }
            }
        }

        let rawStorage = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 64)
        defer { rawStorage.deallocate() }

        try H264ProxyEncoder.encodeTwoStageMP4FromRawBuffers(
            fullOutputURL: fullOutputURL,
            quickOutputURL: quickCount != nil ? quickOutputURL : nil,
            quickFrameCount: quickCount,
            width: width,
            height: height,
            frameRate: info.fps,
            frameCount: effectiveFrameCount,
            audioSource: audioSource,
            onQuickReady: onQuickReady,
            onProgress: onProgress,
            isCancelled: isCancelled
        ) { frameIndex, consume in
            let rc = braw_read_frame(clip, frameIndex, rawStorage, byteCount)
            guard rc == 0 else {
                throw RealBRAWDecoderError.decodeFailed(frameIndex, lastErrorString())
            }
            let view = UnsafeRawBufferPointer(start: rawStorage, count: byteCount)
            try consume(view)
        }
    }

    public func encodeScrubbingProxyMP4(
        source: BRAWInputSource,
        maxWidth: Int,
        outputURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws {
        let (probeClip, probeInfo8, _) = try openClip(source: source, scale: 8)
        let estimatedFullWidth = Int(probeInfo8.width) * 8
        let targetScale = DecoderBridge.proxyScale(sourceWidth: estimatedFullWidth, maxWidth: maxWidth)

        let clip: OpaquePointer
        let info: braw_info
        if targetScale == 8 {
            clip = probeClip
            info = probeInfo8
        } else {
            braw_close(probeClip)
            let reopened = try openClip(source: source, scale: targetScale)
            clip = reopened.0
            info = reopened.1
        }
        defer { braw_close(clip) }

        let indices = DecoderBridge.scrubbingFrameIndices(totalFrames: info.frame_count, maxSamples: 30)
        guard !indices.isEmpty else {
            throw H264ProxyEncoderError.invalidFrameCount
        }

        let width = Int(info.width)
        let height = Int(info.height)
        let byteCount = width * height * 4
        let rawStorage = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 64)
        defer { rawStorage.deallocate() }

        try H264ProxyEncoder.encodeTwoStageMP4FromRawBuffers(
            fullOutputURL: outputURL,
            quickOutputURL: nil,
            quickFrameCount: nil,
            width: width,
            height: height,
            frameRate: H264ProxyEncoder.scrubbingLoopFrameRate,
            frameCount: Int64(indices.count),
            audioSource: nil,
            maxKeyFrameInterval: 1,
            onQuickReady: {},
            onProgress: onProgress,
            isCancelled: isCancelled
        ) { sampleOffset, consume in
            let targetFrameIndex = indices[Int(sampleOffset)]
            let rc = braw_read_frame(clip, targetFrameIndex, rawStorage, byteCount)
            guard rc == 0 else {
                throw RealBRAWDecoderError.decodeFailed(targetFrameIndex, lastErrorString())
            }
            let view = UnsafeRawBufferPointer(start: rawStorage, count: byteCount)
            try consume(view)
        }
    }

    // MARK: - Private

    private func validatedPath(_ url: URL) throws -> String {
        guard url.isFileURL else {
            throw DecoderBridgeError.invalidPath
        }
        let path = url.standardizedFileURL.path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir),
              !isDir.boolValue,
              FileManager.default.isReadableFile(atPath: path) else {
            throw DecoderBridgeError.fileNotFound
        }
        return path
    }

    private func openClip(source: BRAWInputSource, scale: Int) throws -> (OpaquePointer, braw_info, Int64?) {
        var clipPtr: OpaquePointer?
        let fileSize: Int64?
        let rc: Int32

        if let fd = source.fileDescriptor {
            var st = Darwin.stat()
            fileSize = Darwin.fstat(fd, &st) == 0 ? Int64(st.st_size) : nil
            let displayName = source.fileURL.lastPathComponent
            rc = displayName.withCString { cName in
                if let apiDir = apiDirectory, !apiDir.isEmpty {
                    return apiDir.withCString { cApi in
                        braw_open_fd(fd, cName, cApi, Int32(scale), &clipPtr)
                    }
                }
                return braw_open_fd(fd, cName, nil, Int32(scale), &clipPtr)
            }
        } else {
            let path = try validatedPath(source.fileURL)
            fileSize = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value
            rc = path.withCString { cPath in
                if let apiDir = apiDirectory, !apiDir.isEmpty {
                    return apiDir.withCString { cApi in
                        braw_open_ex(cPath, cApi, Int32(scale), &clipPtr)
                    }
                }
                return braw_open_ex(cPath, nil, Int32(scale), &clipPtr)
            }
        }

        guard rc == 0, let clip = clipPtr else {
            throw RealBRAWDecoderError.openFailed(lastErrorString())
        }

        var info = braw_info()
        let infoRC = braw_get_info(clip, &info)
        guard infoRC == 0 else {
            braw_close(clip)
            throw RealBRAWDecoderError.infoFailed(lastErrorString())
        }
        return (clip, info, fileSize)
    }

    private func lastErrorString() -> String {
        guard let cStr = braw_last_error() else { return "unknown error" }
        let msg = String(cString: cStr)
        return msg.isEmpty ? "unknown error" : msg
    }
}
