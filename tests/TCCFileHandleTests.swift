import Darwin
import Foundation
import Testing
#if canImport(MacBRAWCore)
@testable import MacBRAWCore
#endif

private final class AnonymousServiceListenerDelegate: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    let service: BRAWDServiceCore

    init(service: BRAWDServiceCore) {
        self.service = service
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: BRAWDProtocol.self)
        newConnection.exportedObject = service
        newConnection.resume()
        return true
    }
}

@Suite("TCCFileHandle")
struct TCCFileHandleTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-braw-tcc-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("CacheStore.makeKey(forPath:fileDescriptor:maxWidth:) matches URL key and works inside chmod 0000 directory")
    func cacheKeyFromFileDescriptorMatchesURLAndBypassesPathLookup() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let protectedDir = root.appendingPathComponent("CloudStorageProtected", isDirectory: true)
        try FileManager.default.createDirectory(at: protectedDir, withIntermediateDirectories: true)
        let clip = protectedDir.appendingPathComponent("clip.braw")
        try Data(repeating: 0xAA, count: 4096).write(to: clip)

        let urlKey = try CacheStore.makeKey(forFileAt: clip, maxWidth: 1280)
        let handle = try FileHandle(forReadingFrom: clip)
        defer { try? handle.close() }

        #expect(Darwin.chmod(protectedDir.path, 0) == 0)
        defer { _ = Darwin.chmod(protectedDir.path, mode_t(0o700)) }

        #expect(throws: CacheStoreError.unreadableSourceFile) {
            _ = try CacheStore.makeKey(forFileAt: clip, maxWidth: 1280)
        }

        let fdKey = try CacheStore.makeKey(forPath: clip.path, fileDescriptor: handle.fileDescriptor, maxWidth: 1280)
        #expect(fdKey == urlKey)
    }

    @Test("BRAWDClient passes FileHandle over real NSXPCConnection allowing probe, thumbnail+prewarm, and startProxy/proxyStatus when path traversal is denied")
    func xpcFileHandleAllowsProtectedFolderAccess() async throws {
        final class FDOnlyStubRealDecoder: BRAWDecoding, @unchecked Sendable {
            let backendName = "real"
            let isRealDecoder = true

            func probe(fileURL: URL) throws -> ClipMetadata {
                // Must fail if path-only fallback is called on restricted directory!
                guard FileManager.default.isReadableFile(atPath: fileURL.path) else {
                    throw DecoderBridgeError.fileNotFound
                }
                return ClipMetadata(width: 320, height: 180, frameRate: 24, frameCount: 48, scaleDivisor: 1, audioChannels: 2, decoderSource: "real")
            }

            func decodeRGBAFrame(fileURL: URL, frameIndex: Int64, scale: Int) throws -> DecodedFrame {
                guard FileManager.default.isReadableFile(atPath: fileURL.path) else {
                    throw DecoderBridgeError.fileNotFound
                }
                return DecodedFrame(width: 320, height: 180, rgbaBytes: Data(repeating: 0x7F, count: 320 * 180 * 4), frameIndex: frameIndex)
            }
        }

        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let protectedDir = root.appendingPathComponent("DesktopProtected", isDirectory: true)
        try FileManager.default.createDirectory(at: protectedDir, withIntermediateDirectories: true)
        let clip = protectedDir.appendingPathComponent("protected.braw")
        try Data(repeating: 0xCC, count: 8192).write(to: clip)

        let probeHandle = try FileHandle(forReadingFrom: clip)
        let thumbHandle = try FileHandle(forReadingFrom: clip)
        let proxyHandle = try FileHandle(forReadingFrom: clip)
        defer {
            try? probeHandle.close()
            try? thumbHandle.close()
            try? proxyHandle.close()
        }

        // Deny directory traversal to simulate TCC blocking BRAWD path access.
        #expect(Darwin.chmod(protectedDir.path, 0) == 0)
        defer { _ = Darwin.chmod(protectedDir.path, mode_t(0o700)) }
        #expect(FileManager.default.isReadableFile(atPath: clip.path) == false)

        // First test FakeDecoder over real XPC for probe + thumbnail
        let cache = CacheStore(rootDirectory: root.appendingPathComponent("cache", isDirectory: true))
        let fakeService = BRAWDServiceCore(
            decoderBridge: DecoderBridge(realBackend: nil),
            cacheStore: cache,
            prewarmEnabledProvider: { false }
        )
        let fakeDelegate = AnonymousServiceListenerDelegate(service: fakeService)
        let fakeListener = NSXPCListener.anonymous()
        fakeListener.delegate = fakeDelegate
        fakeListener.resume()
        defer { fakeListener.invalidate() }

        let fakeClient = BRAWDClient(transportMode: .listenerEndpoint(fakeListener.endpoint))

        // Without FileHandle -> must fail because directory is chmod 0000
        await #expect(throws: Error.self) {
            _ = try await fakeClient.probe(path: clip.path, fileHandle: nil)
        }

        // With FileHandle -> must succeed over XPC!
        let meta = try await fakeClient.probe(path: clip.path, fileHandle: probeHandle)
        #expect(meta.fileSizeBytes == 8192)

        let png = try await fakeClient.thumbnailPNG(path: clip.path, fileHandle: thumbHandle, maxPixelSize: 256)
        #expect(Array(png.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        // Now test startProxy + proxyStatus over XPC with a real-capable FD-backed decoder!
        final class FDCapableDecoder: BRAWDecoding, @unchecked Sendable {
            let backendName = "real"
            let isRealDecoder = true

            func probe(fileURL: URL) throws -> ClipMetadata {
                throw DecoderBridgeError.fileNotFound
            }

            func decodeRGBAFrame(fileURL: URL, frameIndex: Int64, scale: Int) throws -> DecodedFrame {
                throw DecoderBridgeError.fileNotFound
            }

            func probe(source: BRAWInputSource) throws -> ClipMetadata {
                let fd = try requireFD(source)
                var buf = [UInt8](repeating: 0, count: 4)
                let n = Darwin.pread(fd, &buf, 4, 0)
                guard n == 4, buf == [0xCC, 0xCC, 0xCC, 0xCC] else {
                    throw DecoderBridgeError.fileNotFound
                }
                return ClipMetadata(width: 320, height: 180, frameRate: 24, frameCount: 12, scaleDivisor: 1, audioChannels: 0, decoderSource: "real")
            }

            func decodeRGBAFrame(source: BRAWInputSource, frameIndex: Int64, scale: Int) throws -> DecodedFrame {
                _ = try requireFD(source)
                return DecodedFrame(width: 320, height: 180, rgbaBytes: Data(repeating: 0x88, count: 320 * 180 * 4), frameIndex: frameIndex)
            }

            private func requireFD(_ source: BRAWInputSource) throws -> Int32 {
                guard let fd = source.fileDescriptor, fd >= 0 else {
                    throw DecoderBridgeError.fileNotFound
                }
                return fd
            }
        }

        let realService = BRAWDServiceCore(
            decoderBridge: DecoderBridge(realBackend: FDCapableDecoder()),
            cacheStore: cache,
            prewarmEnabledProvider: { true }
        )
        let realDelegate = AnonymousServiceListenerDelegate(service: realService)
        let realListener = NSXPCListener.anonymous()
        realListener.delegate = realDelegate
        realListener.resume()
        defer { realListener.invalidate() }

        let realClient = BRAWDClient(transportMode: .listenerEndpoint(realListener.endpoint))

        // Verify thumbnail also triggers background prewarm inside chmod 0000 folder using duplicated FD!
        _ = try await realClient.thumbnailPNG(path: clip.path, fileHandle: proxyHandle, maxPixelSize: 256)
        // Close sender handle right away: BRAWD must have duplicated the FD for prewarm!
        try? proxyHandle.close()

        var completedPath: String?
        for _ in 0..<60 {
            let status = try await realClient.proxyStatus(path: clip.path, maxWidth: 1280)
            if status.state == .fullReady {
                completedPath = status.fullProxyPath
                break
            }
            if status.state == .failed {
                Issue.record("Proxy failed: \(status.errorMessage ?? "unknown")")
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(completedPath != nil)
        if let completedPath {
            #expect(FileManager.default.fileExists(atPath: completedPath))
        }

        // Clear cache and verify direct startProxy + proxyStatus over XPC with FileHandle in chmod 0000 folder!
        try cache.clearManagedCache()
        let directProxyHandle = try FileHandle(forReadingFrom: URL(fileURLWithPath: "/dev/null"))
        try? directProxyHandle.close()
        // Re-open handle by temporarily restoring traversal only to grab FD, then re-locking to 0000:
        _ = Darwin.chmod(protectedDir.path, mode_t(0o700))
        let startHandle = try FileHandle(forReadingFrom: clip)
        #expect(Darwin.chmod(protectedDir.path, 0) == 0)

        _ = try await realClient.startProxy(path: clip.path, fileHandle: startHandle, maxWidth: 1280)
        try? startHandle.close()

        var directDonePath: String?
        for _ in 0..<60 {
            let status = try await realClient.proxyStatus(path: clip.path, maxWidth: 1280)
            if status.state == .fullReady {
                directDonePath = status.fullProxyPath
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(directDonePath != nil)
        _ = FDOnlyStubRealDecoder()
    }
}
