import Foundation

public enum PreviewCreationMode: String, CaseIterable, Codable, Equatable, Sendable {
    case onlyThumbnails = "only_thumbnails"
    case scrubbingThumbnails = "scrubbing_thumbnails"
    case videoPreview5s = "video_preview_5s"
    case fullVideoPreview = "full"

    public var displayTitle: String {
        switch self {
        case .onlyThumbnails:
            return "Only Thumbnails"
        case .scrubbingThumbnails:
            return "Scrubbing Thumbnails"
        case .videoPreview5s:
            return "5s Video Preview"
        case .fullVideoPreview:
            return "Full Video Preview"
        }
    }

    public var displayDescription: String {
        switch self {
        case .onlyThumbnails:
            return "Creates only the Finder video thumbnail; pressing Space shows a single high-resolution frame."
        case .scrubbingThumbnails:
            return "Extracts 30 frames across the full video duration and loops them when pressing Space."
        case .videoPreview5s:
            return "Generates a video preview of only the first 5 seconds."
        case .fullVideoPreview:
            return "Creates a full-length proxy video for Quick Look preview."
        }
    }

    public var supportsProxyResolution: Bool {
        self != .onlyThumbnails
    }

    public var supportsAudio: Bool {
        self == .videoPreview5s || self == .fullVideoPreview
    }

    public var supportsPrewarm: Bool {
        self != .onlyThumbnails
    }
}

public struct CacheSettings: Sendable {
    public static let minCacheLimitBytes: Int64 = 128 * 1024 * 1024 // 128 MiB
    public static let maxCacheLimitBytes: Int64 = 64 * 1024 * 1024 * 1024 // 64 GiB
    public static let defaultCacheLimitBytes: Int64 = CacheStore.defaultMaxBytes
    public static let suiteName = "com.lulamov.BRAWPreview"
    public static let cacheLimitKey = "CacheLimitBytes"
    public static let prewarmOnThumbnailKey = "PrewarmProxyOnThumbnail"
    public static let defaultPrewarmOnThumbnail = true
    public static let proxyMaxWidthKey = "ProxyMaxWidth"
    public static let allowedProxyMaxWidths: [Int] = [960, 1280, 1920]
    public static let defaultProxyMaxWidth: Int = 1280
    public static let includeAudioKey = "IncludeAudioInProxy"
    public static let defaultIncludeAudio = false

    public static let previewModeKey = "PreviewCreationMode"
    public static let defaultPreviewMode: PreviewCreationMode = .fullVideoPreview
    public static let previewPausedKey = "PreviewCreationPaused"
    public static let defaultPreviewPaused = false
    public static let customCacheDirectoryKey = "CustomCacheDirectoryPath"
    public static let autoCleanDaysKey = "CacheAutoCleanDays"
    public static let defaultAutoCleanDays: Int = 30
    public static let maxAutoCleanDays: Int = 3650
    public static let autoCleanDayPresets: [Int] = [1, 7, 15, 30, 60, 90, 0]

    public static func loadPreviewMode(from defaults: UserDefaults = .standard) -> PreviewCreationMode {
        guard let raw = defaults.string(forKey: previewModeKey),
              let mode = PreviewCreationMode(rawValue: raw) else {
            return defaultPreviewMode
        }
        return mode
    }

