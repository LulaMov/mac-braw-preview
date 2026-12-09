import Foundation
import os
import QuickLookThumbnailing
#if canImport(MacBRAWCore)
import MacBRAWCore
#endif

final class ThumbnailProvider: QLThumbnailProvider {
    private static let logger = Logger(subsystem: BRAWDConstants.thumbnailExtensionBundleIdentifier, category: "ThumbnailProvider")
    private static let tempPrefix = "braw-thumb-"
    private let client = BRAWDClient()

    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, Error?) -> Void
    ) {
        let fileURL = request.fileURL
        let filePath = fileURL.path
        let fileHandle = BRAWInputSource.openReadOnlyFileHandle(for: fileURL)
        let maxSize = request.maximumSize
        let scale = max(request.scale, 1.0)
        let maxPixelSize = max(64, Int((max(maxSize.width, maxSize.height) * scale).rounded()))
        let xpcClient = self.client
        let completion = UncheckedHandlerBox(handler)

        Task {
            defer { try? fileHandle?.close() }
            do {
                let pngData = try await xpcClient.thumbnailPNG(path: filePath, fileHandle: fileHandle, maxPixelSize: maxPixelSize)
                let tempURL = try Self.writeTemporaryPNG(pngData)
                Self.cleanupStaleTempThumbnails(excluding: tempURL)

                let reply = QLThumbnailReply(imageFileURL: tempURL)
                reply.extensionBadge = "BRAW"
                completion.call(reply, nil)
            } catch {
                Self.logger.error("provideThumbnail failed for \(filePath, privacy: .public): \(error.localizedDescription, privacy: .public)")
                completion.call(nil, error)
            }
        }
    }

    private static func writeTemporaryPNG(_ data: Data) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent("\(tempPrefix)\(UUID().uuidString).png", isDirectory: false)
        try data.write(to: url, options: .atomic)
        return url
    }

    private static func cleanupStaleTempThumbnails(excluding keepURL: URL) {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
        guard let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsSubdirectoryDescendants]
        ) else {
            return
        }
        let cutoff = Date().addingTimeInterval(-300)
        for url in entries {
            guard url != keepURL,
                  url.lastPathComponent.hasPrefix(tempPrefix),
                  url.pathExtension == "png",
                  let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  modified < cutoff else {
                continue
            }
            try? fm.removeItem(at: url)
        }
    }
}

private final class UncheckedHandlerBox: @unchecked Sendable {
    private let handler: (QLThumbnailReply?, Error?) -> Void

    init(_ handler: @escaping (QLThumbnailReply?, Error?) -> Void) {
        self.handler = handler
    }

    func call(_ reply: QLThumbnailReply?, _ error: Error?) {
        handler(reply, error)
    }
}
