import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// RAII wrapper around a duplicated POSIX file descriptor (`F_DUPFD_CLOEXEC`).
/// Closes its descriptor automatically on deinitialization.
public final class OwnedFileDescriptor: @unchecked Sendable {
    public let rawValue: Int32

    private init(takingOwnershipOf fd: Int32) {
        self.rawValue = fd
    }

    public static func duplicating(_ fd: Int32) throws -> OwnedFileDescriptor {
        guard fd >= 0 else {
            throw DecoderBridgeError.fileNotFound
        }
        let dupFD = Darwin.fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard dupFD >= 0 else {
            throw DecoderBridgeError.fileNotFound
        }
        return OwnedFileDescriptor(takingOwnershipOf: dupFD)
    }

    public func duplicate() throws -> OwnedFileDescriptor {
        try Self.duplicating(rawValue)
    }

    deinit {
        if rawValue >= 0 {
            Darwin.close(rawValue)
        }
    }
}

public struct DecodedFrame: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let stride: Int
    public let rgbaBytes: Data
    public let frameIndex: Int64

    public init(width: Int, height: Int, rgbaBytes: Data, frameIndex: Int64) {
        self.width = width
        self.height = height
        self.stride = width * 4
        self.rgbaBytes = rgbaBytes
        self.frameIndex = frameIndex
    }

    public func encodePNG() throws -> Data {
        try encodeImage(utType: UTType.png.identifier as CFString, options: nil, fallbackError: .pngEncodingFailed)
    }

    public func encodeJPEG(quality: Double = 0.90) throws -> Data {
        let clampedQuality = min(1.0, max(0.1, quality))
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: clampedQuality,
        ]
        return try encodeImage(
            utType: UTType.jpeg.identifier as CFString,
            options: options as CFDictionary,
            fallbackError: .jpegEncodingFailed
        )
    }

    private func encodeImage(
        utType: CFString,
        options: CFDictionary?,
        fallbackError: DecoderBridgeError
    ) throws -> Data {
        guard width > 0, height > 0,
              stride == width * 4,
              rgbaBytes.count == stride * height else {
            throw fallbackError
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let provider = CGDataProvider(data: rgbaBytes as CFData),
              let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: stride,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            throw fallbackError
        }

        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            utType,
            1,
            nil
        ) else {
            throw fallbackError
        }
        CGImageDestinationAddImage(destination, cgImage, options)
        guard CGImageDestinationFinalize(destination) else {
            throw fallbackError
        }
        return mutableData as Data
    }
}

public enum DecoderBridgeError: Error, Equatable, Sendable, LocalizedError {
    case invalidPath
    case fileNotFound
    case invalidScale(Int)
    case invalidFrameIndex(Int64)
    case pngEncodingFailed
    case jpegEncodingFailed
    case realDecoderUnavailable

    public var errorDescription: String? {
        switch self {
        case .invalidPath:
            return "Invalid file path."
        case .fileNotFound:
            return "BRAW file was not found or is not readable."
        case .invalidScale(let scale):
            return "Unsupported BRAW scale divisor: \(scale). Expected 1, 2, 4, or 8."
        case .invalidFrameIndex(let index):
            return "Frame index out of range: \(index)."
        case .pngEncodingFailed:
            return "Failed to encode decoded frame to PNG."
        case .jpegEncodingFailed:
            return "Failed to encode decoded frame to JPEG."
        case .realDecoderUnavailable:
            return "Blackmagic RAW SDK decoder is not integrated yet (running with synthetic FakeDecoder)."
        }
    }
}

public struct BRAWInputSource: Sendable {
    public let fileURL: URL
    public let ownedFD: OwnedFileDescriptor?

    public var fileDescriptor: Int32? {
        ownedFD?.rawValue
    }

    public init(fileURL: URL, ownedFD: OwnedFileDescriptor? = nil) {
        self.fileURL = fileURL
        self.ownedFD = ownedFD
    }

