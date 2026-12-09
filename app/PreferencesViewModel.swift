import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers
#if canImport(MacBRAWCore)
import MacBRAWCore
#endif

enum PreferencesTab: Hashable {
    case preview
    case cache
    case service
}

@MainActor
final class PreferencesViewModel: ObservableObject {
    @Published var selectedTab: PreferencesTab = .preview

    // Preview Creation & Resource Pause
    @Published var isPreviewPaused: Bool
    @Published var previewMode: PreviewCreationMode
    @Published var proxyMaxWidth: Int
    @Published var includeAudio: Bool
    @Published var prewarmOnThumbnail: Bool

    // Cache Configuration & Stats
    @Published var cacheLimitGiB: Double
    @Published var autoCleanDays: Int
    @Published var customCacheDirectoryPath: String?
    @Published var activeCacheDirectoryPath: String
    @Published var usingFallbackCacheDirectory = false
    @Published var cacheStats = CacheStats(totalManagedBytes: 0, entryCount: 0)
    @Published var cacheActionNotice: String?
    @Published var cacheActionIsError = false

    // Live Background Activity
    @Published var activityStatus: BRAWDActivityStatus

    // Service & Quick Look Extensions
    @Published var previewExtensionStatus = ExtensionStatus(
        bundleIdentifier: BRAWDConstants.previewExtensionBundleIdentifier,
        state: .notRegistered
    )
    @Published var thumbnailExtensionStatus = ExtensionStatus(
        bundleIdentifier: BRAWDConstants.thumbnailExtensionBundleIdentifier,
        state: .notRegistered
    )
    @Published var brawdServiceStatus = BRAWDServiceStatus(
        label: BRAWDConstants.xpcServiceName,
        state: .notLoaded,
        configuredProgramPath: nil,
        plistPath: "~/Library/LaunchAgents/\(BRAWDConstants.xpcServiceName).plist"
    )
    @Published var serviceActionNotice: String?
    @Published var isManagingService = false

    // Diagnostic Clip Tester
    @Published var testedFileName: String?
    @Published var testedMetadata: ClipMetadata?
    @Published var testedThumbnail: NSImage?
    @Published var testNotice: String?
    @Published var isTesting = false

    let client = BRAWDClient()
    private let sharedDefaults: UserDefaults

    init() {
        let defaults = UserDefaults(suiteName: CacheSettings.suiteName) ?? .standard
        self.sharedDefaults = defaults

        let paused = CacheSettings.loadPreviewPaused(from: defaults)
        let mode = CacheSettings.loadPreviewMode(from: defaults)
        let limitBytes = CacheSettings.loadLimitBytes(from: defaults)
        let cleanDays = CacheSettings.loadAutoCleanDays(from: defaults)
        let customURL = CacheSettings.loadCustomCacheDirectoryURL(from: defaults)
        let initialStore = CacheStore(rootDirectory: customURL, maxBytes: limitBytes)

        self.isPreviewPaused = paused
        self.previewMode = mode
        self.proxyMaxWidth = CacheSettings.loadProxyMaxWidth(from: defaults)
        self.includeAudio = CacheSettings.loadIncludeAudio(from: defaults)
        self.prewarmOnThumbnail = CacheSettings.loadPrewarmOnThumbnail(from: defaults)
        self.cacheLimitGiB = Double(limitBytes) / Double(1024 * 1024 * 1024)
        self.autoCleanDays = cleanDays
        self.customCacheDirectoryPath = customURL?.path
        self.activeCacheDirectoryPath = initialStore.rootDirectory.path
        self.activityStatus = BRAWDActivityStatus(
            isPaused: paused,
            activeJobCount: 0,
            previewMode: mode,
            cacheDirectoryPath: initialStore.rootDirectory.path,
            usingFallbackCacheDirectory: false
        )

        refreshStatus()
    }

