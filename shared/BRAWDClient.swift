import Foundation
import os

public enum BRAWDClientError: Error, LocalizedError, Sendable {
    case connectionFailed(String)
    case timedOut(TimeInterval)
    case emptyReply

    public var errorDescription: String? {
        switch self {
        case .connectionFailed(let reason):
            return "XPC connection to BRAWD failed: \(reason)"
        case .timedOut(let seconds):
            return "BRAWD XPC request timed out after \(Int(seconds))s."
        case .emptyReply:
            return "BRAWD returned an empty reply."
        }
    }
}

public enum BRAWDTransportMode: @unchecked Sendable {
    /// Tries bundled XPC service (`serviceName`) first; on transport error, falls back to user Mach service (`machServiceName`).
    case automatic
    case xpcServiceOnly
    case machServiceOnly
    case listenerEndpoint(NSXPCListenerEndpoint)
}

private final class OneShotXPCBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let connection: NSXPCConnection
    private let continuation: CheckedContinuation<T, Error>
    private var timeoutWorkItem: DispatchWorkItem?
    private var finished = false

    init(connection: NSXPCConnection, continuation: CheckedContinuation<T, Error>) {
        self.connection = connection
        self.continuation = continuation
    }

    func armTimeout(seconds: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in
            self?.finish(.failure(BRAWDClientError.timedOut(seconds)))
        }
        lock.lock()
        if !finished {
            timeoutWorkItem = item
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: item)
        }
        lock.unlock()
    }

    func finish(_ result: Result<T, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let work = timeoutWorkItem
        timeoutWorkItem = nil
        lock.unlock()

        work?.cancel()
        connection.invalidate()
        continuation.resume(with: result)
    }
}

public final class BRAWDClient: @unchecked Sendable {
    private static let logger = Logger(subsystem: BRAWDConstants.appBundleIdentifier, category: "BRAWDClient")

    public let serviceName: String
    public let transportMode: BRAWDTransportMode
    private let transportLock = NSLock()
    private var stickyMachFallback = false

    public init(
        serviceName: String = BRAWDConstants.xpcServiceName,
        transportMode: BRAWDTransportMode = .automatic
    ) {
        self.serviceName = serviceName
        self.transportMode = transportMode
    }

    public func probe(path: String, fileHandle: FileHandle? = nil, timeout: TimeInterval = 15) async throws -> ClipMetadata {
        let data: Data = try await callWithFallback(timeout: timeout) { proxy, finish in
            proxy.probe(path: path, fileHandle: fileHandle) { data, error in
                if let error {
                    finish(.failure(error))
                } else if let data {
                    finish(.success(data))
                } else {
                    finish(.failure(BRAWDClientError.emptyReply))
                }
            }
        }
        return try MetadataParser.parseProbeJSON(data)
    }

    public func proxyURL(path: String, fileHandle: FileHandle? = nil, maxWidth: Int = 1280, timeout: TimeInterval = 180) async throws -> URL {
        try await callWithFallback(timeout: timeout) { proxy, finish in
            proxy.proxy(path: path, fileHandle: fileHandle, maxWidth: maxWidth) { url, error in
                if let error {
                    finish(.failure(error))
                } else if let url {
                    finish(.success(url))
                } else {
                    finish(.failure(BRAWDClientError.emptyReply))
                }
            }
        }
    }

    public func thumbnailPNG(path: String, fileHandle: FileHandle? = nil, maxPixelSize: Int = 512, timeout: TimeInterval = 20) async throws -> Data {
        try await callWithFallback(timeout: timeout) { proxy, finish in
            proxy.thumbnail(path: path, fileHandle: fileHandle, maxPixelSize: maxPixelSize) { data, error in
                if let error {
                    finish(.failure(error))
                } else if let data {
                    finish(.success(data))
                } else {
                    finish(.failure(BRAWDClientError.emptyReply))
                }
            }
        }
    }

    public func startProxy(path: String, fileHandle: FileHandle? = nil, maxWidth: Int = BRAWDConstants.defaultProxyMaxWidth, timeout: TimeInterval = 15) async throws -> ProxyStatus {
        let data: Data = try await callWithFallback(timeout: timeout) { proxy, finish in
            proxy.startProxy(path: path, fileHandle: fileHandle, maxWidth: maxWidth) { data, error in
                if let error {
                    finish(.failure(error))
                } else if let data {
                    finish(.success(data))
                } else {
                    finish(.failure(BRAWDClientError.emptyReply))
                }
            }
        }
        return try JSONDecoder().decode(ProxyStatus.self, from: data)
    }

