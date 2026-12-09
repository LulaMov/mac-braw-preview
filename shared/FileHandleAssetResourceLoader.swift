import AVFoundation
import Darwin
import Foundation
import UniformTypeIdentifiers

/// Serves an H.264 `.mp4` byte-range stream to `AVURLAsset` / `AVPlayer` directly from an open
/// POSIX file descriptor (`pread`) passed across XPC, allowing a sandboxed Quick Look extension
/// to play proxies stored in arbitrary user-chosen cache folders without copying video files or using private SPI.
public final class FileHandleAssetResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    public static let urlScheme = "brawcache"

    public let ownedFD: OwnedFileDescriptor
    public let fileSize: Int64
    public let contentType: String
    private let loaderQueue: DispatchQueue

    public init(
        ownedFD: OwnedFileDescriptor,
        fileSize: Int64,
        contentType: String = UTType.mpeg4Movie.identifier
    ) {
        self.ownedFD = ownedFD
        self.fileSize = max(0, fileSize)
        self.contentType = contentType
        self.loaderQueue = DispatchQueue(
            label: "com.lulamov.BRAWPreview.assetLoader.\(UUID().uuidString)",
            qos: .userInitiated
        )
        super.init()
    }

    public static func makePlayableAsset(
        ownedFD: OwnedFileDescriptor,
        fileSize: Int64
    ) -> (asset: AVURLAsset, loader: FileHandleAssetResourceLoader) {
        let loader = FileHandleAssetResourceLoader(ownedFD: ownedFD, fileSize: fileSize)
        let customURL = URL(string: "\(urlScheme)://proxy/\(UUID().uuidString).mp4")!
        let asset = AVURLAsset(url: customURL)
        asset.resourceLoader.setDelegate(loader, queue: loader.loaderQueue)
        return (asset, loader)
    }

    public func readSlice(offset: Int64, length: Int) -> Data {
        guard offset >= 0, offset < fileSize, length > 0 else {
            return Data()
        }
        let clampedCount = Int(min(Int64(length), fileSize - offset))
        guard clampedCount > 0 else {
            return Data()
        }
        var buffer = Data(count: clampedCount)
        let bytesRead: Int = buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return 0 }
            var total = 0
            while total < clampedCount {
                let rc = Darwin.pread(
                    ownedFD.rawValue,
                    base.advanced(by: total),
                    clampedCount - total,
                    off_t(offset) + off_t(total)
                )
                if rc > 0 {
                    total += rc
                } else if rc == -1 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            return total
        }
        if bytesRead <= 0 {
            return Data()
        }
        if bytesRead < clampedCount {
            buffer.removeSubrange(bytesRead..<clampedCount)
        }
        return buffer
    }

    public func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        _ = resourceLoader
        guard loadingRequest.request.url?.scheme == Self.urlScheme else {
            return false
        }

        if let infoRequest = loadingRequest.contentInformationRequest {
            infoRequest.contentType = contentType
            infoRequest.contentLength = fileSize
            infoRequest.isByteRangeAccessSupported = true
        }

        if let dataRequest = loadingRequest.dataRequest {
            let startOffset = max(
                Int64(0),
                dataRequest.currentOffset != 0 ? dataRequest.currentOffset : dataRequest.requestedOffset
            )
            let endOffset: Int64
            if dataRequest.requestsAllDataToEndOfResource {
                endOffset = fileSize
            } else {
                let requestedLen = Int64(max(0, dataRequest.requestedLength))
                endOffset = min(fileSize, dataRequest.requestedOffset + requestedLen)
            }

            let chunkSize = 256 * 1024
            var cursor = startOffset
            while cursor < endOffset && !loadingRequest.isCancelled {
                let want = Int(min(Int64(chunkSize), endOffset - cursor))
                let slice = readSlice(offset: cursor, length: want)
                if slice.isEmpty {
                    break
                }
                dataRequest.respond(with: slice)
                cursor += Int64(slice.count)
            }
        }

        if !loadingRequest.isCancelled {
            loadingRequest.finishLoading()
        }
        return true
    }
}