    var cacheOverviewSnapshot: BRAWDCacheOverview {
        let limitBytes = Int64((cacheLimitGiB * Double(1024 * 1024 * 1024)).rounded())
        return BRAWDCacheOverview(
            directoryPath: activeCacheDirectoryPath,
            usingFallbackDirectory: usingFallbackCacheDirectory,
            totalManagedBytes: cacheStats.totalManagedBytes,
            entryCount: cacheStats.entryCount,
            maxBytes: CacheSettings.clampedLimitBytes(limitBytes),
            autoCleanDays: autoCleanDays
        )
    }

    var availableAutoCleanOptions: [Int] {
        var presets = CacheSettings.autoCleanDayPresets
        if !presets.contains(autoCleanDays) {
            presets.append(autoCleanDays)
            presets.sort { lhs, rhs in
                if lhs == 0 { return false }
                if rhs == 0 { return true }
                return lhs < rhs
            }
        }
        return presets
    }

    // MARK: - Preview Creation & Pause Controls

    func setPreviewPaused(_ paused: Bool) {
        isPreviewPaused = paused
        CacheSettings.savePreviewPaused(paused, to: sharedDefaults)
        activityStatus = BRAWDActivityStatus(
            isPaused: paused,
            activeJobCount: paused ? 0 : activityStatus.activeJobCount,
            currentFileName: paused ? nil : activityStatus.currentFileName,
            currentOperation: paused ? nil : activityStatus.currentOperation,
            progress: paused ? nil : activityStatus.progress,
            previewMode: previewMode,
            cacheDirectoryPath: activeCacheDirectoryPath,
            usingFallbackCacheDirectory: usingFallbackCacheDirectory
        )

        let xpcClient = self.client
        Task {
            if let snap = try? await xpcClient.setPaused(paused) {
                self.applyActivitySnapshot(snap)
            }
        }
    }

    func togglePreviewPaused() {
        setPreviewPaused(!isPreviewPaused)
    }

    func updatePreviewMode(_ mode: PreviewCreationMode) {
        previewMode = mode
        CacheSettings.savePreviewMode(mode, to: sharedDefaults)
        activityStatus = BRAWDActivityStatus(
            isPaused: activityStatus.isPaused,
            activeJobCount: activityStatus.activeJobCount,
            currentFileName: activityStatus.currentFileName,
            currentOperation: activityStatus.currentOperation,
            progress: activityStatus.progress,
            previewMode: mode,
            cacheDirectoryPath: activityStatus.cacheDirectoryPath,
            usingFallbackCacheDirectory: activityStatus.usingFallbackCacheDirectory
        )
    }

    func updateProxyMaxWidth(_ width: Int) {
        let normalized = CacheSettings.normalizedProxyMaxWidth(width)
        proxyMaxWidth = normalized
        CacheSettings.saveProxyMaxWidth(normalized, to: sharedDefaults)
    }

    func updateIncludeAudio(_ enabled: Bool) {
        includeAudio = enabled
        CacheSettings.saveIncludeAudio(enabled, to: sharedDefaults)
    }

    func updatePrewarmPreference(_ enabled: Bool) {
        prewarmOnThumbnail = enabled
        CacheSettings.savePrewarmOnThumbnail(enabled, to: sharedDefaults)
    }

    // MARK: - Cache Controls

