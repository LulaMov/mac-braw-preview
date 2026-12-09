import CryptoKit
import Darwin
import Foundation

public struct CacheKeyInput: Sendable, Equatable {
    public let path: String
    public let fileSize: Int64
    public let modificationTime: TimeInterval
    public let maxWidth: Int
    public let includeAudio: Bool
    public let mode: PreviewCreationMode

    public init(
        path: String,
        fileSize: Int64,
        modificationTime: TimeInterval,
        maxWidth: Int,
        includeAudio: Bool = false,
        mode: PreviewCreationMode = .fullVideoPreview
    ) {
        self.path = path
        self.fileSize = fileSize
        self.modificationTime = modificationTime
        self.maxWidth = maxWidth
        self.includeAudio = includeAudio
        self.mode = mode
    }
}

public enum CacheStoreError: Error, Equatable, Sendable {
    case invalidLimit
    case pathOutsideCacheDirectory
    case invalidKey
    case atomicRenameFailed(Int32)
    case unreadableSourceFile
}

public struct CacheStats: Sendable, Equatable {
    public let totalManagedBytes: Int64
    public let entryCount: Int

    public init(totalManagedBytes: Int64, entryCount: Int) {
        self.totalManagedBytes = totalManagedBytes
        self.entryCount = entryCount
    }
}

public final class CacheStore: @unchecked Sendable {
    public static let defaultMaxBytes: Int64 = 2 * 1024 * 1024 * 1024 // 2 GiB
    public static let defaultDirectoryRelativePath = "Library/Caches/com.lulamov.BRAWPreview"

    public let rootDirectory: URL
    public let maxBytes: Int64

    private let lock = NSLock()
    private let fileManager: FileManager

