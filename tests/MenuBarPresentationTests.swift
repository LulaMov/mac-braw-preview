import Foundation
import Testing
#if canImport(MacBRAWCore)
@testable import MacBRAWCore
#endif

@Suite("MenuBarPresentation")
struct MenuBarPresentationTests {
    @Test("Formats idle, active with progress, active without progress, and paused states with SF Symbols and English copy")
    func formatsActivityStates() {
        let idle = BRAWDActivityStatus(
            isPaused: false,
            activeJobCount: 0,
            previewMode: .fullVideoPreview,
            cacheDirectoryPath: "/Users/test/Library/Caches/com.lulamov.BRAWPreview"
        )
        #expect(MenuBarStatusFormatter.symbolName(for: idle) == "film")
        #expect(MenuBarStatusFormatter.statusTitle(for: idle) == "Status: Idle")
        #expect(MenuBarStatusFormatter.statusItemBadgeText(for: idle) == nil)

        let rendering = BRAWDActivityStatus(
            isPaused: false,
            activeJobCount: 1,
            currentFileName: "C005.braw",
            currentOperation: "Rendering",
            progress: 0.42,
            previewMode: .fullVideoPreview,
            cacheDirectoryPath: "/Users/test/Library/Caches/com.lulamov.BRAWPreview"
        )
        #expect(MenuBarStatusFormatter.symbolName(for: rendering) == "film.stack.fill")
        #expect(MenuBarStatusFormatter.statusTitle(for: rendering) == "Rendering: C005.braw (42%)")
        #expect(MenuBarStatusFormatter.statusItemBadgeText(for: rendering) == "42%")

        let thumbnailing = BRAWDActivityStatus(
            isPaused: false,
            activeJobCount: 1,
            currentFileName: "profile.braw",
            currentOperation: "Thumbnail",
            progress: nil,
            previewMode: .onlyThumbnails,
            cacheDirectoryPath: "/Users/test/Library/Caches/com.lulamov.BRAWPreview"
        )
        #expect(MenuBarStatusFormatter.symbolName(for: thumbnailing) == "film.stack.fill")
        #expect(MenuBarStatusFormatter.statusTitle(for: thumbnailing) == "Processing: profile.braw")
        #expect(MenuBarStatusFormatter.statusItemBadgeText(for: thumbnailing) == "•••")

        let paused = BRAWDActivityStatus(
            isPaused: true,
            activeJobCount: 0,
            previewMode: .videoPreview5s,
            cacheDirectoryPath: "/Users/test/Library/Caches/com.lulamov.BRAWPreview"
        )
        #expect(MenuBarStatusFormatter.symbolName(for: paused) == "pause.circle")
        #expect(MenuBarStatusFormatter.statusTitle(for: paused) == "Status: Paused (Cache Only)")
        #expect(MenuBarStatusFormatter.statusItemBadgeText(for: paused) == nil)
    }

    @Test("Formats cache summary and warns when falling back from an unavailable custom cache directory")
    func formatsCacheOverview() {
        let empty = BRAWDCacheOverview(
            directoryPath: "/Volumes/FastSSD/Cache",
            usingFallbackDirectory: false,
            totalManagedBytes: 0,
            entryCount: 0,
            maxBytes: 2 * 1024 * 1024 * 1024,
            autoCleanDays: 30
        )
        #expect(MenuBarStatusFormatter.cacheSummaryTitle(for: empty).contains("(0 items)"))

        let singleFallback = BRAWDCacheOverview(
            directoryPath: "/Users/test/Library/Caches/com.lulamov.BRAWPreview",
            usingFallbackDirectory: true,
            totalManagedBytes: 10 * 1024 * 1024,
            entryCount: 1,
            maxBytes: 2 * 1024 * 1024 * 1024,
            autoCleanDays: 30
        )
        let summary = MenuBarStatusFormatter.cacheSummaryTitle(for: singleFallback)
        #expect(summary.contains("(1 item)"))
        #expect(summary.contains("Fallback folder"))
    }
}
