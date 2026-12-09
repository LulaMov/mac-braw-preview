import Foundation

public struct ClipMetadata: Codable, Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let frameRate: Double
    public let frameCount: Int64
    public let scaleDivisor: Int
    public let audioChannels: Int
    public let fileSizeBytes: Int64?
    public let decoderSource: String

    public init(
        width: Int,
        height: Int,
        frameRate: Double,
        frameCount: Int64,
        scaleDivisor: Int = 1,
        audioChannels: Int = 0,
        fileSizeBytes: Int64? = nil,
        decoderSource: String = "real"
    ) {
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.frameCount = frameCount
        self.scaleDivisor = scaleDivisor
        self.audioChannels = audioChannels
        self.fileSizeBytes = fileSizeBytes
        self.decoderSource = decoderSource
    }

    public var durationSeconds: Double {
        guard frameRate.isFinite, frameRate > 0, frameCount > 0 else { return 0 }
        return Double(frameCount) / frameRate
    }

    public var isSynthetic: Bool {
        decoderSource != "real"
    }

    enum CodingKeys: String, CodingKey {
        case width
        case height
        case frameRate = "frame_rate"
        case frameCount = "frame_count"
        case scaleDivisor = "scale_divisor"
        case audioChannels = "audio_channels"
        case fileSizeBytes = "file_size_bytes"
        case decoderSource = "decoder_source"
    }
}

public enum MetadataParserError: Error, Equatable, Sendable {
    case emptyInput
    case invalidJSON
    case invalidDimensions
    case invalidFrameRate
    case invalidFrameCount
    case invalidScaleDivisor
    case decodedExceedsSourceDimensions
}

public enum MetadataParser {
    public static let allowedScaleDivisors: Set<Int> = [1, 2, 4, 8]

    private struct RawProbePayload: Decodable {
        let width: Int
        let height: Int
        let frameRate: Double
        let frameCount: Int64
        let scaleDivisor: Int?
        let audioChannels: Int?
        let fileSizeBytes: Int64?
        let decoderSource: String?

        enum CodingKeys: String, CodingKey {
            case width
            case height
            case frameRate = "frame_rate"
            case frameCount = "frame_count"
            case scaleDivisor = "scale_divisor"
            case audioChannels = "audio_channels"
            case fileSizeBytes = "file_size_bytes"
            case decoderSource = "decoder_source"
        }
    }

    public static func parseProbeJSON(
        _ data: Data,
        fileSizeBytes: Int64? = nil,
        defaultDecoderSource: String = "real"
    ) throws -> ClipMetadata {
        let trimmedText = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            throw MetadataParserError.emptyInput
        }

        let payload: RawProbePayload
        do {
            payload = try JSONDecoder().decode(RawProbePayload.self, from: Data(trimmedText.utf8))
        } catch {
            throw MetadataParserError.invalidJSON
        }

        guard payload.width > 0, payload.height > 0 else {
            throw MetadataParserError.invalidDimensions
        }
        guard payload.frameRate.isFinite, payload.frameRate > 0 else {
            throw MetadataParserError.invalidFrameRate
        }
        guard payload.frameCount > 0 else {
            throw MetadataParserError.invalidFrameCount
        }
        let scaleDivisor = payload.scaleDivisor ?? 1
        guard allowedScaleDivisors.contains(scaleDivisor) else {
            throw MetadataParserError.invalidScaleDivisor
        }

        let audioChannels = max(0, payload.audioChannels ?? 0)
        return ClipMetadata(
            width: payload.width,
            height: payload.height,
            frameRate: payload.frameRate,
            frameCount: payload.frameCount,
            scaleDivisor: scaleDivisor,
            audioChannels: audioChannels,
            fileSizeBytes: payload.fileSizeBytes ?? fileSizeBytes,
            decoderSource: payload.decoderSource ?? defaultDecoderSource
        )
    }

    public static func validateDecodedDimensions(
        decodedWidth: Int,
        decodedHeight: Int,
        sourceWidth: Int,
        sourceHeight: Int
    ) throws {
        guard decodedWidth > 0, decodedHeight > 0, sourceWidth > 0, sourceHeight > 0 else {
            throw MetadataParserError.invalidDimensions
        }
        guard decodedWidth <= sourceWidth, decodedHeight <= sourceHeight else {
            throw MetadataParserError.decodedExceedsSourceDimensions
        }
    }
}
