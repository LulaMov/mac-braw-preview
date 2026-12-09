import Foundation

public enum ProxyState: String, Codable, Equatable, Sendable {
    case idle
    case encoding
    case quickReady = "quick_ready"
    case fullReady = "full_ready"
    case stillReady = "still_ready"
    case paused = "paused"
    case failed
    case cancelled
}

public struct ProxyStatus: Codable, Equatable, Sendable {
    public let state: ProxyState
    public let quickProxyPath: String?
    public let fullProxyPath: String?
    public let stillImagePath: String?
    public let framesCompleted: Int64
    public let totalFrames: Int64
    public let shouldLoopPlayback: Bool
    public let previewMode: PreviewCreationMode
    public let isOutsideDefaultSandboxCache: Bool
    public let errorMessage: String?

    public init(
        state: ProxyState,
        quickProxyPath: String? = nil,
        fullProxyPath: String? = nil,
        stillImagePath: String? = nil,
        framesCompleted: Int64 = 0,
        totalFrames: Int64 = 0,
        shouldLoopPlayback: Bool = false,
        previewMode: PreviewCreationMode = .fullVideoPreview,
        isOutsideDefaultSandboxCache: Bool = false,
        errorMessage: String? = nil
    ) {
        self.state = state
        self.quickProxyPath = quickProxyPath
        self.fullProxyPath = fullProxyPath
        self.stillImagePath = stillImagePath
        self.framesCompleted = framesCompleted
        self.totalFrames = totalFrames
        self.shouldLoopPlayback = shouldLoopPlayback
        self.previewMode = previewMode
        self.isOutsideDefaultSandboxCache = isOutsideDefaultSandboxCache
        self.errorMessage = errorMessage
    }

    public var progress: Double {
        guard totalFrames > 0 else {
            return (state == .fullReady || state == .stillReady) ? 1.0 : 0.0
        }
        return min(1.0, max(0.0, Double(framesCompleted) / Double(totalFrames)))
    }

    /// Computes how many initial frames to emit in Stage 1 (quick-start proxy).
    /// Returns `nil` when the clip is already short enough that full encoding finishes immediately.
    public static func quickStartFrameCount(
        totalFrames: Int64,
        frameRate: Double,
        targetSeconds: Double = 2.0,
        maxQuickFrames: Int64 = 90
    ) -> Int64? {
        guard totalFrames > 0, frameRate.isFinite, frameRate > 0, targetSeconds > 0 else {
            return nil
        }
        let targetFrames = Int64((frameRate * targetSeconds).rounded())
        let clamped = min(max(Int64(1), targetFrames), max(Int64(1), maxQuickFrames))
        // If Stage 1 would already cover >= 75% of the clip (or the entire clip), encode full directly.
        if clamped >= totalFrames || Double(clamped) >= Double(totalFrames) * 0.75 {
            return nil
        }
        return clamped
    }

    enum CodingKeys: String, CodingKey {
        case state
        case quickProxyPath = "quick_proxy_path"
        case fullProxyPath = "full_proxy_path"
        case stillImagePath = "still_image_path"
        case framesCompleted = "frames_completed"
        case totalFrames = "total_frames"
        case shouldLoopPlayback = "should_loop_playback"
        case previewMode = "preview_mode"
        case isOutsideDefaultSandboxCache = "outside_default_sandbox_cache"
        case errorMessage = "error_message"
    }
}

public struct BRAWDActivityStatus: Codable, Equatable, Sendable {
    public let isPaused: Bool
    public let activeJobCount: Int
    public let currentFileName: String?
    public let currentOperation: String?
    public let progress: Double?
    public let previewMode: PreviewCreationMode
    public let cacheDirectoryPath: String
    public let usingFallbackCacheDirectory: Bool

    public init(
        isPaused: Bool,
        activeJobCount: Int,
        currentFileName: String? = nil,
        currentOperation: String? = nil,
        progress: Double? = nil,
        previewMode: PreviewCreationMode = .fullVideoPreview,
        cacheDirectoryPath: String,
        usingFallbackCacheDirectory: Bool = false
    ) {
        self.isPaused = isPaused
        self.activeJobCount = activeJobCount
        self.currentFileName = currentFileName
        self.currentOperation = currentOperation
        self.progress = progress
        self.previewMode = previewMode
        self.cacheDirectoryPath = cacheDirectoryPath
        self.usingFallbackCacheDirectory = usingFallbackCacheDirectory
    }
}

public struct BRAWDCacheOverview: Codable, Equatable, Sendable {
    public let directoryPath: String
    public let usingFallbackDirectory: Bool
    public let totalManagedBytes: Int64
    public let entryCount: Int
    public let maxBytes: Int64
    public let autoCleanDays: Int

    public init(
        directoryPath: String,
        usingFallbackDirectory: Bool,
        totalManagedBytes: Int64,
        entryCount: Int,
        maxBytes: Int64,
        autoCleanDays: Int
    ) {
        self.directoryPath = directoryPath
        self.usingFallbackDirectory = usingFallbackDirectory
        self.totalManagedBytes = totalManagedBytes
        self.entryCount = entryCount
        self.maxBytes = maxBytes
        self.autoCleanDays = autoCleanDays
    }
}
