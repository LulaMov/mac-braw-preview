import Foundation
import Testing
#if canImport(MacBRAWCore)
@testable import MacBRAWCore
#endif

@Suite("CacheSettings")
struct CacheSettingsTests {
    @Test("Clamps cache limit between 128 MiB and 64 GiB")
    func clampsBounds() {
        #expect(CacheSettings.clampedLimitBytes(10) == CacheSettings.minCacheLimitBytes)
        #expect(CacheSettings.clampedLimitBytes(-5) == CacheSettings.minCacheLimitBytes)
        #expect(CacheSettings.clampedLimitBytes(100 * 1024 * 1024 * 1024) == CacheSettings.maxCacheLimitBytes)
        #expect(CacheSettings.clampedLimitBytes(4 * 1024 * 1024 * 1024) == 4 * 1024 * 1024 * 1024)
    }

    @Test("Persists and loads cache limit from UserDefaults with 2 GiB fallback")
    func persistsLimit() throws {
        let suite = "com.lulamov.BRAWPreview.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(CacheSettings.loadLimitBytes(from: defaults) == CacheSettings.defaultCacheLimitBytes)

        CacheSettings.saveLimitBytes(3 * 1024 * 1024 * 1024, to: defaults)
        #expect(CacheSettings.loadLimitBytes(from: defaults) == 3 * 1024 * 1024 * 1024)
    }

    @Test("Prewarm on thumbnail preference defaults to true and persists toggle")
    func persistsPrewarmPreference() throws {
        let suite = "com.lulamov.BRAWPreview.prewarm.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(CacheSettings.loadPrewarmOnThumbnail(from: defaults) == true)

        CacheSettings.savePrewarmOnThumbnail(false, to: defaults)
        #expect(CacheSettings.loadPrewarmOnThumbnail(from: defaults) == false)

        CacheSettings.savePrewarmOnThumbnail(true, to: defaults)
        #expect(CacheSettings.loadPrewarmOnThumbnail(from: defaults) == true)
    }

    @Test("Proxy max width normalizes to 960/1280/1920 with 1280 fallback and persists alongside includeAudio")
    func persistsProxyResolutionAndAudioPreferences() throws {
        let suite = "com.lulamov.BRAWPreview.proxyopts.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(CacheSettings.normalizedProxyMaxWidth(960) == 960)
        #expect(CacheSettings.normalizedProxyMaxWidth(1280) == 1280)
        #expect(CacheSettings.normalizedProxyMaxWidth(1920) == 1920)
        #expect(CacheSettings.normalizedProxyMaxWidth(720) == 1280)
        #expect(CacheSettings.normalizedProxyMaxWidth(-1) == 1280)

        #expect(CacheSettings.loadProxyMaxWidth(from: defaults) == 1280)
        CacheSettings.saveProxyMaxWidth(1920, to: defaults)
        #expect(CacheSettings.loadProxyMaxWidth(from: defaults) == 1920)
        CacheSettings.saveProxyMaxWidth(960, to: defaults)
        #expect(CacheSettings.loadProxyMaxWidth(from: defaults) == 960)

        #expect(CacheSettings.loadIncludeAudio(from: defaults) == false)
        CacheSettings.saveIncludeAudio(true, to: defaults)
        #expect(CacheSettings.loadIncludeAudio(from: defaults) == true)
    }