    public func proxyStatus(path: String, maxWidth: Int = BRAWDConstants.defaultProxyMaxWidth, timeout: TimeInterval = 10) async throws -> ProxyStatus {
        let data: Data = try await callWithFallback(timeout: timeout) { proxy, finish in
            proxy.proxyStatus(path: path, maxWidth: maxWidth) { data, error in
                if let error {
                    finish(.failure(error))
                } else if let data {
                    finish(.success(data))
                } else {
                    finish(.failure(BRAWDClientError.emptyReply))
                }
            }
        }
        return try JSONDecoder().decode(ProxyStatus.self, from: data)
    }

    @discardableResult
    public func cancelProxy(path: String, maxWidth: Int = BRAWDConstants.defaultProxyMaxWidth, timeout: TimeInterval = 5) async -> Bool {
        (try? await callWithFallback(timeout: timeout) { proxy, finish in
            proxy.cancelProxy(path: path, maxWidth: maxWidth) { cancelled in
                finish(.success(cancelled))
            }
        }) ?? false
    }

    public func activityStatus(timeout: TimeInterval = 5) async throws -> BRAWDActivityStatus {
        let data: Data = try await callWithFallback(timeout: timeout) { proxy, finish in
            proxy.activityStatus { data, error in
                if let error {
                    finish(.failure(error))
                } else if let data {
                    finish(.success(data))
                } else {
                    finish(.failure(BRAWDClientError.emptyReply))
                }
            }
        }
        return try JSONDecoder().decode(BRAWDActivityStatus.self, from: data)
    }

    @discardableResult
    public func setPaused(_ paused: Bool, timeout: TimeInterval = 10) async throws -> BRAWDActivityStatus {
        let data: Data = try await callWithFallback(timeout: timeout) { proxy, finish in
            proxy.setPaused(paused) { data, error in
                if let error {
                    finish(.failure(error))
                } else if let data {
                    finish(.success(data))
                } else {
                    finish(.failure(BRAWDClientError.emptyReply))
                }
            }
        }
        return try JSONDecoder().decode(BRAWDActivityStatus.self, from: data)
    }

    public func openCachedFile(path: String, timeout: TimeInterval = 10) async throws -> (handle: FileHandle, byteLength: Int64) {
        try await callWithFallback(timeout: timeout) { proxy, finish in
            proxy.openCachedFile(path: path) { handle, byteLength, error in
                if let error {
                    finish(.failure(error))
                } else if let handle {
                    finish(.success((handle: handle, byteLength: byteLength)))
                } else {
                    finish(.failure(BRAWDClientError.emptyReply))
                }
            }
        }
    }

    public func cacheOverview(timeout: TimeInterval = 10) async throws -> BRAWDCacheOverview {
        let data: Data = try await callWithFallback(timeout: timeout) { proxy, finish in
            proxy.cacheOverview { data, error in
                if let error {
                    finish(.failure(error))
                } else if let data {
                    finish(.success(data))
                } else {
                    finish(.failure(BRAWDClientError.emptyReply))
                }
            }
        }
        return try JSONDecoder().decode(BRAWDCacheOverview.self, from: data)
    }

    public func clearCache(timeout: TimeInterval = 20) async throws -> BRAWDCacheOverview {
        let data: Data = try await callWithFallback(timeout: timeout) { proxy, finish in
            proxy.clearCache { data, error in
                if let error {
                    finish(.failure(error))
                } else if let data {
                    finish(.success(data))
                } else {
                    finish(.failure(BRAWDClientError.emptyReply))
                }
            }
        }
        return try JSONDecoder().decode(BRAWDCacheOverview.self, from: data)
    }

