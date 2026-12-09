import CoreGraphics
import Foundation

public enum PreviewLayout {
    public static let defaultTargetWidth: CGFloat = 960
    public static let defaultMinWidth: CGFloat = 640
    public static let defaultMaxHeightFraction: CGFloat = 0.75
    public static let defaultMaxWidthFraction: CGFloat = 0.80
    public static let defaultFallbackAspectRatio: CGFloat = 16.0 / 9.0
    public static let defaultScreenSize = CGSize(width: 1440, height: 900)

    /// Computes Quick Look `preferredContentSize` matching the clip's exact display aspect ratio
    /// so `AVPlayerView` fills the window edge-to-edge without black letterbox/pillarbox bars.
    public static func preferredContentSize(
        videoWidth: CGFloat,
        videoHeight: CGFloat,
        pixelAspectRatio: CGFloat = 1.0,
        screenSize: CGSize = defaultScreenSize,
        targetWidth: CGFloat = defaultTargetWidth,
        minWidth: CGFloat = defaultMinWidth,
        maxWidthFraction: CGFloat = defaultMaxWidthFraction,
        maxHeightFraction: CGFloat = defaultMaxHeightFraction
    ) -> CGSize {
        let safeScreen = (screenSize.width.isFinite && screenSize.height.isFinite && screenSize.width > 0 && screenSize.height > 0)
            ? screenSize
            : defaultScreenSize

        let displayAspect: CGFloat
        if videoWidth.isFinite, videoHeight.isFinite, pixelAspectRatio.isFinite,
           videoWidth > 0, videoHeight > 0, pixelAspectRatio > 0 {
            let computed = (videoWidth / videoHeight) * pixelAspectRatio
            displayAspect = (computed.isFinite && computed > 0.05 && computed < 20.0)
                ? computed
                : defaultFallbackAspectRatio
        } else {
            displayAspect = defaultFallbackAspectRatio
        }

        let safeMinWidth = max(200, minWidth.isFinite ? minWidth : defaultMinWidth)
        let maxWidth = max(200, safeScreen.width * min(max(maxWidthFraction, 0.3), 0.95))
        let maxHeight = max(200, safeScreen.height * min(max(maxHeightFraction, 0.3), 0.95))

        var width = max(safeMinWidth, targetWidth.isFinite && targetWidth > 0 ? targetWidth : defaultTargetWidth)
        width = min(width, maxWidth)
        var height = width / displayAspect

        // Clamp proportionally to fit within screen height while preserving the exact aspect ratio.
        if height > maxHeight {
            let scale = maxHeight / height
            height = maxHeight
            width *= scale
        }

        // Guard against width exceeding maxWidth after any adjustment.
        if width > maxWidth {
            let scale = maxWidth / width
            width = maxWidth
            height *= scale
        }

        return CGSize(
            width: max(1, width.rounded()),
            height: max(1, height.rounded())
        )
    }

    /// Computes effective display size from an `AVAssetTrack`'s `naturalSize` and `preferredTransform`
    /// (correctly swapping width/height for 90°/270° rotated portrait videos).
    public static func effectiveTrackSize(
        naturalSize: CGSize,
        preferredTransform: CGAffineTransform
    ) -> CGSize {
        guard naturalSize.width.isFinite, naturalSize.height.isFinite,
              naturalSize.width > 0, naturalSize.height > 0 else {
            return .zero
        }
        let transformed = naturalSize.applying(preferredTransform)
        return CGSize(width: abs(transformed.width), height: abs(transformed.height))
    }
}