    @Test("PreviewCreationMode defaults to fullVideoPreview, persists all 4 modes, falls back on unknown raw values, and reports capabilities")
    func previewCreationModePersistenceAndCapabilities() throws {
        let suite = "com.lulamov.BRAWPreview.modes.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(CacheSettings.loadPreviewMode(from: defaults) == .fullVideoPreview)

        for mode in PreviewCreationMode.allCases {
            CacheSettings.savePreviewMode(mode, to: defaults)
            #expect(CacheSettings.loadPreviewMode(from: defaults) == mode)
            #expect(!mode.displayTitle.isEmpty)
            #expect(!mode.displayDescription.isEmpty)
        }

        defaults.set("nonexistent_mode", forKey: CacheSettings.previewModeKey)
        #expect(CacheSettings.loadPreviewMode(from: defaults) == .fullVideoPreview)

        #expect(PreviewCreationMode.onlyThumbnails.supportsProxyResolution == false)
        #expect(PreviewCreationMode.onlyThumbnails.supportsAudio == false)
        #expect(PreviewCreationMode.onlyThumbnails.supportsPrewarm == false)

        #expect(PreviewCreationMode.scrubbingThumbnails.supportsProxyResolution == true)
        #expect(PreviewCreationMode.scrubbingThumbnails.supportsAudio == false)
        #expect(PreviewCreationMode.scrubbingThumbnails.supportsPrewarm == true)

        #expect(PreviewCreationMode.videoPreview5s.supportsProxyResolution == true)
        #expect(PreviewCreationMode.videoPreview5s.supportsAudio == true)
        #expect(PreviewCreationMode.videoPreview5s.supportsPrewarm == true)

        #expect(PreviewCreationMode.fullVideoPreview.supportsProxyResolution == true)
        #expect(PreviewCreationMode.fullVideoPreview.supportsAudio == true)
        #expect(PreviewCreationMode.fullVideoPreview.supportsPrewarm == true)
    }

    @Test("PreviewCreationPaused defaults to false and persists round-trip")
    func persistsPreviewPaused() throws {
        let suite = "com.lulamov.BRAWPreview.paused.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(CacheSettings.loadPreviewPaused(from: defaults) == false)
        CacheSettings.savePreviewPaused(true, to: defaults)
        #expect(CacheSettings.loadPreviewPaused(from: defaults) == true)
        CacheSettings.savePreviewPaused(false, to: defaults)
        #expect(CacheSettings.loadPreviewPaused(from: defaults) == false)
    }

    @Test("Auto-clean days defaults to 30, preserves 0 (Never), clamps bounds 0...3650, and persists")
    func persistsAndClampsAutoCleanDays() throws {
        let suite = "com.lulamov.BRAWPreview.autoclean.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(CacheSettings.defaultAutoCleanDays == 30)
        #expect(CacheSettings.loadAutoCleanDays(from: defaults) == 30)
        #expect(CacheSettings.clampedAutoCleanDays(-10) == 0)
        #expect(CacheSettings.clampedAutoCleanDays(0) == 0)
        #expect(CacheSettings.clampedAutoCleanDays(30) == 30)
        #expect(CacheSettings.clampedAutoCleanDays(99_999) == 3650)

        CacheSettings.saveAutoCleanDays(0, to: defaults)
        #expect(CacheSettings.loadAutoCleanDays(from: defaults) == 0)

        CacheSettings.saveAutoCleanDays(15, to: defaults)
        #expect(CacheSettings.loadAutoCleanDays(from: defaults) == 15)
    }

    @Test("Custom cache directory rejects unsafe or relative paths and standardizes valid absolute directories")
    func normalizesAndPersistsCustomCacheDirectory() throws {
        let suite = "com.lulamov.BRAWPreview.customdir.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(CacheSettings.normalizedCustomCacheDirectoryPath(nil) == nil)
        #expect(CacheSettings.normalizedCustomCacheDirectoryPath("") == nil)
        #expect(CacheSettings.normalizedCustomCacheDirectoryPath("   ") == nil)
        #expect(CacheSettings.normalizedCustomCacheDirectoryPath("relative/cache") == nil)
        #expect(CacheSettings.normalizedCustomCacheDirectoryPath("/") == nil)
        #expect(CacheSettings.normalizedCustomCacheDirectoryPath("/Volumes/SSD/\0bad") == nil)

        let normalized = CacheSettings.normalizedCustomCacheDirectoryPath("/Volumes/FastSSD/Sub/../BRAWCache/")
        #expect(normalized == "/Volumes/FastSSD/BRAWCache")

        #expect(CacheSettings.loadCustomCacheDirectoryURL(from: defaults) == nil)
        CacheSettings.saveCustomCacheDirectoryPath("/Volumes/FastSSD/BRAWCache/", to: defaults)
        #expect(CacheSettings.loadCustomCacheDirectoryURL(from: defaults)?.path == "/Volumes/FastSSD/BRAWCache")

        CacheSettings.saveCustomCacheDirectoryPath(nil, to: defaults)
        #expect(CacheSettings.loadCustomCacheDirectoryURL(from: defaults) == nil)
    }
}