    /// Opens a read-only `FileHandle` while respecting security-scoped URLs (e.g. Quick Look / NSOpenPanel).
    public static func openReadOnlyFileHandle(for url: URL) -> FileHandle? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        return try? FileHandle(forReadingFrom: url)
    }
}

public protocol BRAWDecoding: Sendable {
    var backendName: String { get }
    var isRealDecoder: Bool { get }
    func probe(fileURL: URL) throws -> ClipMetadata
    func decodeRGBAFrame(fileURL: URL, frameIndex: Int64, scale: Int) throws -> DecodedFrame
    func probe(source: BRAWInputSource) throws -> ClipMetadata
    func decodeRGBAFrame(source: BRAWInputSource, frameIndex: Int64, scale: Int) throws -> DecodedFrame
    func encodeProxyMP4(fileURL: URL, maxWidth: Int, outputURL: URL) throws
    func encodeTwoStageProxyMP4(
        fileURL: URL,
        maxWidth: Int,
        fullOutputURL: URL,
        quickOutputURL: URL?,
        onQuickReady: @escaping @Sendable () throws -> Void,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws
    func encodeTwoStageProxyMP4(
        source: BRAWInputSource,
        maxWidth: Int,
        includeAudio: Bool,
        fullOutputURL: URL,
        quickOutputURL: URL?,
        onQuickReady: @escaping @Sendable () throws -> Void,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws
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
    ) throws
    func encodeScrubbingProxyMP4(
        source: BRAWInputSource,
        maxWidth: Int,
        outputURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws
}

public extension BRAWDecoding {
    func probe(source: BRAWInputSource) throws -> ClipMetadata {
        try probe(fileURL: source.fileURL)
    }

    func decodeRGBAFrame(source: BRAWInputSource, frameIndex: Int64, scale: Int) throws -> DecodedFrame {
        try decodeRGBAFrame(fileURL: source.fileURL, frameIndex: frameIndex, scale: scale)
    }

    func encodeProxyMP4(fileURL: URL, maxWidth: Int, outputURL: URL) throws {
        try encodeTwoStageProxyMP4(
            source: BRAWInputSource(fileURL: fileURL),
            maxWidth: maxWidth,
            includeAudio: false,
            fullOutputURL: outputURL,
            quickOutputURL: nil,
            onQuickReady: {},
            onProgress: { _, _ in },
            isCancelled: { false }
        )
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
        let meta = try probe(fileURL: fileURL)
        let quickCount = quickOutputURL != nil
            ? ProxyStatus.quickStartFrameCount(totalFrames: meta.frameCount, frameRate: meta.frameRate)
            : nil
        if quickCount == nil {
            try encodeProxyMP4(fileURL: fileURL, maxWidth: maxWidth, outputURL: fullOutputURL)
            onProgress(meta.frameCount, meta.frameCount)
            return
        }
        try encodeTwoStageProxyMP4(
            source: BRAWInputSource(fileURL: fileURL),
            maxWidth: maxWidth,
            includeAudio: false,
            fullOutputURL: fullOutputURL,
            quickOutputURL: quickOutputURL,
            onQuickReady: onQuickReady,
            onProgress: onProgress,
            isCancelled: isCancelled
        )
    }

    func encodeTwoStageProxyMP4(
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

    func encodeTwoStageProxyMP4(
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
        _ = includeAudio
        if source.fileDescriptor == nil && maxFrames == nil {
            try encodeTwoStageProxyMP4(
                fileURL: source.fileURL,
                maxWidth: maxWidth,
                fullOutputURL: fullOutputURL,
                quickOutputURL: quickOutputURL,
                onQuickReady: onQuickReady,
                onProgress: onProgress,
                isCancelled: isCancelled
            )
            return
        }
        let meta = try probe(source: source)
        let effectiveFrames = min(meta.frameCount, max(Int64(1), maxFrames ?? meta.frameCount))
        let quickCount = quickOutputURL != nil
            ? ProxyStatus.quickStartFrameCount(totalFrames: effectiveFrames, frameRate: meta.frameRate)
            : nil
        let scale = DecoderBridge.proxyScale(sourceWidth: meta.width, maxWidth: maxWidth)
        let first = try decodeRGBAFrame(source: source, frameIndex: 0, scale: scale)
        try H264ProxyEncoder.encodeTwoStageMP4FromRawBuffers(
            fullOutputURL: fullOutputURL,
            quickOutputURL: quickCount != nil ? quickOutputURL : nil,
            quickFrameCount: quickCount,
            width: first.width,
            height: first.height,
            frameRate: meta.frameRate,
            frameCount: effectiveFrames,
            onQuickReady: onQuickReady,
            onProgress: onProgress,
            isCancelled: isCancelled
        ) { idx, consume in
            let data = (idx == 0)
                ? first.rgbaBytes
                : try decodeRGBAFrame(source: source, frameIndex: idx, scale: scale).rgbaBytes
            try data.withUnsafeBytes { try consume($0) }
        }
    }

    func encodeScrubbingProxyMP4(
        source: BRAWInputSource,
        maxWidth: Int,
        outputURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws {
        let meta = try probe(source: source)
        let indices = DecoderBridge.scrubbingFrameIndices(totalFrames: meta.frameCount, maxSamples: 30)
        guard let firstIndex = indices.first else {
            throw H264ProxyEncoderError.invalidFrameCount
        }
        let scale = DecoderBridge.proxyScale(sourceWidth: meta.width, maxWidth: maxWidth)
        let first = try decodeRGBAFrame(source: source, frameIndex: firstIndex, scale: scale)
        try H264ProxyEncoder.encodeTwoStageMP4FromRawBuffers(
            fullOutputURL: outputURL,
            quickOutputURL: nil,
            quickFrameCount: nil,
            width: first.width,
            height: first.height,
            frameRate: H264ProxyEncoder.scrubbingLoopFrameRate,
            frameCount: Int64(indices.count),
            audioSource: nil,
            maxKeyFrameInterval: 1,
            onQuickReady: {},
            onProgress: onProgress,
            isCancelled: isCancelled
        ) { sampleOffset, consume in
            let targetFrameIndex = indices[Int(sampleOffset)]
            let data = (sampleOffset == 0)
                ? first.rgbaBytes
                : try decodeRGBAFrame(source: source, frameIndex: targetFrameIndex, scale: scale).rgbaBytes
            try data.withUnsafeBytes { try consume($0) }
        }
    }
}

/// Synthetic decoder used ONLY for unit tests and pre-SDK integration scaffolding.
/// Never claims Blackmagic RAW SDK compatibility.
public struct FakeDecoder: BRAWDecoding, Sendable {
    public static let validScales: Set<Int> = [1, 2, 4, 8]
    public static let syntheticWidth = 1920
    public static let syntheticHeight = 1080
    public static let syntheticFrameCount: Int64 = 120
    public static let syntheticFrameRate: Double = 24.0

    public let backendName = "fake"
    public let isRealDecoder = false

    public init() {}

    public func probe(fileURL: URL) throws -> ClipMetadata {
        try probe(source: BRAWInputSource(fileURL: fileURL))
    }

    public func probe(source: BRAWInputSource) throws -> ClipMetadata {
        let size = try validatedFileSize(source: source)
        return ClipMetadata(
            width: Self.syntheticWidth,
            height: Self.syntheticHeight,
            frameRate: Self.syntheticFrameRate,
            frameCount: Self.syntheticFrameCount,
            scaleDivisor: 1,
            audioChannels: 2,
            fileSizeBytes: size,
            decoderSource: backendName
        )
    }

    public func decodeRGBAFrame(fileURL: URL, frameIndex: Int64, scale: Int) throws -> DecodedFrame {
        try decodeRGBAFrame(source: BRAWInputSource(fileURL: fileURL), frameIndex: frameIndex, scale: scale)
    }

    public func decodeRGBAFrame(source: BRAWInputSource, frameIndex: Int64, scale: Int) throws -> DecodedFrame {
        _ = try validatedFileSize(source: source)
        guard Self.validScales.contains(scale) else {
            throw DecoderBridgeError.invalidScale(scale)
        }
        guard frameIndex >= 0, frameIndex < Self.syntheticFrameCount else {
            throw DecoderBridgeError.invalidFrameIndex(frameIndex)
        }

        let width = max(1, Self.syntheticWidth / scale)
        let height = max(1, Self.syntheticHeight / scale)
        let byteCount = width * height * 4
        var bytes = [UInt8](repeating: 0, count: byteCount)

        // SMPTE-inspired synthetic color bars for test/placeholder visualization
        let bars: [(UInt8, UInt8, UInt8)] = [
            (204, 204, 204),
            (204, 204, 0),
            (0, 204, 204),
            (0, 204, 0),
            (204, 0, 204),
            (204, 0, 0),
            (0, 0, 204),
        ]
        let frameShift = Int(frameIndex % Int64(bars.count))

        for y in 0..<height {
            let shade = UInt8(clamping: 180 + (y * 75) / max(1, height))
            for x in 0..<width {
                let barIndex = ((x * bars.count) / max(1, width) + frameShift) % bars.count
                let color = bars[barIndex]
                let offset = (y * width + x) * 4
                bytes[offset] = UInt8((Int(color.0) * Int(shade)) / 255)
                bytes[offset + 1] = UInt8((Int(color.1) * Int(shade)) / 255)
                bytes[offset + 2] = UInt8((Int(color.2) * Int(shade)) / 255)
                bytes[offset + 3] = 255
            }
        }

        return DecodedFrame(width: width, height: height, rgbaBytes: Data(bytes), frameIndex: frameIndex)
    }

    private func validatedFileSize(source: BRAWInputSource) throws -> Int64 {
        guard source.fileURL.isFileURL else {
            throw DecoderBridgeError.invalidPath
        }
        if let fd = source.fileDescriptor {
            var st = Darwin.stat()
            guard fd >= 0,
                  Darwin.fstat(fd, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFREG else {
                throw DecoderBridgeError.fileNotFound
            }
            return Int64(st.st_size)
        }
        let path = source.fileURL.standardizedFileURL.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              FileManager.default.isReadableFile(atPath: path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? NSNumber else {
            throw DecoderBridgeError.fileNotFound
        }
        return size.int64Value
    }
}

public final class DecoderBridge: Sendable {
    public let backend: any BRAWDecoding

    public init(realBackend: (any BRAWDecoding)? = nil, fallbackBackend: any BRAWDecoding = FakeDecoder()) {
        self.backend = realBackend ?? fallbackBackend
    }

    public var isUsingRealDecoder: Bool {
        backend.isRealDecoder
    }

    public func probe(fileURL: URL) throws -> ClipMetadata {
        try probe(source: BRAWInputSource(fileURL: fileURL))
    }

    public func probe(source: BRAWInputSource) throws -> ClipMetadata {
        if source.fileDescriptor != nil {
            return try backend.probe(source: source)
        }
        return try backend.probe(fileURL: source.fileURL)
    }

    public func thumbnailPNG(fileURL: URL, maxPixelSize: Int) throws -> Data {
        try thumbnailPNG(source: BRAWInputSource(fileURL: fileURL), maxPixelSize: maxPixelSize)
    }

    public func thumbnailPNG(source: BRAWInputSource, maxPixelSize: Int) throws -> Data {
        let metadata = try probe(source: source)
        let targetWidth = max(64, maxPixelSize)
        let scale = Self.recommendedScale(sourceWidth: metadata.width, targetMaxWidth: targetWidth)
        let frameIndex = Self.thumbnailFrameIndex(frameCount: metadata.frameCount)
        let frame: DecodedFrame
        if source.fileDescriptor != nil {
            frame = try backend.decodeRGBAFrame(source: source, frameIndex: frameIndex, scale: scale)
        } else {
            frame = try backend.decodeRGBAFrame(fileURL: source.fileURL, frameIndex: frameIndex, scale: scale)
        }
        return try frame.encodePNG()
    }

    public func stillPreviewJPEG(source: BRAWInputSource, maxPixelSize: Int = 1920) throws -> Data {
        let metadata = try probe(source: source)
        let targetWidth = max(64, maxPixelSize)
        let scale = Self.recommendedScale(sourceWidth: metadata.width, targetMaxWidth: targetWidth)
        let frameIndex = Self.thumbnailFrameIndex(frameCount: metadata.frameCount)
        let frame: DecodedFrame
        if source.fileDescriptor != nil {
            frame = try backend.decodeRGBAFrame(source: source, frameIndex: frameIndex, scale: scale)
        } else {
            frame = try backend.decodeRGBAFrame(fileURL: source.fileURL, frameIndex: frameIndex, scale: scale)
        }
        return try frame.encodeJPEG(quality: 0.90)
    }

    public static func scrubbingFrameIndices(totalFrames: Int64, maxSamples: Int = 30) -> [Int64] {
        guard totalFrames > 0, maxSamples > 0 else { return [] }
        let sampleCount = Int(min(totalFrames, Int64(maxSamples)))
        if sampleCount == 1 {
            return [0]
        }
        let maxIndex = Double(totalFrames - 1)
        let denom = Double(sampleCount - 1)
        return (0..<sampleCount).map { i in
            let idx = Int64(((Double(i) * maxIndex) / denom).rounded())
            return min(max(0, idx), totalFrames - 1)
        }
    }

    public static func preview5sFrameCount(totalFrames: Int64, frameRate: Double) -> Int64 {
        guard totalFrames > 0 else { return 0 }
        let effectiveFPS = (frameRate.isFinite && frameRate > 0) ? frameRate : 24.0
        let fiveSecondFrames = max(Int64(1), Int64((5.0 * effectiveFPS).rounded()))
        return min(totalFrames, fiveSecondFrames)
    }

    public static func thumbnailFrameIndex(frameCount: Int64) -> Int64 {
        guard frameCount > 1 else { return 0 }
        let tenth = Int64(Double(frameCount) * 0.10)
        return min(max(0, tenth), frameCount - 1)
    }

    public static func recommendedScale(sourceWidth: Int, targetMaxWidth: Int) -> Int {
        guard sourceWidth > 0 else { return 8 }
        guard targetMaxWidth > 0 else { return 8 }
        for scale in [8, 4, 2, 1] {
            if (sourceWidth / scale) >= targetMaxWidth {
                return scale
            }
        }
        return 1
    }

    /// Selects the smallest power-of-2 SDK scale divisor (1/2/4/8) so decoded width stays <= maxWidth
    /// (targeting ~960-1280 px proxies for fast encoding and Quick Look scrubbing).
    public static func proxyScale(sourceWidth: Int, maxWidth: Int) -> Int {
        guard sourceWidth > 0, maxWidth > 0 else { return 4 }
        for scale in [1, 2, 4, 8] {
            if (sourceWidth / scale) <= maxWidth {
                return scale
            }
        }
        return 8
    }

    public func encodeProxyMP4(fileURL: URL, maxWidth: Int, outputURL: URL) throws {
        try backend.encodeProxyMP4(fileURL: fileURL, maxWidth: maxWidth, outputURL: outputURL)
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
        includeAudio: Bool = false,
        maxFrames: Int64? = nil,
        fullOutputURL: URL,
        quickOutputURL: URL?,
        onQuickReady: @escaping @Sendable () throws -> Void,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws {
        try backend.encodeTwoStageProxyMP4(
            source: source,
            maxWidth: maxWidth,
            includeAudio: includeAudio,
            maxFrames: maxFrames,
            fullOutputURL: fullOutputURL,
            quickOutputURL: quickOutputURL,
            onQuickReady: onQuickReady,
            onProgress: onProgress,
            isCancelled: isCancelled
        )
    }

    public func encodeScrubbingProxyMP4(
        source: BRAWInputSource,
        maxWidth: Int,
        outputURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws {
        try backend.encodeScrubbingProxyMP4(
            source: source,
            maxWidth: maxWidth,
            outputURL: outputURL,
            onProgress: onProgress,
            isCancelled: isCancelled
        )
    }
}
