import Foundation

public enum BRAWDConstants {
    public static let appBundleIdentifier = "com.lulamov.BRAWPreview"
    public static let previewExtensionBundleIdentifier = "com.lulamov.BRAWPreview.PreviewExtension"
    public static let thumbnailExtensionBundleIdentifier = "com.lulamov.BRAWPreview.ThumbnailExtension"
    public static let xpcServiceName = "com.lulamov.BRAWPreview.BRAWD"
    public static let exportedUTI = "com.blackmagicdesign.braw"
    public static let vendorUTI = "com.blackmagic-design.braw-movie"
    public static let errorDomain = "com.lulamov.BRAWPreview.BRAWD"
    public static let activityNotificationName = "com.lulamov.BRAWPreview.activityDidChange"
    public static let defaultProxyMaxWidth = 1280
    public static let defaultStillPreviewMaxPixelSize = 1920
    public static let useConfiguredProxyMaxWidth = 0
}

public enum BRAWDErrorCode {
    public static let previewCreationPaused = 10
    public static let unauthorizedCachePath = 11
    public static let invalidCacheDirectory = 12
}

@objc(BRAWDProtocol)
public protocol BRAWDProtocol {
    @objc(probePath:fileHandle:reply:)
    func probe(path: String, fileHandle: FileHandle?, reply: @escaping @Sendable (Data?, NSError?) -> Void)

    @objc(proxyPath:fileHandle:maxWidth:reply:)
    func proxy(path: String, fileHandle: FileHandle?, maxWidth: Int, reply: @escaping @Sendable (URL?, NSError?) -> Void)

    @objc(thumbnailPath:fileHandle:maxPixelSize:reply:)
    func thumbnail(path: String, fileHandle: FileHandle?, maxPixelSize: Int, reply: @escaping @Sendable (Data?, NSError?) -> Void)

    @objc(startProxyPath:fileHandle:maxWidth:reply:)
    func startProxy(path: String, fileHandle: FileHandle?, maxWidth: Int, reply: @escaping @Sendable (Data?, NSError?) -> Void)

    @objc(proxyStatusPath:maxWidth:reply:)
    func proxyStatus(path: String, maxWidth: Int, reply: @escaping @Sendable (Data?, NSError?) -> Void)

    @objc(cancelProxyPath:maxWidth:reply:)
    func cancelProxy(path: String, maxWidth: Int, reply: @escaping @Sendable (Bool) -> Void)

    @objc(activityStatusWithReply:)
    func activityStatus(reply: @escaping @Sendable (Data?, NSError?) -> Void)

    @objc(setPaused:reply:)
    func setPaused(_ paused: Bool, reply: @escaping @Sendable (Data?, NSError?) -> Void)

    @objc(openCachedFileAtPath:reply:)
    func openCachedFile(path: String, reply: @escaping @Sendable (FileHandle?, Int64, NSError?) -> Void)

    @objc(cacheOverviewWithReply:)
    func cacheOverview(reply: @escaping @Sendable (Data?, NSError?) -> Void)

    @objc(clearCacheWithReply:)
    func clearCache(reply: @escaping @Sendable (Data?, NSError?) -> Void)

    @objc(applyCacheConfigurationWithDirectoryPath:maxBytes:autoCleanDays:reply:)
    func applyCacheConfiguration(
        customDirectoryPath: String?,
        maxBytes: Int64,
        autoCleanDays: Int,
        reply: @escaping @Sendable (Data?, NSError?) -> Void
    )
}

public enum BRAWDErrorBridge {
    public static func makeNSError(code: Int, message: String) -> NSError {
        NSError(
            domain: BRAWDConstants.errorDomain,
            code: code,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }

    public static func from(_ error: Error) -> NSError {
        if let nsError = error as NSError?, nsError.domain == BRAWDConstants.errorDomain {
            return nsError
        }
        return makeNSError(code: 1, message: error.localizedDescription)
    }
}