    public static func savePreviewMode(_ mode: PreviewCreationMode, to defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: previewModeKey)
    }

    public static func loadPreviewPaused(from defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: previewPausedKey) != nil else {
            return defaultPreviewPaused
        }
        return defaults.bool(forKey: previewPausedKey)
    }

    public static func savePreviewPaused(_ paused: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(paused, forKey: previewPausedKey)
    }

    public static func normalizedCustomCacheDirectoryPath(_ rawPath: String?) -> String? {
        guard let rawPath else { return nil }
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.hasPrefix("/"),
              !trimmed.utf8.contains(0) else {
            return nil
        }
        let standardized = URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL.path
        guard !standardized.isEmpty, standardized != "/" else {
            return nil
        }
        return standardized
    }

    public static func loadCustomCacheDirectoryURL(from defaults: UserDefaults = .standard) -> URL? {
        guard let normalized = normalizedCustomCacheDirectoryPath(defaults.string(forKey: customCacheDirectoryKey)) else {
            return nil
        }
        return URL(fileURLWithPath: normalized, isDirectory: true).standardizedFileURL
    }

    public static func saveCustomCacheDirectoryPath(_ rawPath: String?, to defaults: UserDefaults = .standard) {
        if let normalized = normalizedCustomCacheDirectoryPath(rawPath) {
            defaults.set(normalized, forKey: customCacheDirectoryKey)
        } else {
            defaults.removeObject(forKey: customCacheDirectoryKey)
        }
    }

    public static func clampedAutoCleanDays(_ requested: Int) -> Int {
        min(max(0, requested), maxAutoCleanDays)
    }

    public static func loadAutoCleanDays(from defaults: UserDefaults = .standard) -> Int {
        guard let stored = defaults.object(forKey: autoCleanDaysKey) as? NSNumber else {
            return defaultAutoCleanDays
        }
        return clampedAutoCleanDays(stored.intValue)
    }

    public static func saveAutoCleanDays(_ days: Int, to defaults: UserDefaults = .standard) {
        defaults.set(clampedAutoCleanDays(days), forKey: autoCleanDaysKey)
    }

    public static func autoCleanDisplayLabel(forDays days: Int) -> String {
        switch days {
        case 0:
            return "Never"
        case 1:
            return "1 Day"
        case 30:
            return "30 Days (Default)"
        default:
            return "\(days) Days"
        }
    }

    public static func normalizedProxyMaxWidth(_ requested: Int) -> Int {
        allowedProxyMaxWidths.contains(requested) ? requested : defaultProxyMaxWidth
    }

    public static func loadProxyMaxWidth(from defaults: UserDefaults = .standard) -> Int {
        guard let stored = defaults.object(forKey: proxyMaxWidthKey) as? NSNumber else {
            return defaultProxyMaxWidth
        }
        return normalizedProxyMaxWidth(stored.intValue)
    }

    public static func saveProxyMaxWidth(_ width: Int, to defaults: UserDefaults = .standard) {
        defaults.set(normalizedProxyMaxWidth(width), forKey: proxyMaxWidthKey)
    }

    public static func loadIncludeAudio(from defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: includeAudioKey) != nil else {
            return defaultIncludeAudio
        }
        return defaults.bool(forKey: includeAudioKey)
    }

    public static func saveIncludeAudio(_ enabled: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: includeAudioKey)
    }

    public static func loadPrewarmOnThumbnail(from defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: prewarmOnThumbnailKey) != nil else {
            return defaultPrewarmOnThumbnail
        }
        return defaults.bool(forKey: prewarmOnThumbnailKey)
    }

    public static func savePrewarmOnThumbnail(_ enabled: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: prewarmOnThumbnailKey)
    }

    public static func clampedLimitBytes(_ requested: Int64) -> Int64 {
        min(max(requested, minCacheLimitBytes), maxCacheLimitBytes)
    }

    public static func loadLimitBytes(from defaults: UserDefaults = .standard) -> Int64 {
        guard defaults.object(forKey: cacheLimitKey) != nil else {
            return defaultCacheLimitBytes
        }
        let stored = defaults.object(forKey: cacheLimitKey) as? NSNumber
        guard let value = stored?.int64Value, value > 0 else {
            return defaultCacheLimitBytes
        }
        return clampedLimitBytes(value)
    }

    public static func saveLimitBytes(_ bytes: Int64, to defaults: UserDefaults = .standard) {
        defaults.set(clampedLimitBytes(bytes), forKey: cacheLimitKey)
    }
}