    public init(
        rootDirectory: URL? = nil,
        maxBytes: Int64 = CacheStore.defaultMaxBytes,
        fileManager: FileManager = .default
    ) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory.standardizedFileURL
        } else {
            self.rootDirectory = fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent(Self.defaultDirectoryRelativePath, isDirectory: true)
                .standardizedFileURL
        }
        self.maxBytes = max(0, maxBytes)
        self.fileManager = fileManager
    }

    public var proxiesDirectory: URL {
        rootDirectory.appendingPathComponent("proxies", isDirectory: true)
    }

    public static func makeKey(for input: CacheKeyInput) -> String {
        let normalizedMtime = input.modificationTime == 0 ? 0.0 : input.modificationTime
        let audioTag = input.includeAudio ? "\0audio1" : ""
        let modeTag: String
        switch input.mode {
        case .fullVideoPreview:
            modeTag = ""
        case .videoPreview5s:
            modeTag = "\0mode=5s"
        case .scrubbingThumbnails:
            modeTag = "\0mode=scrub30"
        case .onlyThumbnails:
            modeTag = "\0mode=still"
        }
        let canonical = "\(input.path)\0\(input.fileSize)\0\(normalizedMtime.bitPattern)\0\(input.maxWidth)\(audioTag)\(modeTag)"
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func makeKey(
        forFileAt url: URL,
        maxWidth: Int,
        includeAudio: Bool = false,
        mode: PreviewCreationMode = .fullVideoPreview,
        fileManager: FileManager = .default
    ) throws -> String {
        _ = fileManager
        let standardized = url.standardizedFileURL
        var st = Darwin.stat()
        let statRC = standardized.path.withCString { cPath in
            stat(cPath, &st)
        }
        guard statRC == 0,
              (st.st_mode & S_IFMT) == S_IFREG else {
            throw CacheStoreError.unreadableSourceFile
        }
        let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) * 1.0e-9
        let input = CacheKeyInput(
            path: standardized.path,
            fileSize: Int64(st.st_size),
            modificationTime: mtime,
            maxWidth: maxWidth,
            includeAudio: includeAudio,
            mode: mode
        )
        return makeKey(for: input)
    }

    public static func makeKey(
        forPath path: String,
        fileDescriptor: Int32,
        maxWidth: Int,
        includeAudio: Bool = false,
        mode: PreviewCreationMode = .fullVideoPreview
    ) throws -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.hasPrefix("/"), fileDescriptor >= 0 else {
            throw CacheStoreError.unreadableSourceFile
        }
        let standardizedPath = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        var st = Darwin.stat()
        guard Darwin.fstat(fileDescriptor, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG else {
            throw CacheStoreError.unreadableSourceFile
        }
        let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) * 1.0e-9
        let input = CacheKeyInput(
            path: standardizedPath,
            fileSize: Int64(st.st_size),
            modificationTime: mtime,
            maxWidth: maxWidth,
            includeAudio: includeAudio,
            mode: mode
        )
        return makeKey(for: input)
    }

    public static func isInsideDefaultSandboxCache(
        _ url: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        let defaultRoot = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(defaultDirectoryRelativePath, isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        let parentResolved = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let targetResolved = parentResolved + "/" + url.lastPathComponent
        let prefix = defaultRoot.hasSuffix("/") ? defaultRoot : defaultRoot + "/"
        return targetResolved.hasPrefix(prefix)
    }

    public static func isValidKey(_ key: String) -> Bool {
        guard key.count == 64 else { return false }
        return key.utf8.allSatisfy { byte in
            (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102)
        }
    }

    public func proxyURL(forKey key: String) throws -> URL {
        guard Self.isValidKey(key) else {
            throw CacheStoreError.invalidKey
        }
        let candidate = proxiesDirectory.appendingPathComponent("\(key).mp4", isDirectory: false)
        try assertInsideManagedRoot(candidate)
        return candidate
    }

    public func quickProxyURL(forKey key: String) throws -> URL {
        guard Self.isValidKey(key) else {
            throw CacheStoreError.invalidKey
        }
        let candidate = proxiesDirectory.appendingPathComponent("\(key).quick.mp4", isDirectory: false)
        try assertInsideManagedRoot(candidate)
        return candidate
    }

    public func stillImageURL(forKey key: String) throws -> URL {
        guard Self.isValidKey(key) else {
            throw CacheStoreError.invalidKey
        }
        let candidate = proxiesDirectory.appendingPathComponent("\(key).still.jpg", isDirectory: false)
        try assertInsideManagedRoot(candidate)
        return candidate
    }

    public func existingProxy(forKey key: String) -> URL? {
        lock.lock()
        defer { lock.unlock() }

        guard let url = try? proxyURL(forKey: key),
              isManagedRegularFile(at: url) else {
            return nil
        }
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    public func existingQuickProxy(forKey key: String) -> URL? {
        lock.lock()
        defer { lock.unlock() }

        guard let url = try? quickProxyURL(forKey: key),
              isManagedRegularFile(at: url) else {
            return nil
        }
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    public func existingStillImage(forKey key: String) -> URL? {
        lock.lock()
        defer { lock.unlock() }

        guard let url = try? stillImageURL(forKey: key),
              isManagedRegularFile(at: url) else {
            return nil
        }
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    public func isManagedCacheFile(_ url: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isManagedRegularFile(at: url)
    }

    public func removeQuickProxyIfExists(forKey key: String) {
        lock.lock()
        defer { lock.unlock() }

        guard let url = try? quickProxyURL(forKey: key),
              isManagedRegularFile(at: url) else {
            return
        }
        try? safelyRemoveManagedFile(at: url)
    }

    /// Allocates a hidden `.tmp` path strictly inside `proxies/` for multi-stage atomic writes.
    public func makeTemporaryFileURL(forKey key: String, tag: String = "full") throws -> URL {
        lock.lock()
        defer { lock.unlock() }

        guard Self.isValidKey(key) else {
            throw CacheStoreError.invalidKey
        }
        try ensureProxiesDirectory()
        let tempName = ".\(key).\(tag).\(UUID().uuidString).tmp"
        let tempURL = proxiesDirectory.appendingPathComponent(tempName, isDirectory: false)
        try assertInsideManagedRoot(tempURL)
        return tempURL
    }

    /// Atomically promotes a temporary file inside `proxies/` to its final managed cache path.
    @discardableResult
    public func commitTemporaryFile(_ tempURL: URL, toFinalURL finalURL: URL) throws -> URL {
        lock.lock()
        defer { lock.unlock() }

        try assertInsideManagedRoot(tempURL)
        try assertInsideManagedRoot(finalURL)
        guard isManagedProxyFilename(finalURL.lastPathComponent) else {
            throw CacheStoreError.invalidKey
        }
        let rc = Darwin.rename(tempURL.path, finalURL.path)
        guard rc == 0 else {
            throw CacheStoreError.atomicRenameFailed(errno)
        }
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: finalURL.path)
        try evictIfNeededLocked()
        return finalURL
    }

    /// Safely deletes a temporary file created by `makeTemporaryFileURL`, plus any
    /// `<name>.sb-*` safe-save staging companions that AVAssetWriter leaves behind on cancellation.
    public func discardTemporaryFile(_ tempURL: URL) {
        lock.lock()
        defer { lock.unlock() }

        let name = tempURL.lastPathComponent
        guard name.hasPrefix("."), name.hasSuffix(".tmp"), isManagedTemporaryFilename(name) else {
            return
        }
        if fileManager.fileExists(atPath: tempURL.path) {
            try? safelyRemoveManagedFile(at: tempURL)
        }

        let companionPrefix = name + ".sb-"
        let siblings = (try? fileManager.contentsOfDirectory(atPath: tempURL.deletingLastPathComponent().path)) ?? []
        for sibling in siblings where sibling.hasPrefix(companionPrefix) {
            let siblingURL = tempURL.deletingLastPathComponent().appendingPathComponent(sibling, isDirectory: false)
            guard let values = try? siblingURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else {
                continue
            }
            try? safelyRemoveManagedFile(at: siblingURL)
        }
    }

    @discardableResult
    public func storeProxyAtomically(
        forKey key: String,
        writer: (URL) throws -> Void
    ) throws -> URL {
        let finalURL = try proxyURL(forKey: key)
        return try storeAtomically(forKey: key, tag: "full", finalURL: finalURL, writer: writer)
    }

    @discardableResult
    public func storeQuickProxyAtomically(
        forKey key: String,
        writer: (URL) throws -> Void
    ) throws -> URL {
        let finalURL = try quickProxyURL(forKey: key)
        return try storeAtomically(forKey: key, tag: "quick", finalURL: finalURL, writer: writer)
    }

    @discardableResult
    public func storeStillImageAtomically(
        forKey key: String,
        writer: (URL) throws -> Void
    ) throws -> URL {
        let finalURL = try stillImageURL(forKey: key)
        return try storeAtomically(forKey: key, tag: "still", finalURL: finalURL, writer: writer)
    }

    @discardableResult
    public func evictExpiredEntries(olderThanDays: Int, now: Date = Date()) throws -> Int {
        lock.lock()
        defer { lock.unlock() }

        guard olderThanDays > 0 else {
            return 0
        }
        guard fileManager.fileExists(atPath: proxiesDirectory.path) else {
            return 0
        }

        let cutoff = now.addingTimeInterval(-Double(olderThanDays) * 86_400.0)
        let staleTempCutoff = now.addingTimeInterval(-86_400.0)
        var removedManaged = 0

        let entries = try managedEntriesLocked()
        for entry in entries where entry.modifiedAt < cutoff {
            try safelyRemoveManagedFile(at: entry.url)
            removedManaged += 1
        }

        removeManagedTemporaryFilesLocked(olderThan: staleTempCutoff)
        return removedManaged
    }

    public func evictIfNeeded() throws {
        lock.lock()
        defer { lock.unlock() }
        try evictIfNeededLocked()
    }

    public func stats() throws -> CacheStats {
        lock.lock()
        defer { lock.unlock() }
        let entries = try managedEntriesLocked()
        let total = entries.reduce(Int64(0)) { $0 + $1.size }
        return CacheStats(totalManagedBytes: total, entryCount: entries.count)
    }

    public func clearManagedCache() throws {
        lock.lock()
        defer { lock.unlock() }
        let entries = try managedEntriesLocked()
        for entry in entries {
            try safelyRemoveManagedFile(at: entry.url)
        }
        // Orphaned temp/staging files idle for > 60 s (never touching ones an active encode is writing).
        removeManagedTemporaryFilesLocked(olderThan: Date().addingTimeInterval(-60))
    }

    private func removeManagedTemporaryFilesLocked(olderThan cutoff: Date) {
        let urls = (try? fileManager.contentsOfDirectory(
            at: proxiesDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey],
            options: [.skipsSubdirectoryDescendants]
        )) ?? []
        for url in urls {
            guard isManagedTemporaryFilename(url.lastPathComponent),
                  (try? assertInsideManagedRoot(url)) != nil,
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  let modified = values.contentModificationDate,
                  modified < cutoff else {
                continue
            }
            try? safelyRemoveManagedFile(at: url)
        }
    }

    // MARK: - Private

    private struct ManagedEntry {
        let url: URL
        let size: Int64
        let modifiedAt: Date
        let isQuick: Bool
    }

    private func storeAtomically(
        forKey key: String,
        tag: String,
        finalURL: URL,
        writer: (URL) throws -> Void
    ) throws -> URL {
        let tempURL = try makeTemporaryFileURL(forKey: key, tag: tag)
        var committed = false
        defer {
            if !committed {
                discardTemporaryFile(tempURL)
            }
        }
        try writer(tempURL)
        let result = try commitTemporaryFile(tempURL, toFinalURL: finalURL)
        committed = true
        return result
    }

    private func ensureProxiesDirectory() throws {
        if !fileManager.fileExists(atPath: proxiesDirectory.path) {
            try fileManager.createDirectory(at: proxiesDirectory, withIntermediateDirectories: true)
        }
    }

    private func resolvedRootPath() -> String {
        rootDirectory.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func assertInsideManagedRoot(_ url: URL) throws {
        let rootPath = resolvedRootPath()
        let parentResolved = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let targetResolved = parentResolved + "/" + url.lastPathComponent
        let requiredPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard targetResolved.hasPrefix(requiredPrefix) else {
            throw CacheStoreError.pathOutsideCacheDirectory
        }
    }

    private func isManagedProxyFilename(_ filename: String) -> Bool {
        if filename.hasSuffix(".quick.mp4") {
            let stem = String(filename.dropLast(10))
            return Self.isValidKey(stem)
        }
        if filename.hasSuffix(".still.jpg") {
            let stem = String(filename.dropLast(10))
            return Self.isValidKey(stem)
        }
        guard filename.hasSuffix(".mp4") else { return false }
        let stem = String(filename.dropLast(4))
        return Self.isValidKey(stem)
    }

    /// Matches `.<64-hex>.<tag>.<uuid>.tmp` and AVAssetWriter safe-save companions `.<...>.tmp.sb-*`.
    private func isManagedTemporaryFilename(_ filename: String) -> Bool {
        guard filename.hasPrefix("."),
              filename.hasSuffix(".tmp") || filename.contains(".tmp.sb-") else { return false }
        let parts = filename.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
        guard let first = parts.first else { return false }
        return Self.isValidKey(String(first))
    }

    private func isManagedRegularFile(at url: URL) -> Bool {
        guard isManagedProxyFilename(url.lastPathComponent) else { return false }
        guard (try? assertInsideManagedRoot(url)) != nil else { return false }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true,
              values.isSymbolicLink != true else {
            return false
        }
        return true
    }

    private func managedEntriesLocked() throws -> [ManagedEntry] {
        guard fileManager.fileExists(atPath: proxiesDirectory.path) else {
            return []
        }
        let urls = try fileManager.contentsOfDirectory(
            at: proxiesDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsSubdirectoryDescendants]
        )

        var entries: [ManagedEntry] = []
        for url in urls {
            guard isManagedRegularFile(at: url) else { continue }
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values.fileSize ?? 0)
            let modified = values.contentModificationDate ?? .distantPast
            let isQuick = url.lastPathComponent.hasSuffix(".quick.mp4")
            entries.append(ManagedEntry(url: url, size: size, modifiedAt: modified, isQuick: isQuick))
        }
        return entries
    }

    private func safelyRemoveManagedFile(at url: URL) throws {
        try assertInsideManagedRoot(url)
        try fileManager.removeItem(at: url)
    }

    private func evictIfNeededLocked() throws {
        var entries = try managedEntriesLocked()
        var totalBytes = entries.reduce(Int64(0)) { $0 + $1.size }
        guard totalBytes > maxBytes else { return }

        entries.sort { lhs, rhs in
            if lhs.isQuick != rhs.isQuick {
                return lhs.isQuick && !rhs.isQuick
            }
            if lhs.modifiedAt != rhs.modifiedAt {
                return lhs.modifiedAt < rhs.modifiedAt
            }
            return lhs.url.lastPathComponent < rhs.url.lastPathComponent
        }

        for entry in entries {
            guard totalBytes > maxBytes else { break }
            try safelyRemoveManagedFile(at: entry.url)
            totalBytes -= entry.size
        }
    }
}
