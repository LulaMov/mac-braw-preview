import Darwin
import Foundation

public final class BRAWDServiceCore: NSObject, BRAWDProtocol, @unchecked Sendable {
    public let decoderBridge: DecoderBridge
    public let prewarmMaxWidth: Int

    public var cacheStore: CacheStore {
        resolveActiveCacheStore().store
    }

    private let workQueue = DispatchQueue(
        label: "com.lulamov.BRAWPreview.BRAWD.work",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private struct UncheckedDefaultsBox: @unchecked Sendable {
        let defaults: UserDefaults
    }

    private struct RequestSignature: Hashable {
        let path: String
        let maxWidth: Int
        let includeAudio: Bool
        let mode: PreviewCreationMode
    }

    private struct LightweightOperation {
        let fileName: String
        let operation: String
        let startedAt: Date
    }

    private final class ProxyJob: @unchecked Sendable {
        let key: String
        let fileName: String
        let mode: PreviewCreationMode
        let store: CacheStore
        let token = PrewarmCancellationToken()
        var status: ProxyStatus
        var foregroundConsumers: Int
        var isBackgroundPrewarm: Bool
        var quickCommitted = false
        var fullWaiters: [@Sendable (URL?, NSError?) -> Void] = []

        init(
            key: String,
            fileName: String,
            mode: PreviewCreationMode,
            store: CacheStore,
            foregroundConsumers: Int,
            isBackgroundPrewarm: Bool
        ) {
            self.key = key
            self.fileName = fileName
            self.mode = mode
            self.store = store
            self.status = ProxyStatus(state: .encoding, previewMode: mode)
            self.foregroundConsumers = foregroundConsumers
            self.isBackgroundPrewarm = isBackgroundPrewarm
        }
    }

    private let jobsLock = NSLock()
    private var activeJobs: [String: ProxyJob] = [:]
    private var lightweightOperations: [UUID: LightweightOperation] = [:]
    private var recentStatuses: [String: ProxyStatus] = [:]
    private var recentKeysByRequest: [RequestSignature: String] = [:]

    private let cacheLock = NSLock()
    private let fixedCacheStore: CacheStore?
    private let settingsDefaults: UserDefaults?
    private let defaultCacheRootOverride: URL?
    private var cachedDynamicStore: CacheStore?
    private var cachedDynamicRootPath: String?
    private var cachedDynamicLimitBytes: Int64 = -1
    private var cachedUsingFallbackDirectory = false
    private var lastAutoCleanDate: Date = .distantPast
    private var inMemoryPaused = false
    private var inMemoryAutoCleanDays = CacheSettings.defaultAutoCleanDays

    private let proxyMaxWidthProvider: @Sendable () -> Int
    private let includeAudioProvider: @Sendable () -> Bool
    private let previewModeProvider: @Sendable () -> PreviewCreationMode
    private let postDistributedNotifications: Bool
    private var prewarmScheduler: PrewarmScheduler!

    public init(
        decoderBridge: DecoderBridge = DecoderBridge(),
        cacheStore: CacheStore? = nil,
        settingsDefaults: UserDefaults? = nil,
        defaultCacheRootOverride: URL? = nil,
        prewarmMaxWidth: Int = BRAWDConstants.defaultProxyMaxWidth,
        prewarmEnabledProvider: (@Sendable () -> Bool)? = nil,
        proxyMaxWidthProvider: (@Sendable () -> Int)? = nil,
        includeAudioProvider: (@Sendable () -> Bool)? = nil,
        previewModeProvider: (@Sendable () -> PreviewCreationMode)? = nil,
        postDistributedNotifications: Bool = false
    ) {
        self.decoderBridge = decoderBridge
        self.fixedCacheStore = cacheStore
        self.settingsDefaults = settingsDefaults
        self.defaultCacheRootOverride = defaultCacheRootOverride
        self.prewarmMaxWidth = prewarmMaxWidth
        self.postDistributedNotifications = postDistributedNotifications

        let defaultsBox = settingsDefaults.map(UncheckedDefaultsBox.init)

        if let proxyMaxWidthProvider {
            self.proxyMaxWidthProvider = proxyMaxWidthProvider
        } else if let defaultsBox {
            self.proxyMaxWidthProvider = {
                CacheSettings.loadProxyMaxWidth(from: defaultsBox.defaults)
            }
        } else {
            self.proxyMaxWidthProvider = {
                let defaults = UserDefaults(suiteName: CacheSettings.suiteName) ?? .standard
                return CacheSettings.loadProxyMaxWidth(from: defaults)
            }
        }

        if let includeAudioProvider {
            self.includeAudioProvider = includeAudioProvider
        } else if let defaultsBox {
            self.includeAudioProvider = {
                CacheSettings.loadIncludeAudio(from: defaultsBox.defaults)
            }
        } else {
            self.includeAudioProvider = {
                CacheSettings.loadIncludeAudio(from: .standard)
            }
        }

        if let previewModeProvider {
            self.previewModeProvider = previewModeProvider
        } else if let defaultsBox {
            self.previewModeProvider = {
                CacheSettings.loadPreviewMode(from: defaultsBox.defaults)
            }
        } else {
            self.previewModeProvider = { .fullVideoPreview }
        }

        super.init()

        let basePrewarmProvider: @Sendable () -> Bool
        if let prewarmEnabledProvider {
            basePrewarmProvider = prewarmEnabledProvider
        } else if let defaultsBox {
            basePrewarmProvider = {
                CacheSettings.loadPrewarmOnThumbnail(from: defaultsBox.defaults)
            }
        } else {
            basePrewarmProvider = { CacheSettings.defaultPrewarmOnThumbnail }
        }

        self.prewarmScheduler = PrewarmScheduler(
            isEnabledProvider: { [weak self] in
                guard let self else { return false }
                if self.currentIsPaused() { return false }
                let mode = self.previewModeProvider()
                guard mode.supportsPrewarm else { return false }
                return basePrewarmProvider()
            }
        ) { [weak self] path, ownedFD, maxWidth, prewarmToken in
            self?.runBackgroundPrewarm(path: path, ownedFD: ownedFD, maxWidth: maxWidth, prewarmToken: prewarmToken)
        }

        _ = resolveActiveCacheStore(forceAutoClean: true)
    }

    // MARK: - BRAWDProtocol

    public func probe(path: String, reply: @escaping @Sendable (Data?, NSError?) -> Void) {
        probe(path: path, fileHandle: nil, reply: reply)
    }

    public func probe(path: String, fileHandle: FileHandle?, reply: @escaping @Sendable (Data?, NSError?) -> Void) {
        let capturedFD = Self.duplicateIncomingHandle(fileHandle)
        workQueue.async { [self] in
            do {
                let source = try validatedSource(from: path, ownedFD: capturedFD)
                let opID = beginLightweightOperation(fileName: source.fileURL.lastPathComponent, operation: "Inspecting")
                defer { endLightweightOperation(opID) }
                let metadata = try decoderBridge.probe(source: source)
                let data = try JSONEncoder().encode(metadata)
                reply(data, nil)
            } catch {
                reply(nil, BRAWDErrorBridge.from(error))
            }
        }
    }

    public func proxy(path: String, maxWidth: Int, reply: @escaping @Sendable (URL?, NSError?) -> Void) {
        proxy(path: path, fileHandle: nil, maxWidth: maxWidth, reply: reply)
    }

    public func proxy(path: String, fileHandle: FileHandle?, maxWidth: Int, reply: @escaping @Sendable (URL?, NSError?) -> Void) {
        let capturedFD = Self.duplicateIncomingHandle(fileHandle)
        workQueue.async { [self] in
            let source: BRAWInputSource
            let mode = previewModeProvider()
            let (keyWidth, keyAudio) : (Int, Bool)
            let key: String
            let store = resolveActiveCacheStore().store
            do {
                (keyWidth, keyAudio) = try resolveKeyParameters(requestedMaxWidth: maxWidth, mode: mode)
                source = try validatedSource(from: path, ownedFD: capturedFD)
                key = try makeAndRecordKey(for: source, maxWidth: keyWidth, includeAudio: keyAudio, mode: mode)
            } catch {
                reply(nil, BRAWDErrorBridge.from(error))
                return
            }

            if mode == .onlyThumbnails {
                if let existingStill = store.existingStillImage(forKey: key) {
                    reply(existingStill, nil)
                    return
                }
            } else if let existing = store.existingProxy(forKey: key) {
                reply(existing, nil)
                return
            }

            if currentIsPaused() {
                reply(
                    nil,
                    BRAWDErrorBridge.makeNSError(
                        code: BRAWDErrorCode.previewCreationPaused,
                        message: "Preview creation is paused."
                    )
                )
                return
            }

            guard decoderBridge.isUsingRealDecoder else {
                reply(nil, BRAWDErrorBridge.from(DecoderBridgeError.realDecoderUnavailable))
                return
            }

            prewarmScheduler.cancelAllExcept(key: key)
            let jobToRun = joinOrCreateJob(
                key: key,
                fileName: source.fileURL.lastPathComponent,
                mode: mode,
                store: store,
                isForeground: true,
                fullWaiter: reply
            )
            if let jobToRun {
                executeProxyJob(
                    jobToRun,
                    source: source,
                    maxWidth: keyWidth,
                    includeAudio: keyAudio,
                    externalToken: nil
                )
            }
        }
    }

    public func startProxy(path: String, maxWidth: Int, reply: @escaping @Sendable (Data?, NSError?) -> Void) {
        startProxy(path: path, fileHandle: nil, maxWidth: maxWidth, reply: reply)
    }

    public func startProxy(path: String, fileHandle: FileHandle?, maxWidth: Int, reply: @escaping @Sendable (Data?, NSError?) -> Void) {
        let capturedFD = Self.duplicateIncomingHandle(fileHandle)
        workQueue.async { [self] in
            do {
                let mode = previewModeProvider()
                let (keyWidth, keyAudio) = try resolveKeyParameters(requestedMaxWidth: maxWidth, mode: mode)
                let source = try validatedSource(from: path, ownedFD: capturedFD)
                let key = try makeAndRecordKey(for: source, maxWidth: keyWidth, includeAudio: keyAudio, mode: mode)
                let store = resolveActiveCacheStore().store

                if let cachedStatus = existingCachedStatus(forKey: key, mode: mode, store: store) {
                    reply(try JSONEncoder().encode(cachedStatus), nil)
                    return
                }

                if currentIsPaused() {
                    let pausedStatus = ProxyStatus(state: .paused, previewMode: mode)
                    reply(try JSONEncoder().encode(pausedStatus), nil)
                    return
                }

                guard decoderBridge.isUsingRealDecoder else {
                    throw DecoderBridgeError.realDecoderUnavailable
                }

                prewarmScheduler.cancelAllExcept(key: key)
                let jobToRun = joinOrCreateJob(
                    key: key,
                    fileName: source.fileURL.lastPathComponent,
                    mode: mode,
                    store: store,
                    isForeground: true,
                    fullWaiter: nil
                )
                let currentStatus = currentStatusSnapshot(forKey: key, mode: mode, store: store)
                reply(try JSONEncoder().encode(currentStatus), nil)

                if let jobToRun {
                    workQueue.async { [self] in
                        executeProxyJob(
                            jobToRun,
                            source: source,
                            maxWidth: keyWidth,
                            includeAudio: keyAudio,
                            externalToken: nil
                        )
                    }
                }
            } catch {
                reply(nil, BRAWDErrorBridge.from(error))
            }
        }
    }

    public func proxyStatus(path: String, maxWidth: Int, reply: @escaping @Sendable (Data?, NSError?) -> Void) {
        do {
            let mode = previewModeProvider()
            let (keyWidth, keyAudio) = try resolveKeyParameters(requestedMaxWidth: maxWidth, mode: mode)
            let key = try resolveLookupKey(path: path, maxWidth: keyWidth, includeAudio: keyAudio, mode: mode)
            let store = resolveActiveCacheStore().store
            let status = currentStatusSnapshot(forKey: key, mode: mode, store: store)
            reply(try JSONEncoder().encode(status), nil)
        } catch {
            reply(nil, BRAWDErrorBridge.from(error))
        }
    }

    public func cancelProxy(path: String, maxWidth: Int, reply: @escaping @Sendable (Bool) -> Void) {
        let mode = previewModeProvider()
        guard let (keyWidth, keyAudio) = try? resolveKeyParameters(requestedMaxWidth: maxWidth, mode: mode),
              let key = try? resolveLookupKey(path: path, maxWidth: keyWidth, includeAudio: keyAudio, mode: mode) else {
            reply(false)
            return
        }

        var cancelled = false
        jobsLock.lock()
        if let job = activeJobs[key] {
            job.foregroundConsumers = max(0, job.foregroundConsumers - 1)
            if job.foregroundConsumers == 0 && job.fullWaiters.isEmpty {
                job.token.cancel()
                cancelled = true
            }
        }
        jobsLock.unlock()
        reply(cancelled)
    }

    public func thumbnail(path: String, maxPixelSize: Int, reply: @escaping @Sendable (Data?, NSError?) -> Void) {
        thumbnail(path: path, fileHandle: nil, maxPixelSize: maxPixelSize, reply: reply)
    }

    public func thumbnail(path: String, fileHandle: FileHandle?, maxPixelSize: Int, reply: @escaping @Sendable (Data?, NSError?) -> Void) {
        let capturedFD = Self.duplicateIncomingHandle(fileHandle)
        workQueue.async { [self] in
            do {
                guard maxPixelSize > 0 else {
                    throw BRAWDErrorBridge.makeNSError(code: 2, message: "maxPixelSize must be positive.")
                }
                let source = try validatedSource(from: path, ownedFD: capturedFD)

                if currentIsPaused() {
                    let store = resolveActiveCacheStore().store
                    if let stillKey = try? makeAndRecordKey(
                        for: source,
                        maxWidth: BRAWDConstants.defaultStillPreviewMaxPixelSize,
                        includeAudio: false,
                        mode: .onlyThumbnails
                    ),
                       let cachedStill = store.existingStillImage(forKey: stillKey),
                       let data = try? Data(contentsOf: cachedStill) {
                        reply(data, nil)
                        return
                    }
                    throw BRAWDErrorBridge.makeNSError(
                        code: BRAWDErrorCode.previewCreationPaused,
                        message: "Preview creation is paused."
                    )
                }

                let opID = beginLightweightOperation(fileName: source.fileURL.lastPathComponent, operation: "Thumbnail")
                let pngData: Data
                do {
                    pngData = try decoderBridge.thumbnailPNG(source: source, maxPixelSize: maxPixelSize)
                    endLightweightOperation(opID)
                } catch {
                    endLightweightOperation(opID)
                    throw error
                }
                reply(pngData, nil)

                // Trigger low-priority background prewarm only if unpaused and mode supports prewarm.
                schedulePrewarmIfEligible(source: source)
            } catch {
                reply(nil, BRAWDErrorBridge.from(error))
            }
        }
    }

    public func activityStatus(reply: @escaping @Sendable (Data?, NSError?) -> Void) {
        do {
            let snapshot = buildActivitySnapshot()
            reply(try JSONEncoder().encode(snapshot), nil)
        } catch {
            reply(nil, BRAWDErrorBridge.from(error))
        }
    }

    public func setPaused(_ paused: Bool, reply: @escaping @Sendable (Data?, NSError?) -> Void) {
        cacheLock.lock()
        inMemoryPaused = paused
        if let settingsDefaults {
            CacheSettings.savePreviewPaused(paused, to: settingsDefaults)
        }
        cacheLock.unlock()

        if paused {
            prewarmScheduler.cancelAll()
            jobsLock.lock()
            let running = Array(activeJobs.values)
            jobsLock.unlock()
            for job in running {
                job.token.cancel()
            }
        }

        notifyActivityChanged()
        do {
            let snapshot = buildActivitySnapshot()
            reply(try JSONEncoder().encode(snapshot), nil)
        } catch {
            reply(nil, BRAWDErrorBridge.from(error))
        }
    }

    public func openCachedFile(
        path: String,
        reply: @escaping @Sendable (FileHandle?, Int64, NSError?) -> Void
    ) {
        workQueue.async { [self] in
            do {
                let url = try validatedSyntacticURL(from: path)
                let store = resolveActiveCacheStore().store
                guard store.isManagedCacheFile(url) else {
                    throw BRAWDErrorBridge.makeNSError(
                        code: BRAWDErrorCode.unauthorizedCachePath,
                        message: "Requested path is not a managed cache file inside the active cache folder."
                    )
                }
                let handle = try FileHandle(forReadingFrom: url)
                var st = Darwin.stat()
                guard Darwin.fstat(handle.fileDescriptor, &st) == 0,
                      (st.st_mode & S_IFMT) == S_IFREG else {
                    try? handle.close()
                    throw BRAWDErrorBridge.makeNSError(
                        code: BRAWDErrorCode.unauthorizedCachePath,
                        message: "Failed to stat managed cache file."
                    )
                }
                reply(handle, Int64(st.st_size), nil)
            } catch {
                reply(nil, 0, BRAWDErrorBridge.from(error))
            }
        }
    }

    public func cacheOverview(reply: @escaping @Sendable (Data?, NSError?) -> Void) {
        workQueue.async { [self] in
            do {
                let overview = buildCacheOverview(forceAutoClean: false)
                reply(try JSONEncoder().encode(overview), nil)
            } catch {
                reply(nil, BRAWDErrorBridge.from(error))
            }
        }
    }

    public func clearCache(reply: @escaping @Sendable (Data?, NSError?) -> Void) {
        workQueue.async { [self] in
            do {
                let (store, _) = resolveActiveCacheStore()
                try store.clearManagedCache()
                let overview = buildCacheOverview(forceAutoClean: false)
                notifyActivityChanged()
                reply(try JSONEncoder().encode(overview), nil)
            } catch {
                reply(nil, BRAWDErrorBridge.from(error))
            }
        }
    }

    public func applyCacheConfiguration(
        customDirectoryPath: String?,
        maxBytes: Int64,
        autoCleanDays: Int,
        reply: @escaping @Sendable (Data?, NSError?) -> Void
    ) {
        workQueue.async { [self] in
            do {
                let clampedBytes = CacheSettings.clampedLimitBytes(maxBytes)
                let clampedDays = CacheSettings.clampedAutoCleanDays(autoCleanDays)

                cacheLock.lock()
                let previouslyConfiguredPath = settingsDefaults.flatMap {
                    CacheSettings.loadCustomCacheDirectoryURL(from: $0)?.path
                } ?? cachedDynamicRootPath
                cacheLock.unlock()

                var normalizedCustom: String?
                if let raw = customDirectoryPath, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    guard let validPath = CacheSettings.normalizedCustomCacheDirectoryPath(raw) else {
                        throw BRAWDErrorBridge.makeNSError(
                            code: BRAWDErrorCode.invalidCacheDirectory,
                            message: "Invalid cache folder path."
                        )
                    }
                    if validPath != previouslyConfiguredPath {
                        let dirURL = URL(fileURLWithPath: validPath, isDirectory: true)
                        guard Self.verifyWritableCacheRoot(dirURL) else {
                            throw BRAWDErrorBridge.makeNSError(
                                code: BRAWDErrorCode.invalidCacheDirectory,
                                message: "BRAWD does not have permission to write to '\(validPath)'."
                            )
                        }
                    }
                    normalizedCustom = validPath
                }

                cacheLock.lock()
                inMemoryAutoCleanDays = clampedDays
                if let settingsDefaults {
                    CacheSettings.saveCustomCacheDirectoryPath(normalizedCustom, to: settingsDefaults)
                    CacheSettings.saveLimitBytes(clampedBytes, to: settingsDefaults)
                    CacheSettings.saveAutoCleanDays(clampedDays, to: settingsDefaults)
                }
                cachedDynamicStore = nil
                cacheLock.unlock()

                let (store, _) = resolveActiveCacheStore(forceAutoClean: true)
                try? store.evictIfNeeded()

                let overview = buildCacheOverview(forceAutoClean: false)
                notifyActivityChanged()
                reply(try JSONEncoder().encode(overview), nil)
            } catch {
                reply(nil, BRAWDErrorBridge.from(error))
            }
        }
    }