    public func applyCacheConfiguration(
        customDirectoryPath: String?,
        maxBytes: Int64,
        autoCleanDays: Int,
        timeout: TimeInterval = 15
    ) async throws -> BRAWDCacheOverview {
        let data: Data = try await callWithFallback(timeout: timeout) { proxy, finish in
            proxy.applyCacheConfiguration(
                customDirectoryPath: customDirectoryPath,
                maxBytes: maxBytes,
                autoCleanDays: autoCleanDays
            ) { data, error in
                if let error {
                    finish(.failure(error))
                } else if let data {
                    finish(.success(data))
                } else {
                    finish(.failure(BRAWDClientError.emptyReply))
                }
            }
        }
        return try JSONDecoder().decode(BRAWDCacheOverview.self, from: data)
    }

    private func shouldPreferMach() -> Bool {
        transportLock.lock()
        defer { transportLock.unlock() }
        return stickyMachFallback
    }

    private func markMachFallback() {
        transportLock.lock()
        stickyMachFallback = true
        transportLock.unlock()
    }

    private func callWithFallback<T: Sendable>(
        timeout: TimeInterval,
        _ operation: @escaping @Sendable (BRAWDProtocol, @escaping @Sendable (Result<T, Error>) -> Void) -> Void
    ) async throws -> T {
        switch transportMode {
        case .listenerEndpoint(let endpoint):
            return try await callSingleConnection(endpoint: endpoint, useMachService: false, timeout: timeout, operation)
        case .xpcServiceOnly:
            return try await callSingleConnection(endpoint: nil, useMachService: false, timeout: timeout, operation)
        case .machServiceOnly:
            return try await callSingleConnection(endpoint: nil, useMachService: true, timeout: timeout, operation)
        case .automatic:
            if shouldPreferMach() {
                return try await callSingleConnection(endpoint: nil, useMachService: true, timeout: timeout, operation)
            }

            do {
                return try await callSingleConnection(endpoint: nil, useMachService: false, timeout: min(timeout, 5), operation)
            } catch {
                guard Self.isTransportFailure(error) else {
                    throw error
                }
                let serviceErr = error.localizedDescription
                Self.logger.warning("XPC serviceName '\(self.serviceName, privacy: .public)' unavailable (\(serviceErr, privacy: .public)); falling back to machServiceName.")
                do {
                    let value = try await callSingleConnection(endpoint: nil, useMachService: true, timeout: timeout, operation)
                    markMachFallback()
                    return value
                } catch let machError {
                    Self.logger.error("XPC machServiceName '\(self.serviceName, privacy: .public)' also failed: \(machError.localizedDescription, privacy: .public)")
                    throw BRAWDClientError.connectionFailed(
                        "serviceName failed (\(serviceErr)); machServiceName failed (\(machError.localizedDescription))"
                    )
                }
            }
        }
    }

    private static func isTransportFailure(_ error: Error) -> Bool {
        if case BRAWDClientError.connectionFailed = error { return true }
        if case BRAWDClientError.timedOut = error { return true }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && (nsError.code == 4097 || nsError.code == 4099) {
            return true
        }
        return false
    }

    private func callSingleConnection<T: Sendable>(
        endpoint: NSXPCListenerEndpoint?,
        useMachService: Bool,
        timeout: TimeInterval,
        _ operation: @escaping @Sendable (BRAWDProtocol, @escaping @Sendable (Result<T, Error>) -> Void) -> Void
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let connection: NSXPCConnection
            if let endpoint {
                connection = NSXPCConnection(listenerEndpoint: endpoint)
            } else if useMachService {
                connection = NSXPCConnection(machServiceName: serviceName, options: [])
            } else {
                connection = NSXPCConnection(serviceName: serviceName)
            }
            connection.remoteObjectInterface = NSXPCInterface(with: BRAWDProtocol.self)
            let box = OneShotXPCBox<T>(connection: connection, continuation: continuation)
            box.armTimeout(seconds: timeout)

            connection.interruptionHandler = {
                box.finish(.failure(BRAWDClientError.connectionFailed("connection interrupted")))
            }
            connection.invalidationHandler = {
                box.finish(.failure(BRAWDClientError.connectionFailed("connection invalidated")))
            }

            connection.resume()
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                box.finish(.failure(error))
            }) as? BRAWDProtocol else {
                box.finish(.failure(BRAWDClientError.connectionFailed("remote object does not conform to BRAWDProtocol")))
                return
            }

            operation(proxy) { result in
                box.finish(result)
            }
        }
    }
}
