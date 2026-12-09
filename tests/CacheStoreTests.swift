import Foundation
import Testing
#if canImport(MacBRAWCore)
@testable import MacBRAWCore
#endif

@Suite("CacheStore")
struct CacheStoreTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-braw-preview-cache-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Default root directory points to ~/Library/Caches/com.lulamov.BRAWPreview and default limit is 2 GiB")
    func defaultConfiguration() {
        let store = CacheStore()
        #expect(store.maxBytes == 2 * 1024 * 1024 * 1024)
        #expect(store.rootDirectory.path.hasSuffix("/Library/Caches/com.lulamov.BRAWPreview"))
    }

    @Test("Cache key is a 64-char hex SHA-256 and changes with path, size, mtime, or maxWidth")
    func cacheKeySensitivity() {
        let base = CacheKeyInput(path: "/clips/a.braw", fileSize: 1000, modificationTime: 1_700_000_000.0, maxWidth: 1280)
        let same = CacheKeyInput(path: "/clips/a.braw", fileSize: 1000, modificationTime: 1_700_000_000.0, maxWidth: 1280)
        let diffPath = CacheKeyInput(path: "/clips/b.braw", fileSize: 1000, modificationTime: 1_700_000_000.0, maxWidth: 1280)
        let diffSize = CacheKeyInput(path: "/clips/a.braw", fileSize: 1001, modificationTime: 1_700_000_000.0, maxWidth: 1280)
        let diffMtime = CacheKeyInput(path: "/clips/a.braw", fileSize: 1000, modificationTime: 1_700_000_001.0, maxWidth: 1280)
        let diffWidth = CacheKeyInput(path: "/clips/a.braw", fileSize: 1000, modificationTime: 1_700_000_000.0, maxWidth: 960)

        let baseKey = CacheStore.makeKey(for: base)
        #expect(baseKey.count == 64)
        #expect(baseKey.allSatisfy { $0.isHexDigit })
        #expect(baseKey == CacheStore.makeKey(for: same))
        #expect(baseKey != CacheStore.makeKey(for: diffPath))
        #expect(baseKey != CacheStore.makeKey(for: diffSize))
        #expect(baseKey != CacheStore.makeKey(for: diffMtime))
        #expect(baseKey != CacheStore.makeKey(for: diffWidth))
    }

    @Test("Atomic write uses temporary file, renames to final path, and leaves no temp file on failure")
    func atomicWriteAndFailureCleanup() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CacheStore(rootDirectory: dir, maxBytes: 10_000)
        let key = CacheStore.makeKey(for: CacheKeyInput(path: "/a.braw", fileSize: 10, modificationTime: 1, maxWidth: 1280))

        struct WriteBoom: Error {}
        #expect(throws: WriteBoom.self) {
            try store.storeProxyAtomically(forKey: key) { tmpURL in
                #expect(tmpURL.lastPathComponent.hasSuffix(".tmp"))
                try Data("partial".utf8).write(to: tmpURL)
                throw WriteBoom()
            }
        }
        #expect(store.existingProxy(forKey: key) == nil)
        let proxiesDir = dir.appendingPathComponent("proxies", isDirectory: true)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: proxiesDir.path)) ?? []
        #expect(leftovers.isEmpty)

        let payload = Data(repeating: 0xAB, count: 256)
        let finalURL = try store.storeProxyAtomically(forKey: key) { tmpURL in
            #expect(tmpURL.lastPathComponent.hasSuffix(".tmp"))
            try payload.write(to: tmpURL)
        }
        #expect(finalURL.lastPathComponent == "\(key).mp4")
        #expect(store.existingProxy(forKey: key) == finalURL)
        #expect(try Data(contentsOf: finalURL) == payload)
        let remainingAfterSuccess = try FileManager.default.contentsOfDirectory(atPath: proxiesDir.path)
        #expect(remainingAfterSuccess == ["\(key).mp4"])
    }

    @Test("LRU eviction respects configured byte limit and removes least recently used entries first")
    func lruEvictionRespectsLimit() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CacheStore(rootDirectory: dir, maxBytes: 1000)

        let k1 = CacheStore.makeKey(for: CacheKeyInput(path: "/1.braw", fileSize: 1, modificationTime: 1, maxWidth: 1280))
        let k2 = CacheStore.makeKey(for: CacheKeyInput(path: "/2.braw", fileSize: 2, modificationTime: 2, maxWidth: 1280))
        let k3 = CacheStore.makeKey(for: CacheKeyInput(path: "/3.braw", fileSize: 3, modificationTime: 3, maxWidth: 1280))

        let u1 = try store.storeProxyAtomically(forKey: k1) { try Data(repeating: 1, count: 400).write(to: $0) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: u1.path)

        let u2 = try store.storeProxyAtomically(forKey: k2) { try Data(repeating: 2, count: 400).write(to: $0) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2000)], ofItemAtPath: u2.path)

        // Touch k1 via existingProxy so k1 becomes MORE recently used than k2
        #expect(store.existingProxy(forKey: k1) != nil)

        // Adding k3 (400 bytes) brings total to 1200 > 1000, so k2 (oldest access) must be evicted while k1 and k3 remain
        _ = try store.storeProxyAtomically(forKey: k3) { try Data(repeating: 3, count: 400).write(to: $0) }

        #expect(store.existingProxy(forKey: k1) != nil)
        #expect(store.existingProxy(forKey: k2) == nil)
        #expect(store.existingProxy(forKey: k3) != nil)

        let stats = try store.stats()
        #expect(stats.totalManagedBytes == 800)
        #expect(stats.entryCount == 2)
    }

    @Test("Never deletes unknown files inside cache directory or paths outside cache directory")
    func preservesForeignFilesAndRejectsTraversal() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CacheStore(rootDirectory: dir, maxBytes: 500)

        // Path traversal keys must be rejected
        #expect(throws: CacheStoreError.invalidKey) {
            _ = try store.proxyURL(forKey: "../escape")
        }
        #expect(throws: CacheStoreError.invalidKey) {
            _ = try store.proxyURL(forKey: "not-a-sha256")
        }

        // Put an unknown foreign file in proxies/ and root/
        let proxiesDir = dir.appendingPathComponent("proxies", isDirectory: true)
        try FileManager.default.createDirectory(at: proxiesDir, withIntermediateDirectories: true)
        let foreignInProxies = proxiesDir.appendingPathComponent("user-notes.txt")
        let foreignInRoot = dir.appendingPathComponent("important.dat")
        try Data(repeating: 0xFF, count: 2000).write(to: foreignInProxies)
        try Data(repeating: 0xEE, count: 2000).write(to: foreignInRoot)

        let k1 = CacheStore.makeKey(for: CacheKeyInput(path: "/x.braw", fileSize: 1, modificationTime: 1, maxWidth: 1280))
        _ = try store.storeProxyAtomically(forKey: k1) { try Data(repeating: 7, count: 300).write(to: $0) }
        try store.evictIfNeeded()
        try store.clearManagedCache()

        #expect(FileManager.default.fileExists(atPath: foreignInProxies.path))
        #expect(FileManager.default.fileExists(atPath: foreignInRoot.path))
        #expect(store.existingProxy(forKey: k1) == nil)
    }

    @Test("makeKey(forFileAt:maxWidth:) reflects real filesystem size and mtime changes, and symlinks are never deleted")
    func fileKeyAndSymlinkSafety() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clip = dir.appendingPathComponent("sample.braw")
        try Data("abcd".utf8).write(to: clip)
        let k1 = try CacheStore.makeKey(forFileAt: clip, maxWidth: 1280)

        // Change mtime only
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_800_000_000)], ofItemAtPath: clip.path)
        let k2 = try CacheStore.makeKey(forFileAt: clip, maxWidth: 1280)
        #expect(k1 != k2)

        // Change size
        try Data("abcdefgh".utf8).write(to: clip)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_800_000_000)], ofItemAtPath: clip.path)
        let k3 = try CacheStore.makeKey(forFileAt: clip, maxWidth: 1280)
        #expect(k2 != k3)

        // Symlink named like a managed proxy pointing outside cache root must not be deleted
        let cacheRoot = dir.appendingPathComponent("cache", isDirectory: true)
        let proxiesDir = cacheRoot.appendingPathComponent("proxies", isDirectory: true)
        try FileManager.default.createDirectory(at: proxiesDir, withIntermediateDirectories: true)
        let outsideFile = dir.appendingPathComponent("outside.mp4")
        try Data("keep-me".utf8).write(to: outsideFile)
        let fakeSymlink = proxiesDir.appendingPathComponent("\(k3).mp4")
        try FileManager.default.createSymbolicLink(at: fakeSymlink, withDestinationURL: outsideFile)

        let store = CacheStore(rootDirectory: cacheRoot, maxBytes: 1)
        try store.evictIfNeeded()
        try store.clearManagedCache()
        #expect(FileManager.default.fileExists(atPath: outsideFile.path))
    }

    @Test("Mode-scoped cache keys preserve legacy fullVideoPreview digest and separate 5s, scrubbing, and still modes")
    func modeScopedCacheKeysBackwardCompatibility() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let legacy = CacheKeyInput(path: "/clips/a.braw", fileSize: 1000, modificationTime: 1_700_000_000.0, maxWidth: 1280, includeAudio: true)
        let explicitFull = CacheKeyInput(path: "/clips/a.braw", fileSize: 1000, modificationTime: 1_700_000_000.0, maxWidth: 1280, includeAudio: true, mode: .fullVideoPreview)
        let preview5s = CacheKeyInput(path: "/clips/a.braw", fileSize: 1000, modificationTime: 1_700_000_000.0, maxWidth: 1280, includeAudio: true, mode: .videoPreview5s)
        let scrub = CacheKeyInput(path: "/clips/a.braw", fileSize: 1000, modificationTime: 1_700_000_000.0, maxWidth: 1280, includeAudio: false, mode: .scrubbingThumbnails)
        let still = CacheKeyInput(path: "/clips/a.braw", fileSize: 1000, modificationTime: 1_700_000_000.0, maxWidth: 1920, includeAudio: false, mode: .onlyThumbnails)

        let fullKey = CacheStore.makeKey(for: legacy)
        #expect(fullKey == CacheStore.makeKey(for: explicitFull))
        let k5s = CacheStore.makeKey(for: preview5s)
        let kScrub = CacheStore.makeKey(for: scrub)
        let kStill = CacheStore.makeKey(for: still)
        #expect(Set([fullKey, k5s, kScrub, kStill]).count == 4)

        let clip = dir.appendingPathComponent("mode.braw")
        try Data("braw-bytes".utf8).write(to: clip)
        let fd = Darwin.open(clip.path, O_RDONLY)
        defer { if fd >= 0 { Darwin.close(fd) } }
        #expect(
            try CacheStore.makeKey(forFileAt: clip, maxWidth: 1280, includeAudio: false, mode: .videoPreview5s)
            == CacheStore.makeKey(forPath: clip.path, fileDescriptor: fd, maxWidth: 1280, includeAudio: false, mode: .videoPreview5s)
        )
    }

    @Test("Still JPEG storage, isManagedCacheFile security check, and default sandbox path detection")
    func stillImageStorageAndManagedFileValidation() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CacheStore(rootDirectory: dir, maxBytes: 5_000)
        let key = CacheStore.makeKey(for: CacheKeyInput(path: "/still.braw", fileSize: 100, modificationTime: 1, maxWidth: 1920, mode: .onlyThumbnails))
        let stillURL = try store.storeStillImageAtomically(forKey: key) { tmp in
            try Data(repeating: 0xCC, count: 320).write(to: tmp)
        }
        #expect(stillURL.lastPathComponent == "\(key).still.jpg")
        #expect(store.existingStillImage(forKey: key) == stillURL)
        #expect(store.isManagedCacheFile(stillURL) == true)
        #expect(CacheStore.isInsideDefaultSandboxCache(stillURL) == false)

        let defaultStore = CacheStore()
        let defaultCandidate = try defaultStore.proxyURL(forKey: key)
        #expect(CacheStore.isInsideDefaultSandboxCache(defaultCandidate) == true)

        let foreign = store.proxiesDirectory.appendingPathComponent("notes.jpg")
        try Data("foreign".utf8).write(to: foreign)
        #expect(store.isManagedCacheFile(foreign) == false)

        let outside = dir.deletingLastPathComponent().appendingPathComponent("\(key).mp4")
        #expect(store.isManagedCacheFile(outside) == false)

        let stats = try store.stats()
        #expect(stats.entryCount == 1)
        #expect(stats.totalManagedBytes == 320)

        try store.clearManagedCache()
        #expect(store.existingStillImage(forKey: key) == nil)
        #expect(FileManager.default.fileExists(atPath: foreign.path))
    }

    @Test("evictExpiredEntries removes managed entries older than N days and stale temp files while preserving recent and foreign files")
    func autoCleanEvictsExpiredEntries() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CacheStore(rootDirectory: dir, maxBytes: 10_000_000)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fortyDaysAgo = now.addingTimeInterval(-40 * 86_400)
        let tenDaysAgo = now.addingTimeInterval(-10 * 86_400)
        let twoDaysAgo = now.addingTimeInterval(-2 * 86_400)

        let oldProxyKey = CacheStore.makeKey(for: CacheKeyInput(path: "/old.braw", fileSize: 1, modificationTime: 1, maxWidth: 1280))
        let oldStillKey = CacheStore.makeKey(for: CacheKeyInput(path: "/oldstill.braw", fileSize: 2, modificationTime: 2, maxWidth: 1920, mode: .onlyThumbnails))
        let freshProxyKey = CacheStore.makeKey(for: CacheKeyInput(path: "/fresh.braw", fileSize: 3, modificationTime: 3, maxWidth: 1280))

        let oldProxyURL = try store.storeProxyAtomically(forKey: oldProxyKey) { try Data(repeating: 1, count: 200).write(to: $0) }
        let oldStillURL = try store.storeStillImageAtomically(forKey: oldStillKey) { try Data(repeating: 2, count: 150).write(to: $0) }
        let freshProxyURL = try store.storeProxyAtomically(forKey: freshProxyKey) { try Data(repeating: 3, count: 250).write(to: $0) }

        try FileManager.default.setAttributes([.modificationDate: fortyDaysAgo], ofItemAtPath: oldProxyURL.path)
        try FileManager.default.setAttributes([.modificationDate: fortyDaysAgo], ofItemAtPath: oldStillURL.path)
        try FileManager.default.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: freshProxyURL.path)

        let staleTemp = try store.makeTemporaryFileURL(forKey: oldProxyKey, tag: "full")
        try Data("orphan".utf8).write(to: staleTemp)
        try FileManager.default.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: staleTemp.path)

        let foreignOld = store.proxiesDirectory.appendingPathComponent("keep-forever.mov")
        try Data("user-video".utf8).write(to: foreignOld)
        try FileManager.default.setAttributes([.modificationDate: fortyDaysAgo], ofItemAtPath: foreignOld.path)

        // olderThanDays == 0 (Never) must not remove managed entries
        let zeroRemoved = try store.evictExpiredEntries(olderThanDays: 0, now: now)
        #expect(zeroRemoved == 0)
        #expect(FileManager.default.fileExists(atPath: oldProxyURL.path))

        // olderThanDays == 30 removes the two 40-day-old managed files and cleans stale >24h .tmp, keeping 10-day fresh & foreign
        let removedCount = try store.evictExpiredEntries(olderThanDays: 30, now: now)
        #expect(removedCount == 2)
        #expect(!FileManager.default.fileExists(atPath: oldProxyURL.path))
        #expect(!FileManager.default.fileExists(atPath: oldStillURL.path))
        #expect(!FileManager.default.fileExists(atPath: staleTemp.path))
        #expect(FileManager.default.fileExists(atPath: freshProxyURL.path))
        #expect(FileManager.default.fileExists(atPath: foreignOld.path))
    }

    @Test("Cleans AVAssetWriter .tmp.sb-* atomic safe-save artifacts on discardTemporaryFile and clearManagedCache without touching .DS_Store")
    func cleansAVAssetWriterSandboxSidecarTempFiles() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CacheStore(rootDirectory: dir, maxBytes: 10_000_000)
        let key = CacheStore.makeKey(for: CacheKeyInput(path: "/cancel.braw", fileSize: 100, modificationTime: 1, maxWidth: 1280))

        let tempURL = try store.makeTemporaryFileURL(forKey: key, tag: "full")
        let sbSidecarURL = store.proxiesDirectory.appendingPathComponent("\(tempURL.lastPathComponent).sb-dfa0296e-Y1lw7S")
        let dsStoreURL = store.proxiesDirectory.appendingPathComponent(".DS_Store")

        try Data("partial".utf8).write(to: tempURL)
        try Data("avassetwriter-sb-staging".utf8).write(to: sbSidecarURL)
        try Data("finder-metadata".utf8).write(to: dsStoreURL)

        // 1. discardTemporaryFile must remove both the .tmp file and any .tmp.sb-* companion
        store.discardTemporaryFile(tempURL)
        #expect(!FileManager.default.fileExists(atPath: tempURL.path))
        #expect(!FileManager.default.fileExists(atPath: sbSidecarURL.path))
        #expect(FileManager.default.fileExists(atPath: dsStoreURL.path))

        // 2. Orphaned .tmp.sb-* left from a killed process is removed by clearManagedCache, preserving .DS_Store
        let orphanSb = store.proxiesDirectory.appendingPathComponent(".\(key).quick.\(UUID().uuidString).tmp.sb-1234abcd-AbCdEf")
        try Data(repeating: 0xAA, count: 4096).write(to: orphanSb)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-120)],
            ofItemAtPath: orphanSb.path
        )

        try store.clearManagedCache()
        #expect(!FileManager.default.fileExists(atPath: orphanSb.path))
        #expect(FileManager.default.fileExists(atPath: dsStoreURL.path))
    }
}