    func chooseCacheDirectory() {
        let panel = NSOpenPanel()
        panel.title = "Choose Preview Cache Folder"
        panel.prompt = "Select Cache Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let current = URL(fileURLWithPath: activeCacheDirectoryPath, isDirectory: true) as URL? {
            panel.directoryURL = current
        }

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let folderURL = panel.url else { return }
        applyCacheSettings(customDirectoryPath: folderURL.standardizedFileURL.path, autoCleanDays: autoCleanDays)
    }

    func resetCacheDirectoryToDefault() {
        applyCacheSettings(customDirectoryPath: nil, autoCleanDays: autoCleanDays)
    }

    func revealCacheDirectoryInFinder() {
        let dirURL = URL(fileURLWithPath: activeCacheDirectoryPath, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dirURL.path) {
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        }
        NSWorkspace.shared.activateFileViewerSelecting([dirURL])
    }

    func updateAutoCleanDays(_ days: Int) {
        let clamped = CacheSettings.clampedAutoCleanDays(days)
        applyCacheSettings(customDirectoryPath: customCacheDirectoryPath, autoCleanDays: clamped)
    }

    func applyCacheLimit() {
        applyCacheSettings(customDirectoryPath: customCacheDirectoryPath, autoCleanDays: autoCleanDays)
    }

    private func applyCacheSettings(customDirectoryPath: String?, autoCleanDays: Int) {
        cacheActionNotice = nil
        cacheActionIsError = false
        let requestedBytes = Int64((cacheLimitGiB * Double(1024 * 1024 * 1024)).rounded())
        let clampedBytes = CacheSettings.clampedLimitBytes(requestedBytes)
        let clampedDays = CacheSettings.clampedAutoCleanDays(autoCleanDays)
        let normalizedPath = CacheSettings.normalizedCustomCacheDirectoryPath(customDirectoryPath)

        if customDirectoryPath != nil && normalizedPath == nil {
            cacheActionIsError = true
            cacheActionNotice = "Invalid cache folder path."
            return
        }

        let xpcClient = self.client
        let previousCustomPath = self.customCacheDirectoryPath
        Task {
            do {
                let overview = try await xpcClient.applyCacheConfiguration(
                    customDirectoryPath: normalizedPath,
                    maxBytes: clampedBytes,
                    autoCleanDays: clampedDays
                )
                CacheSettings.saveCustomCacheDirectoryPath(normalizedPath, to: self.sharedDefaults)
                CacheSettings.saveLimitBytes(clampedBytes, to: self.sharedDefaults)
                CacheSettings.saveAutoCleanDays(clampedDays, to: self.sharedDefaults)

                self.customCacheDirectoryPath = normalizedPath
                self.cacheLimitGiB = Double(overview.maxBytes) / Double(1024 * 1024 * 1024)
                self.autoCleanDays = overview.autoCleanDays
                self.applyCacheOverview(overview)
                self.cacheActionIsError = false
                self.cacheActionNotice = "Cache preferences updated."
            } catch let error as NSError where error.domain == BRAWDConstants.errorDomain && error.code == BRAWDErrorCode.invalidCacheDirectory {
                self.cacheActionIsError = true
                self.cacheActionNotice = error.localizedDescription
            } catch {
                // Offline fallback when BRAWD LaunchAgent is not currently running: validate only if folder changed.
                var fallbackActive = false
                if let normalizedPath {
                    let proxiesDir = URL(fileURLWithPath: normalizedPath, isDirectory: true)
                        .appendingPathComponent("proxies", isDirectory: true)
                    do {
                        try FileManager.default.createDirectory(at: proxiesDir, withIntermediateDirectories: true)
                        let probe = proxiesDir.appendingPathComponent(".\(UUID().uuidString).writecheck")
                        try Data([0x01]).write(to: probe, options: .atomic)
                        try? FileManager.default.removeItem(at: probe)
                    } catch {
                        if normalizedPath != previousCustomPath {
                            self.cacheActionIsError = true
                            self.cacheActionNotice = "Cannot write to selected folder: \(error.localizedDescription)"
                            return
                        }
                        fallbackActive = true
                    }
                }

                CacheSettings.saveCustomCacheDirectoryPath(normalizedPath, to: self.sharedDefaults)
                CacheSettings.saveLimitBytes(clampedBytes, to: self.sharedDefaults)
                CacheSettings.saveAutoCleanDays(clampedDays, to: self.sharedDefaults)
                self.customCacheDirectoryPath = normalizedPath
                self.cacheLimitGiB = Double(clampedBytes) / Double(1024 * 1024 * 1024)
                self.autoCleanDays = clampedDays

                let store = CacheStore(
                    rootDirectory: fallbackActive ? nil : normalizedPath.map { URL(fileURLWithPath: $0, isDirectory: true) },
                    maxBytes: clampedBytes
                )
                if clampedDays > 0 {
                    _ = try? store.evictExpiredEntries(olderThanDays: clampedDays)
                }
                try? store.evictIfNeeded()
                self.activeCacheDirectoryPath = store.rootDirectory.path
                self.usingFallbackCacheDirectory = fallbackActive
                self.cacheStats = (try? store.stats()) ?? CacheStats(totalManagedBytes: 0, entryCount: 0)
                self.cacheActionIsError = false
                self.cacheActionNotice = "Cache preferences saved."
            }
        }
    }

    func clearCache() {
        cacheActionNotice = nil
        cacheActionIsError = false
        let xpcClient = self.client

        Task {
            if let overview = try? await xpcClient.clearCache() {
                self.applyCacheOverview(overview)
                self.cacheActionNotice = "Cache cleared."
                return
            }

            let customURL = CacheSettings.loadCustomCacheDirectoryURL(from: self.sharedDefaults)
            let limitBytes = CacheSettings.loadLimitBytes(from: self.sharedDefaults)
            let store = CacheStore(rootDirectory: customURL, maxBytes: limitBytes)
            try? store.clearManagedCache()
            self.cacheStats = (try? store.stats()) ?? CacheStats(totalManagedBytes: 0, entryCount: 0)
            self.activeCacheDirectoryPath = store.rootDirectory.path
            self.cacheActionNotice = "Cache cleared."
        }
    }

    // MARK: - Telemetry & Service Status

    func applyActivitySnapshot(_ snapshot: BRAWDActivityStatus) {
        activityStatus = snapshot
        isPreviewPaused = snapshot.isPaused
        previewMode = snapshot.previewMode
        activeCacheDirectoryPath = snapshot.cacheDirectoryPath
        usingFallbackCacheDirectory = snapshot.usingFallbackCacheDirectory
    }

    func applyCacheOverview(_ overview: BRAWDCacheOverview) {
        activeCacheDirectoryPath = overview.directoryPath
        usingFallbackCacheDirectory = overview.usingFallbackDirectory
        cacheStats = CacheStats(
            totalManagedBytes: overview.totalManagedBytes,
            entryCount: overview.entryCount
        )
    }

    func refreshCacheAndActivity() async {
        if let snap = try? await client.activityStatus() {
            applyActivitySnapshot(snap)
        }
        if let overview = try? await client.cacheOverview() {
            applyCacheOverview(overview)
        } else {
            let customURL = CacheSettings.loadCustomCacheDirectoryURL(from: sharedDefaults)
            let limitBytes = CacheSettings.loadLimitBytes(from: sharedDefaults)
            let store = CacheStore(rootDirectory: customURL, maxBytes: limitBytes)
            activeCacheDirectoryPath = store.rootDirectory.path
            cacheStats = (try? store.stats()) ?? CacheStats(totalManagedBytes: 0, entryCount: 0)
        }
    }

    func refreshStatus() {
        let previewID = BRAWDConstants.previewExtensionBundleIdentifier
        let thumbnailID = BRAWDConstants.thumbnailExtensionBundleIdentifier
        let limitBytes = CacheSettings.loadLimitBytes(from: sharedDefaults)
        let customURL = CacheSettings.loadCustomCacheDirectoryURL(from: sharedDefaults)
        let appBundleURL = Bundle.main.bundleURL
        let xpcClient = self.client

        Task.detached(priority: .userInitiated) {
            let preview = ExtensionDiscovery.queryStatus(bundleIdentifier: previewID)
            let thumbnail = ExtensionDiscovery.queryStatus(bundleIdentifier: thumbnailID)
            let service = BRAWDServiceManager.queryStatus(forAppBundle: appBundleURL)
            let remoteOverview = try? await xpcClient.cacheOverview(timeout: 3)
            let remoteActivity = try? await xpcClient.activityStatus(timeout: 3)
            let fallbackStore = CacheStore(rootDirectory: customURL, maxBytes: limitBytes)
            let localStats = (try? fallbackStore.stats()) ?? CacheStats(totalManagedBytes: 0, entryCount: 0)

            await MainActor.run {
                self.previewExtensionStatus = preview
                self.thumbnailExtensionStatus = thumbnail
                self.brawdServiceStatus = service
                if let remoteActivity {
                    self.applyActivitySnapshot(remoteActivity)
                }
                if let remoteOverview {
                    self.applyCacheOverview(remoteOverview)
                } else {
                    self.cacheStats = localStats
                    self.activeCacheDirectoryPath = fallbackStore.rootDirectory.path
                }
            }
        }
    }

    func installOrRepairService() {
        guard !isManagingService else { return }
        isManagingService = true
        serviceActionNotice = nil
        let appBundleURL = Bundle.main.bundleURL

        Task.detached(priority: .userInitiated) {
            do {
                let updated = try BRAWDServiceManager.installOrRepairUserAgent(forAppBundle: appBundleURL)
                await MainActor.run {
                    self.brawdServiceStatus = updated
                    self.serviceActionNotice = "BRAWD background service installed at \(updated.plistPath)."
                    self.isManagingService = false
                }
            } catch {
                await MainActor.run {
                    self.serviceActionNotice = "Failed to install BRAWD service: \(error.localizedDescription)"
                    self.isManagingService = false
                    self.refreshStatus()
                }
            }
        }
    }

    func uninstallService() {
        guard !isManagingService else { return }
        isManagingService = true
        serviceActionNotice = nil
        let appBundleURL = Bundle.main.bundleURL

        Task.detached(priority: .userInitiated) {
            do {
                let updated = try BRAWDServiceManager.uninstallUserAgent(forAppBundle: appBundleURL)
                await MainActor.run {
                    self.brawdServiceStatus = updated
                    self.serviceActionNotice = "User LaunchAgent removed."
                    self.isManagingService = false
                }
            } catch {
                await MainActor.run {
                    self.serviceActionNotice = "Failed to remove BRAWD service: \(error.localizedDescription)"
                    self.isManagingService = false
                    self.refreshStatus()
                }
            }
        }
    }

    func openExtensionSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.ExtensionsPreferences?QuickLook",
            "x-apple.systempreferences:com.apple.ExtensionsPreferences",
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    func chooseAndTestFile() {
        let panel = NSOpenPanel()
        panel.title = "Choose Blackmagic RAW (.braw) File"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var allowedTypes: [UTType] = []
        if let exported = UTType(BRAWDConstants.exportedUTI) {
            allowedTypes.append(exported)
        }
        if let vendor = UTType(BRAWDConstants.vendorUTI) {
            allowedTypes.append(vendor)
        }
        if let extType = UTType(filenameExtension: "braw") {
            allowedTypes.append(extType)
        }
        if !allowedTypes.isEmpty {
            panel.allowedContentTypes = allowedTypes
        }

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let fileURL = panel.url else { return }
        testFile(at: fileURL)
    }

    func testFile(at url: URL) {
        isTesting = true
        testedFileName = url.lastPathComponent
        testedMetadata = nil
        testedThumbnail = nil
        testNotice = "Querying BRAWD over XPC…"

        let path = url.path
        let probeHandle = BRAWInputSource.openReadOnlyFileHandle(for: url)
        let thumbHandle = BRAWInputSource.openReadOnlyFileHandle(for: url)
        let xpcClient = self.client

        Task {
            defer {
                try? probeHandle?.close()
                try? thumbHandle?.close()
            }
            do {
                let metadata = try await xpcClient.probe(path: path, fileHandle: probeHandle)
                let pngData = try? await xpcClient.thumbnailPNG(path: path, fileHandle: thumbHandle, maxPixelSize: 512)
                self.testedMetadata = metadata
                self.testedThumbnail = pngData.flatMap { NSImage(data: $0) }
                if metadata.isSynthetic {
                    self.testNotice = "Response received from BRAWD XPC using synthetic FakeDecoder."
                } else {
                    self.testNotice = "Response received from BRAWD XPC using Blackmagic RAW SDK."
                }
            } catch {
                self.testNotice = "BRAWD XPC request failed: \(error.localizedDescription)"
            }
            self.isTesting = false
            self.refreshStatus()
        }
    }
}