    public func setPrewarmEnabled(_ enabled: Bool) {
        prewarmScheduler.setEnabled(enabled)
    }

    // MARK: - Private helpers

    private func currentIsPaused() -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let settingsDefaults {
            return CacheSettings.loadPreviewPaused(from: settingsDefaults)
        }
        return inMemoryPaused
    }

    private func currentAutoCleanDays() -> Int {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let settingsDefaults {
            return CacheSettings.loadAutoCleanDays(from: settingsDefaults)
        }
        return inMemoryAutoCleanDays
    }

    private func resolveActiveCacheStore(forceAutoClean: Bool = false) -> (store: CacheStore, usingFallback: Bool) {
        if let fixedCacheStore {
            if forceAutoClean {
                let days = currentAutoCleanDays()
                if days > 0 {
                    _ = try? fixedCacheStore.evictExpiredEntries(olderThanDays: days)
                }
            }
            return (fixedCacheStore, false)
        }

        cacheLock.lock()
        let defaults = settingsDefaults ?? (UserDefaults(suiteName: CacheSettings.suiteName) ?? .standard)
        let limitBytes = CacheSettings.loadLimitBytes(from: defaults)
        let autoCleanDays = CacheSettings.loadAutoCleanDays(from: defaults)
        let configuredCustomURL = CacheSettings.loadCustomCacheDirectoryURL(from: defaults)

        let defaultRoot = (defaultCacheRootOverride ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(CacheStore.defaultDirectoryRelativePath, isDirectory: true))
            .standardizedFileURL

        let chosenRoot: URL
        let usingFallback: Bool
        if let customURL = configuredCustomURL {
            if Self.verifyWritableCacheRoot(customURL) {
                chosenRoot = customURL
                usingFallback = false
            } else {
                chosenRoot = defaultRoot
                usingFallback = true
            }
        } else {
            chosenRoot = defaultRoot
            usingFallback = false
        }

        let store: CacheStore
        if let existing = cachedDynamicStore,
           cachedDynamicRootPath == chosenRoot.path,
           cachedDynamicLimitBytes == limitBytes {
            store = existing
            cachedUsingFallbackDirectory = usingFallback
        } else {
            store = CacheStore(rootDirectory: chosenRoot, maxBytes: limitBytes)
            cachedDynamicStore = store
            cachedDynamicRootPath = chosenRoot.path
            cachedDynamicLimitBytes = limitBytes
            cachedUsingFallbackDirectory = usingFallback
        }

        let now = Date()
        let shouldClean = forceAutoClean || now.timeIntervalSince(lastAutoCleanDate) >= 3600
        if shouldClean {
            lastAutoCleanDate = now
        }
        cacheLock.unlock()

        if shouldClean && autoCleanDays > 0 {
            _ = try? store.evictExpiredEntries(olderThanDays: autoCleanDays, now: now)
        }
        return (store, usingFallback)
    }

    private static func verifyWritableCacheRoot(_ rootURL: URL) -> Bool {
        let fm = FileManager.default
        let proxiesDir = rootURL.appendingPathComponent("proxies", isDirectory: true)
        do {
            if !fm.fileExists(atPath: proxiesDir.path) {
                try fm.createDirectory(at: proxiesDir, withIntermediateDirectories: true)
            }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: proxiesDir.path, isDirectory: &isDir), isDir.boolValue else {
                return false
            }
            let probeFile = proxiesDir.appendingPathComponent(".\(UUID().uuidString).writecheck")
            try Data([0x01]).write(to: probeFile, options: .atomic)
            try? fm.removeItem(at: probeFile)
            return true
        } catch {
            return false
        }
    }

    private func buildCacheOverview(forceAutoClean: Bool) -> BRAWDCacheOverview {
        let (store, usingFallback) = resolveActiveCacheStore(forceAutoClean: forceAutoClean)
        let stats = (try? store.stats()) ?? CacheStats(totalManagedBytes: 0, entryCount: 0)
        return BRAWDCacheOverview(
            directoryPath: store.rootDirectory.path,
            usingFallbackDirectory: usingFallback,
            totalManagedBytes: stats.totalManagedBytes,
            entryCount: stats.entryCount,
            maxBytes: store.maxBytes,
            autoCleanDays: currentAutoCleanDays()
        )
    }

    private func buildActivitySnapshot() -> BRAWDActivityStatus {
        let (store, usingFallback) = resolveActiveCacheStore()
        let paused = currentIsPaused()
        let mode = previewModeProvider()

        jobsLock.lock()
        let jobs = Array(activeJobs.values)
        let lightOps = Array(lightweightOperations.values)
        jobsLock.unlock()

        let totalActive = jobs.count + lightOps.count
        let primaryJob = jobs.first(where: { !$0.isBackgroundPrewarm }) ?? jobs.first
        let primaryLight = lightOps.min(by: { $0.startedAt < $1.startedAt })

        let currentFileName = primaryJob?.fileName ?? primaryLight?.fileName
        let currentOperation: String?
        let currentProgress: Double?

        if let job = primaryJob {
            currentOperation = job.isBackgroundPrewarm ? "Prewarming" : "Rendering"
            currentProgress = job.status.totalFrames > 0 ? job.status.progress : nil
        } else if let light = primaryLight {
            currentOperation = light.operation
            currentProgress = nil
        } else {
            currentOperation = nil
            currentProgress = nil
        }

        return BRAWDActivityStatus(
            isPaused: paused,
            activeJobCount: totalActive,
            currentFileName: currentFileName,
            currentOperation: currentOperation,
            progress: currentProgress,
            previewMode: mode,
            cacheDirectoryPath: store.rootDirectory.path,
            usingFallbackCacheDirectory: usingFallback
        )
    }

    private func beginLightweightOperation(fileName: String, operation: String) -> UUID {
        let id = UUID()
        jobsLock.lock()
        let wasIdle = activeJobs.isEmpty && lightweightOperations.isEmpty
        lightweightOperations[id] = LightweightOperation(fileName: fileName, operation: operation, startedAt: Date())
        jobsLock.unlock()
        if wasIdle {
            notifyActivityChanged()
        }
        return id
    }

    private func endLightweightOperation(_ id: UUID) {
        jobsLock.lock()
        lightweightOperations.removeValue(forKey: id)
        let nowIdle = activeJobs.isEmpty && lightweightOperations.isEmpty
        jobsLock.unlock()
        if nowIdle {
            notifyActivityChanged()
        }
    }

    private func notifyActivityChanged() {
        guard postDistributedNotifications else { return }
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name(BRAWDConstants.activityNotificationName),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    private func resolveEffectiveMaxWidth(_ requested: Int) throws -> Int {
        if requested == BRAWDConstants.useConfiguredProxyMaxWidth {
            return CacheSettings.normalizedProxyMaxWidth(proxyMaxWidthProvider())
        }
        guard requested > 0 else {
            throw BRAWDErrorBridge.makeNSError(code: 2, message: "maxWidth must be positive.")
        }
        return requested
    }

    private func resolveKeyParameters(requestedMaxWidth: Int, mode: PreviewCreationMode) throws -> (maxWidth: Int, includeAudio: Bool) {
        switch mode {
        case .onlyThumbnails:
            let w = requestedMaxWidth == BRAWDConstants.useConfiguredProxyMaxWidth
                ? BRAWDConstants.defaultStillPreviewMaxPixelSize
                : try resolveEffectiveMaxWidth(requestedMaxWidth)
            return (w, false)
        case .scrubbingThumbnails:
            return (try resolveEffectiveMaxWidth(requestedMaxWidth), false)
        case .videoPreview5s, .fullVideoPreview:
            return (try resolveEffectiveMaxWidth(requestedMaxWidth), includeAudioProvider())
        }
    }

    private func existingCachedStatus(
        forKey key: String,
        mode: PreviewCreationMode,
        store: CacheStore
    ) -> ProxyStatus? {
        if mode == .onlyThumbnails {
            if let existingStill = store.existingStillImage(forKey: key) {
                return ProxyStatus(
                    state: .stillReady,
                    stillImagePath: existingStill.path,
                    framesCompleted: 1,
                    totalFrames: 1,
                    previewMode: .onlyThumbnails,
                    isOutsideDefaultSandboxCache: !CacheStore.isInsideDefaultSandboxCache(existingStill)
                )
            }
            return nil
        }

        if let existingFull = store.existingProxy(forKey: key) {
            return ProxyStatus(
                state: .fullReady,
                fullProxyPath: existingFull.path,
                shouldLoopPlayback: mode == .scrubbingThumbnails,
                previewMode: mode,
                isOutsideDefaultSandboxCache: !CacheStore.isInsideDefaultSandboxCache(existingFull)
            )
        }
        return nil
    }

    private static func duplicateIncomingHandle(_ fileHandle: FileHandle?) -> OwnedFileDescriptor? {
        guard let fileHandle else { return nil }
        return try? OwnedFileDescriptor.duplicating(fileHandle.fileDescriptor)
    }

    private func schedulePrewarmIfEligible(source: BRAWInputSource) {
        guard decoderBridge.isUsingRealDecoder, !currentIsPaused() else { return }
        let mode = previewModeProvider()
        guard mode.supportsPrewarm else { return }

        guard let (keyWidth, keyAudio) = try? resolveKeyParameters(
            requestedMaxWidth: BRAWDConstants.useConfiguredProxyMaxWidth,
            mode: mode
        ),
              let key = try? makeAndRecordKey(for: source, maxWidth: keyWidth, includeAudio: keyAudio, mode: mode) else {
            return
        }
        let store = resolveActiveCacheStore().store
        guard store.existingProxy(forKey: key) == nil else { return }

        jobsLock.lock()
        let alreadyActive = activeJobs[key] != nil
        jobsLock.unlock()
        guard !alreadyActive else { return }

        let dupFD = try? source.ownedFD?.duplicate()
        prewarmScheduler.schedule(key: key, path: source.fileURL.path, ownedFD: dupFD, maxWidth: keyWidth)
    }

    private func runBackgroundPrewarm(
        path: String,
        ownedFD: OwnedFileDescriptor?,
        maxWidth: Int,
        prewarmToken: PrewarmCancellationToken
    ) {
        guard !prewarmToken.isCancelled, decoderBridge.isUsingRealDecoder, !currentIsPaused() else { return }
        let mode = previewModeProvider()
        guard mode.supportsPrewarm else { return }
        let keyAudio = mode.supportsAudio ? includeAudioProvider() : false

        guard let source = try? validatedSource(from: path, ownedFD: ownedFD),
              let key = try? makeAndRecordKey(for: source, maxWidth: maxWidth, includeAudio: keyAudio, mode: mode) else {
            return
        }
        let store = resolveActiveCacheStore().store
        if store.existingProxy(forKey: key) != nil {
            return
        }

        let jobToRun = joinOrCreateJob(
            key: key,
            fileName: source.fileURL.lastPathComponent,
            mode: mode,
            store: store,
            isForeground: false,
            fullWaiter: nil
        )
        guard let jobToRun else { return }
        executeProxyJob(jobToRun, source: source, maxWidth: maxWidth, includeAudio: keyAudio, externalToken: prewarmToken)
    }

    private func joinOrCreateJob(
        key: String,
        fileName: String,
        mode: PreviewCreationMode,
        store: CacheStore,
        isForeground: Bool,
        fullWaiter: (@Sendable (URL?, NSError?) -> Void)?
    ) -> ProxyJob? {
        jobsLock.lock()
        if let existing = activeJobs[key] {
            if isForeground {
                existing.foregroundConsumers += 1
                existing.isBackgroundPrewarm = false
            }
            if let fullWaiter {
                existing.fullWaiters.append(fullWaiter)
            }
            jobsLock.unlock()
            return nil
        }

        let job = ProxyJob(
            key: key,
            fileName: fileName,
            mode: mode,
            store: store,
            foregroundConsumers: isForeground ? 1 : 0,
            isBackgroundPrewarm: !isForeground
        )
        if let fullWaiter {
            job.fullWaiters.append(fullWaiter)
        }
        if mode != .onlyThumbnails && mode != .scrubbingThumbnails,
           let existingQuick = store.existingQuickProxy(forKey: key) {
            job.status = ProxyStatus(
                state: .quickReady,
                quickProxyPath: existingQuick.path,
                previewMode: mode,
                isOutsideDefaultSandboxCache: !CacheStore.isInsideDefaultSandboxCache(existingQuick)
            )
        }
        activeJobs[key] = job
        recentStatuses[key] = job.status
        jobsLock.unlock()

        notifyActivityChanged()
        return job
    }

    private func currentStatusSnapshot(forKey key: String, mode: PreviewCreationMode, store: CacheStore) -> ProxyStatus {
        jobsLock.lock()
        if let active = activeJobs[key] {
            let s = active.status
            jobsLock.unlock()
            return s
        }
        let recent = recentStatuses[key]
        jobsLock.unlock()

        if let cached = existingCachedStatus(forKey: key, mode: mode, store: store) {
            return cached
        }
        if let recent, recent.state == .failed || recent.state == .cancelled || recent.state == .paused {
            return recent
        }
        if mode != .onlyThumbnails && mode != .scrubbingThumbnails,
           let existingQuick = store.existingQuickProxy(forKey: key) {
            return ProxyStatus(
                state: .quickReady,
                quickProxyPath: existingQuick.path,
                previewMode: mode,
                isOutsideDefaultSandboxCache: !CacheStore.isInsideDefaultSandboxCache(existingQuick)
            )
        }
        return recent ?? ProxyStatus(state: .idle, previewMode: mode)
    }

    private func executeProxyJob(
        _ job: ProxyJob,
        source: BRAWInputSource,
        maxWidth: Int,
        includeAudio: Bool,
        externalToken: PrewarmCancellationToken?
    ) {
        let key = job.key
        let mode = job.mode
        let store = job.store

        let isJobCancelled: @Sendable () -> Bool = { [weak self, weak job, weak externalToken] in
            guard let self, let job else { return true }
            if job.token.isCancelled || self.currentIsPaused() { return true }
            if let externalToken, externalToken.isCancelled {
                self.jobsLock.lock()
                let isStillBackgroundOnly = job.foregroundConsumers == 0 && job.fullWaiters.isEmpty
                self.jobsLock.unlock()
                return isStillBackgroundOnly
            }
            return false
        }

        var finalURL: URL?
        var finalError: NSError?
        var wasCancelled = false

        var fullTempURL: URL?
        var quickTempURL: URL?
        var fullCommitted = false

        defer {
            if !fullCommitted, let fullTempURL {
                store.discardTemporaryFile(fullTempURL)
            }
            jobsLock.lock()
            let wasQuickCommitted = job.quickCommitted
            jobsLock.unlock()
            if !wasQuickCommitted, let quickTempURL {
                store.discardTemporaryFile(quickTempURL)
            }
        }

        do {
            if isJobCancelled() {
                throw H264ProxyEncoderError.cancelled
            }

            switch mode {
            case .onlyThumbnails:
                if let existingStill = store.existingStillImage(forKey: key) {
                    finalURL = existingStill
                } else {
                    let jpegData = try decoderBridge.stillPreviewJPEG(source: source, maxPixelSize: maxWidth)
                    if isJobCancelled() {
                        throw H264ProxyEncoderError.cancelled
                    }
                    let committed = try store.storeStillImageAtomically(forKey: key) { tmpURL in
                        try jpegData.write(to: tmpURL)
                    }
                    fullCommitted = true
                    finalURL = committed
                }

            case .scrubbingThumbnails:
                if let existingFull = store.existingProxy(forKey: key) {
                    finalURL = existingFull
                } else {
                    let targetFullURL = try store.proxyURL(forKey: key)
                    let allocatedTemp = try store.makeTemporaryFileURL(forKey: key, tag: "scrub")
                    fullTempURL = allocatedTemp

                    try decoderBridge.encodeScrubbingProxyMP4(
                        source: source,
                        maxWidth: maxWidth,
                        outputURL: allocatedTemp,
                        onProgress: { [self, weak job] done, total in
                            self.jobsLock.lock()
                            if let job {
                                let updated = ProxyStatus(
                                    state: .encoding,
                                    framesCompleted: done,
                                    totalFrames: total,
                                    shouldLoopPlayback: true,
                                    previewMode: .scrubbingThumbnails
                                )
                                job.status = updated
                                self.recentStatuses[key] = updated
                            }
                            self.jobsLock.unlock()
                        },
                        isCancelled: isJobCancelled
                    )

                    let committed = try store.commitTemporaryFile(allocatedTemp, toFinalURL: targetFullURL)
                    fullCommitted = true
                    finalURL = committed
                }

            case .videoPreview5s, .fullVideoPreview:
                if let existingFull = store.existingProxy(forKey: key) {
                    finalURL = existingFull
                } else {
                    let maxFramesCap: Int64?
                    if mode == .videoPreview5s {
                        let meta = try decoderBridge.probe(source: source)
                        maxFramesCap = DecoderBridge.preview5sFrameCount(
                            totalFrames: meta.frameCount,
                            frameRate: meta.frameRate
                        )
                    } else {
                        maxFramesCap = nil
                    }

                    let targetFullURL = try store.proxyURL(forKey: key)
                    let targetQuickURL = try store.quickProxyURL(forKey: key)
                    let allocatedFullTemp = try store.makeTemporaryFileURL(forKey: key, tag: "full")
                    let allocatedQuickTemp = try store.makeTemporaryFileURL(forKey: key, tag: "quick")
                    fullTempURL = allocatedFullTemp
                    quickTempURL = allocatedQuickTemp

                    try decoderBridge.encodeTwoStageProxyMP4(
                        source: source,
                        maxWidth: maxWidth,
                        includeAudio: includeAudio,
                        maxFrames: maxFramesCap,
                        fullOutputURL: allocatedFullTemp,
                        quickOutputURL: allocatedQuickTemp,
                        onQuickReady: { [self, weak job] in
                            let committedQuick = try store.commitTemporaryFile(allocatedQuickTemp, toFinalURL: targetQuickURL)
                            let outsideDefault = !CacheStore.isInsideDefaultSandboxCache(committedQuick)
                            self.jobsLock.lock()
                            if let job {
                                job.quickCommitted = true
                                let updated = ProxyStatus(
                                    state: .quickReady,
                                    quickProxyPath: committedQuick.path,
                                    fullProxyPath: nil,
                                    framesCompleted: job.status.framesCompleted,
                                    totalFrames: job.status.totalFrames,
                                    previewMode: mode,
                                    isOutsideDefaultSandboxCache: outsideDefault
                                )
                                job.status = updated
                                self.recentStatuses[key] = updated
                            }
                            self.jobsLock.unlock()
                        },
                        onProgress: { [self, weak job] done, total in
                            self.jobsLock.lock()
                            if let job {
                                let updated = ProxyStatus(
                                    state: job.status.state == .quickReady ? .quickReady : .encoding,
                                    quickProxyPath: job.status.quickProxyPath,
                                    fullProxyPath: nil,
                                    framesCompleted: done,
                                    totalFrames: total,
                                    previewMode: mode,
                                    isOutsideDefaultSandboxCache: job.status.isOutsideDefaultSandboxCache
                                )
                                job.status = updated
                                self.recentStatuses[key] = updated
                            }
                            self.jobsLock.unlock()
                        },
                        isCancelled: isJobCancelled
                    )

                    let committedFull = try store.commitTemporaryFile(allocatedFullTemp, toFinalURL: targetFullURL)
                    fullCommitted = true
                    finalURL = committedFull
                }
            }
        } catch H264ProxyEncoderError.cancelled {
            wasCancelled = true
            finalError = BRAWDErrorBridge.from(H264ProxyEncoderError.cancelled)
        } catch {
            finalError = BRAWDErrorBridge.from(error)
        }

        jobsLock.lock()
        let finishedStatus: ProxyStatus
        if let finalURL {
            let outsideDefault = !CacheStore.isInsideDefaultSandboxCache(finalURL)
            if mode == .onlyThumbnails {
                finishedStatus = ProxyStatus(
                    state: .stillReady,
                    stillImagePath: finalURL.path,
                    framesCompleted: 1,
                    totalFrames: 1,
                    previewMode: .onlyThumbnails,
                    isOutsideDefaultSandboxCache: outsideDefault
                )
            } else {
                finishedStatus = ProxyStatus(
                    state: .fullReady,
                    quickProxyPath: job.status.quickProxyPath,
                    fullProxyPath: finalURL.path,
                    framesCompleted: job.status.totalFrames,
                    totalFrames: job.status.totalFrames,
                    shouldLoopPlayback: mode == .scrubbingThumbnails,
                    previewMode: mode,
                    isOutsideDefaultSandboxCache: outsideDefault
                )
            }
        } else if wasCancelled {
            finishedStatus = ProxyStatus(
                state: currentIsPaused() ? .paused : .cancelled,
                quickProxyPath: job.status.quickProxyPath,
                framesCompleted: job.status.framesCompleted,
                totalFrames: job.status.totalFrames,
                previewMode: mode
            )
        } else {
            finishedStatus = ProxyStatus(
                state: .failed,
                quickProxyPath: job.status.quickProxyPath,
                framesCompleted: job.status.framesCompleted,
                totalFrames: job.status.totalFrames,
                previewMode: mode,
                errorMessage: finalError?.localizedDescription
            )
        }
        job.status = finishedStatus
        recentStatuses[key] = finishedStatus
        let waiters = job.fullWaiters
        job.fullWaiters.removeAll()
        activeJobs.removeValue(forKey: key)
        jobsLock.unlock()

        _ = resolveActiveCacheStore(forceAutoClean: false)
        notifyActivityChanged()

        for waiter in waiters {
            waiter(finalURL, finalError)
        }
    }

    private func validatedSyntacticURL(from path: String) throws -> URL {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.hasPrefix("/"), !trimmed.utf8.contains(0) else {
            throw DecoderBridgeError.invalidPath
        }
        return URL(fileURLWithPath: trimmed).standardizedFileURL
    }

    private func validatedSource(from path: String, ownedFD: OwnedFileDescriptor?) throws -> BRAWInputSource {
        let url = try validatedSyntacticURL(from: path)
        if let ownedFD {
            return BRAWInputSource(fileURL: url, ownedFD: ownedFD)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              FileManager.default.isReadableFile(atPath: url.path) else {
            throw DecoderBridgeError.fileNotFound
        }
        return BRAWInputSource(fileURL: url, ownedFD: nil)
    }

    private func makeAndRecordKey(
        for source: BRAWInputSource,
        maxWidth: Int,
        includeAudio: Bool,
        mode: PreviewCreationMode
    ) throws -> String {
        let key: String
        if let fd = source.fileDescriptor {
            key = try CacheStore.makeKey(
                forPath: source.fileURL.path,
                fileDescriptor: fd,
                maxWidth: maxWidth,
                includeAudio: includeAudio,
                mode: mode
            )
        } else {
            key = try CacheStore.makeKey(
                forFileAt: source.fileURL,
                maxWidth: maxWidth,
                includeAudio: includeAudio,
                mode: mode
            )
        }
        let sig = RequestSignature(
            path: source.fileURL.path,
            maxWidth: maxWidth,
            includeAudio: includeAudio,
            mode: mode
        )
        jobsLock.lock()
        if recentKeysByRequest.count >= 256 {
            recentKeysByRequest.removeAll(keepingCapacity: true)
        }
        recentKeysByRequest[sig] = key
        jobsLock.unlock()
        return key
    }

    private func resolveLookupKey(
        path: String,
        maxWidth: Int,
        includeAudio: Bool,
        mode: PreviewCreationMode
    ) throws -> String {
        let url = try validatedSyntacticURL(from: path)
        if let key = try? CacheStore.makeKey(
            forFileAt: url,
            maxWidth: maxWidth,
            includeAudio: includeAudio,
            mode: mode
        ) {
            return key
        }
        let sig = RequestSignature(
            path: url.path,
            maxWidth: maxWidth,
            includeAudio: includeAudio,
            mode: mode
        )
        jobsLock.lock()
        let cachedKey = recentKeysByRequest[sig]
        jobsLock.unlock()
        if let cachedKey {
            return cachedKey
        }
        throw DecoderBridgeError.fileNotFound
    }
}
