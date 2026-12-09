import Foundation

public enum MenuBarStatusFormatter {
    public static func symbolName(for status: BRAWDActivityStatus) -> String {
        if status.isPaused {
            return "pause.circle"
        }
        if status.activeJobCount > 0 {
            return "film.stack.fill"
        }
        return "film"
    }

    public static func statusItemBadgeText(for status: BRAWDActivityStatus) -> String? {
        guard !status.isPaused, status.activeJobCount > 0 else {
            return nil
        }
        if let progress = status.progress, progress.isFinite {
            let pct = Int((min(1.0, max(0.0, progress)) * 100.0).rounded())
            return "\(pct)%"
        }
        return "•••"
    }

    public static func statusTitle(for status: BRAWDActivityStatus) -> String {
        if status.isPaused {
            return "Status: Paused (Cache Only)"
        }
        if status.activeJobCount > 0 {
            let clip = status.currentFileName ?? "BRAW clip"
            if let progress = status.progress, progress.isFinite {
                let pct = Int((min(1.0, max(0.0, progress)) * 100.0).rounded())
                let verb = (status.currentOperation == "Prewarming") ? "Prewarming" : "Rendering"
                return "\(verb): \(clip) (\(pct)%)"
            }
            return "Processing: \(clip)"
        }
        return "Status: Idle"
    }

    public static func cacheSummaryTitle(for overview: BRAWDCacheOverview) -> String {
        let sizeString = ByteCountFormatter.string(
            fromByteCount: overview.totalManagedBytes,
            countStyle: .file
        )
        let noun = overview.entryCount == 1 ? "item" : "items"
        let base = "Cache: \(sizeString) (\(overview.entryCount) \(noun))"
        if overview.usingFallbackDirectory {
            return "\(base) — Fallback folder active"
        }
        return base
    }
}
