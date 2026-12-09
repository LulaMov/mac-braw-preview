import Foundation

public final class PrewarmCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var _isCancelled = false

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isCancelled
    }

    public func cancel() {
        lock.lock()
        _isCancelled = true
        lock.unlock()
    }
}

/// Schedules background proxy prewarming triggered by Finder thumbnails.
/// Guarantees utility QoS, concurrency limit of 1, key-based coalescing,
/// and immediate cancellation when disabled or superseded.
public final class PrewarmScheduler: @unchecked Sendable {
    public typealias WorkHandler = @Sendable (_ path: String, _ maxWidth: Int, _ token: PrewarmCancellationToken) -> Void
    public typealias SourceWorkHandler = @Sendable (_ path: String, _ ownedFD: OwnedFileDescriptor?, _ maxWidth: Int, _ token: PrewarmCancellationToken) -> Void

    private struct Job {
        let key: String
        let path: String
        let ownedFD: OwnedFileDescriptor?
        let maxWidth: Int
        let token: PrewarmCancellationToken
    }

    public let maxConcurrentJobs = 1

    private let isEnabledProvider: @Sendable () -> Bool
    private let workHandler: SourceWorkHandler
    private let workerQueue = DispatchQueue(
        label: "com.lulamov.BRAWPreview.prewarm",
        qos: .utility
    )

    private let lock = NSLock()
    private var pendingJobs: [Job] = []
    private var activeJob: Job?
    private var scheduledKeys: Set<String> = []
    private var isDraining = false

    public convenience init(
        isEnabledProvider: @escaping @Sendable () -> Bool = {
            let defaults = UserDefaults(suiteName: CacheSettings.suiteName) ?? .standard
            return CacheSettings.loadPrewarmOnThumbnail(from: defaults)
        },
        workHandler: @escaping WorkHandler
    ) {
        self.init(isEnabledProvider: isEnabledProvider) { path, _, maxWidth, token in
            workHandler(path, maxWidth, token)
        }
    }

    public init(
        isEnabledProvider: @escaping @Sendable () -> Bool = {
            let defaults = UserDefaults(suiteName: CacheSettings.suiteName) ?? .standard
            return CacheSettings.loadPrewarmOnThumbnail(from: defaults)
        },
        sourceWorkHandler: @escaping SourceWorkHandler
    ) {
        self.isEnabledProvider = isEnabledProvider
        self.workHandler = sourceWorkHandler
    }

    @discardableResult
    public func schedule(key: String, path: String, ownedFD: OwnedFileDescriptor? = nil, maxWidth: Int) -> Bool {
        guard isEnabledProvider() else {
            cancelAll()
            return false
        }

        lock.lock()
        if scheduledKeys.contains(key) {
            lock.unlock()
            return false
        }
        let job = Job(key: key, path: path, ownedFD: ownedFD, maxWidth: maxWidth, token: PrewarmCancellationToken())
        scheduledKeys.insert(key)
        pendingJobs.append(job)
        let shouldStartDrain = !isDraining
        if shouldStartDrain {
            isDraining = true
        }
        lock.unlock()

        if shouldStartDrain {
            workerQueue.async { [weak self] in
                self?.drainLoop()
            }
        }
        return true
    }

    public func setEnabled(_ enabled: Bool) {
        if !enabled {
            cancelAll()
        }
    }

    public func cancelAll() {
        lock.lock()
        let active = activeJob
        let dropped = pendingJobs
        pendingJobs.removeAll()
        for item in dropped {
            item.token.cancel()
            scheduledKeys.remove(item.key)
        }
        lock.unlock()
        active?.token.cancel()
    }

    public func cancel(key: String) {
        lock.lock()
        let active = (activeJob?.key == key) ? activeJob : nil
        pendingJobs.removeAll { item in
            if item.key == key {
                item.token.cancel()
                scheduledKeys.remove(item.key)
                return true
            }
            return false
        }
        lock.unlock()
        active?.token.cancel()
    }

    public func cancelAllExcept(key keepKey: String) {
        lock.lock()
        let activeToCancel = (activeJob?.key != keepKey) ? activeJob : nil
        pendingJobs.removeAll { item in
            if item.key != keepKey {
                item.token.cancel()
                scheduledKeys.remove(item.key)
                return true
            }
            return false
        }
        lock.unlock()
        activeToCancel?.token.cancel()
    }

    public var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pendingJobs.count
    }

    public var activeKey: String? {
        lock.lock()
        defer { lock.unlock() }
        return activeJob?.key
    }

    private func drainLoop() {
        while true {
            lock.lock()
            guard !pendingJobs.isEmpty else {
                isDraining = false
                lock.unlock()
                return
            }
            let next = pendingJobs.removeFirst()
            if !isEnabledProvider() || next.token.isCancelled {
                next.token.cancel()
                scheduledKeys.remove(next.key)
                lock.unlock()
                continue
            }
            activeJob = next
            lock.unlock()

            workHandler(next.path, next.ownedFD, next.maxWidth, next.token)

            lock.lock()
            if activeJob?.key == next.key {
                activeJob = nil
            }
            scheduledKeys.remove(next.key)
            lock.unlock()
        }
    }
}
