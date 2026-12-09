import AVFoundation
import CoreMedia
import Darwin
import Foundation
import Testing
#if canImport(MacBRAWCore)
@testable import MacBRAWCore
#endif

@Suite("FileHandleAssetResourceLoader")
struct FileHandleAssetResourceLoaderTests {
    @Test("Streams H.264 MP4 from an open OwnedFileDescriptor via AVAssetResourceLoaderDelegate even when path traversal is denied")
    func streamsMP4FromFileDescriptorWithoutPathAccess() async throws {
        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-braw-loader-\(UUID().uuidString)", isDirectory: true)
        let restrictedDir = baseDir.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: restrictedDir, withIntermediateDirectories: true)
        defer {
            Darwin.chmod(restrictedDir.path, 0o700)
            try? FileManager.default.removeItem(at: baseDir)
        }

        let mp4URL = restrictedDir.appendingPathComponent("proxy.mp4")
        try H264ProxyEncoder.encodeMP4(
            outputURL: mp4URL,
            width: 320,
            height: 180,
            frameRate: 24.0,
            frameCount: 6
        ) { idx in
            Data(repeating: UInt8(40 + idx * 20), count: 320 * 180 * 4)
        }

        let rawFD = Darwin.open(mp4URL.path, O_RDONLY)
        #expect(rawFD >= 0)
        var st = Darwin.stat()
        #expect(Darwin.fstat(rawFD, &st) == 0)
        let ownedFD = try OwnedFileDescriptor.duplicating(rawFD)
        Darwin.close(rawFD)

        // Deny directory access so AVURLAsset could never open mp4URL by filesystem path.
        #expect(Darwin.chmod(restrictedDir.path, 0o000) == 0)

        let (asset, loader) = FileHandleAssetResourceLoader.makePlayableAsset(
            ownedFD: ownedFD,
            fileSize: Int64(st.st_size)
        )
        // Retain loader alongside asset asPreviewViewController will do.
        _ = loader

        let isPlayable = try await asset.load(.isPlayable)
        #expect(isPlayable == true)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        #expect(videoTracks.count == 1)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let (cgImage, _) = try await generator.image(at: .zero)
        #expect(cgImage.width == 320)
        #expect(cgImage.height == 180)

        // Also test clamped pread helper against negative and beyond-EOF offsets.
        let tailSlice = loader.readSlice(offset: max(Int64(0), Int64(st.st_size) - 16), length: 1024)
        #expect(tailSlice.count == min(16, Int(st.st_size)))
        let negSlice = loader.readSlice(offset: -10, length: 64)
        #expect(negSlice.isEmpty)
        let eofSlice = loader.readSlice(offset: Int64(st.st_size) + 500, length: 64)
        #expect(eofSlice.isEmpty)
    }
}
