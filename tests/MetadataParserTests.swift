import Foundation
import Testing
#if canImport(MacBRAWCore)
@testable import MacBRAWCore
#endif

@Suite("MetadataParser")
struct MetadataParserTests {
    @Test("Parses braw-decode --info JSON output with real clip values")
    func parsesValidInfoJSON() throws {
        let json = Data(#"{"width":4608,"height":2592,"frame_rate":24,"frame_count":4,"scale_divisor":1}"#.utf8)
        let meta = try MetadataParser.parseProbeJSON(json, fileSizeBytes: 13_688_932)

        #expect(meta.width == 4608)
        #expect(meta.height == 2592)
        #expect(meta.frameRate == 24.0)
        #expect(meta.frameCount == 4)
        #expect(meta.scaleDivisor == 1)
        #expect(meta.audioChannels == 0)
        #expect(meta.fileSizeBytes == 13_688_932)
        #expect(meta.decoderSource == "real")
        #expect(!meta.isSynthetic)
        #expect(abs(meta.durationSeconds - (4.0 / 24.0)) < 1e-9)
    }

    @Test("Parses optional audio_channels and fractional frame_rate")
    func parsesAudioAndFractionalFPS() throws {
        let json = Data(#"{"width":4096,"height":2160,"frame_rate":23.9760246,"frame_count":262,"scale_divisor":2,"audio_channels":16,"decoder_source":"fake"}"#.utf8)
        let meta = try MetadataParser.parseProbeJSON(json)

        #expect(meta.width == 4096)
        #expect(meta.height == 2160)
        #expect(meta.scaleDivisor == 2)
        #expect(meta.audioChannels == 16)
        #expect(meta.isSynthetic)
    }

    @Test("Rejects empty, malformed, and out-of-range metadata payloads")
    func rejectsInvalidPayloads() {
        #expect(throws: MetadataParserError.emptyInput) {
            _ = try MetadataParser.parseProbeJSON(Data())
        }
        #expect(throws: MetadataParserError.invalidJSON) {
            _ = try MetadataParser.parseProbeJSON(Data("not json".utf8))
        }
        #expect(throws: MetadataParserError.invalidDimensions) {
            _ = try MetadataParser.parseProbeJSON(Data(#"{"width":0,"height":2160,"frame_rate":24,"frame_count":10,"scale_divisor":1}"#.utf8))
        }
        #expect(throws: MetadataParserError.invalidFrameRate) {
            _ = try MetadataParser.parseProbeJSON(Data(#"{"width":1920,"height":1080,"frame_rate":0,"frame_count":10,"scale_divisor":1}"#.utf8))
        }
        #expect(throws: MetadataParserError.invalidFrameCount) {
            _ = try MetadataParser.parseProbeJSON(Data(#"{"width":1920,"height":1080,"frame_rate":24,"frame_count":0,"scale_divisor":1}"#.utf8))
        }
        #expect(throws: MetadataParserError.invalidScaleDivisor) {
            _ = try MetadataParser.parseProbeJSON(Data(#"{"width":1920,"height":1080,"frame_rate":24,"frame_count":10,"scale_divisor":3}"#.utf8))
        }
    }

    @Test("Validates decoded dimensions are less than or equal to container dimensions")
    func validatesDecodedVsSourceDimensions() throws {
        try MetadataParser.validateDecodedDimensions(decodedWidth: 4608, decodedHeight: 2592, sourceWidth: 4640, sourceHeight: 2624)
        try MetadataParser.validateDecodedDimensions(decodedWidth: 4096, decodedHeight: 2160, sourceWidth: 4128, sourceHeight: 2176)

        #expect(throws: MetadataParserError.decodedExceedsSourceDimensions) {
            try MetadataParser.validateDecodedDimensions(decodedWidth: 5000, decodedHeight: 2160, sourceWidth: 4128, sourceHeight: 2176)
        }
        #expect(throws: MetadataParserError.invalidDimensions) {
            try MetadataParser.validateDecodedDimensions(decodedWidth: 0, decodedHeight: 2160, sourceWidth: 4128, sourceHeight: 2176)
        }
    }
}
