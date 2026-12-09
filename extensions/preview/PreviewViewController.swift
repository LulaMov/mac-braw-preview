import AVFoundation
import AVKit
import Cocoa
import Combine
import CoreMedia
import ImageIO
import os
import Quartz
import SwiftUI
#if canImport(MacBRAWCore)
import MacBRAWCore
#endif

enum PreviewPlaybackSource: Equatable {
    case directURL(URL)
    case streamed(id: String, asset: AVURLAsset, loader: FileHandleAssetResourceLoader)

    var sourceID: String {
        switch self {
        case .directURL(let url):
            return url.path
        case .streamed(let id, _, _):
            return id
        }
    }

    var retainedLoader: FileHandleAssetResourceLoader? {
        switch self {
        case .directURL:
            return nil
        case .streamed(_, _, let loader):
            return loader
        }
    }

    func makePlayerItem() -> AVPlayerItem {
        switch self {
        case .directURL(let url):
            return AVPlayerItem(url: url)
        case .streamed(_, let asset, _):
            return AVPlayerItem(asset: asset)
        }
    }

    static func == (lhs: PreviewPlaybackSource, rhs: PreviewPlaybackSource) -> Bool {
        lhs.sourceID == rhs.sourceID
    }
}

@MainActor
final class PreviewDisplayState: ObservableObject {
    @Published var fileName: String = ""
    @Published var metadata: ClipMetadata?
    @Published var activePlaybackSource: PreviewPlaybackSource?
    @Published var activeProxyHasAudio: Bool = false
    @Published var shouldLoopVideo: Bool = false
    @Published var staticPreviewImage: NSImage?
    @Published var isQuickStagePlaying: Bool = false
    @Published var encodingProgress: Double = 0
    @Published var placeholderThumbnail: NSImage?
    @Published var statusMessage: String = "Loading first frame…"
    @Published var isLoading: Bool = true
    @Published var isPausedNotice: Bool = false
}

struct BRAWPreviewContentView: View {
    @ObservedObject var state: PreviewDisplayState

    var body: some View {
        ZStack {
            if let playbackSource = state.activePlaybackSource {
                ProxyPlayerContainer(
                    source: playbackSource,
                    isMuted: !state.activeProxyHasAudio,
                    shouldLoop: state.shouldLoopVideo
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let staticImage = state.staticPreviewImage {
                Image(nsImage: staticImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                placeholderArea
            }
        }
        .overlay(alignment: .topLeading) {
            if let meta = state.metadata {
                metadataOverlay(meta)
                    .padding(10)
            }
        }
        .overlay(alignment: .topTrailing) {
            if state.isQuickStagePlaying {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Preparing full preview \(Int((state.encodingProgress * 100).rounded()))%")
                        .font(.caption2.monospacedDigit())
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
    }

    private var placeholderArea: some View {
        ZStack {
            Color.clear

            if let thumb = state.placeholderThumbnail {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            VStack(spacing: 8) {
                if state.isLoading {
                    ProgressView()
                        .controlSize(.regular)
                } else if state.isPausedNotice {
                    Image(systemName: "pause.circle")
                        .font(.system(size: 30))
                } else {
                    Image(systemName: "film")
                        .font(.system(size: 30))
                }
                Text(state.fileName.isEmpty ? "Blackmagic RAW" : state.fileName)
                    .font(.headline)
                Text(state.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
            .padding(14)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func metadataOverlay(_ meta: ClipMetadata) -> some View {
        HStack(spacing: 10) {
            Text("\(meta.width)×\(meta.height)")
            Text(String(format: "%.2f fps", meta.frameRate))
            Text("\(meta.frameCount) f")
            if meta.audioChannels > 0 {
                if state.activeProxyHasAudio && state.activePlaybackSource != nil {
                    let chLabel = meta.audioChannels > 2 ? "\(meta.audioChannels)→2 ch" : "\(meta.audioChannels) ch"
                    Label(chLabel, systemImage: "speaker.wave.2")
                } else {
                    Label("\(meta.audioChannels) ch", systemImage: "speaker.slash")
                }
            }
            Text(meta.isSynthetic ? "Fake" : "BRAW")
                .font(.caption2.bold())
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    (meta.isSynthetic ? Color.orange : Color.green).opacity(0.25),
                    in: Capsule()
                )
        }
        .font(.caption2.monospacedDigit())
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
    }
}

private struct ProxyPlayerContainer: NSViewRepresentable {
    let source: PreviewPlaybackSource
    let isMuted: Bool
    let shouldLoop: Bool

    @MainActor
    final class Coordinator {
        var player: AVPlayer?
        var currentSourceID: String?
        var retainedLoader: FileHandleAssetResourceLoader?
        var endObserver: NSObjectProtocol?
        var shouldLoop: Bool = false

        func attachEndObserver(for item: AVPlayerItem) {
            removeEndObserver()
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.shouldLoop, let player = self.player else { return }
                    player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
                        if finished {
                            DispatchQueue.main.async {
                                player.play()
                            }
                        }
                    }
                }
            }
        }

        func removeEndObserver() {
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
                self.endObserver = nil
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.videoGravity = .resizeAspect
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor

        let item = source.makePlayerItem()
        let player = AVPlayer(playerItem: item)
        player.isMuted = isMuted
        view.player = player

        context.coordinator.player = player
        context.coordinator.currentSourceID = source.sourceID
        context.coordinator.retainedLoader = source.retainedLoader
        context.coordinator.shouldLoop = shouldLoop
        context.coordinator.attachEndObserver(for: item)
        player.play()
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        nsView.controlsStyle = .floating
        nsView.videoGravity = .resizeAspect
        nsView.layer?.backgroundColor = NSColor.clear.cgColor
        context.coordinator.player?.isMuted = isMuted
        context.coordinator.shouldLoop = shouldLoop

        guard context.coordinator.currentSourceID != source.sourceID else { return }

        let newItem = source.makePlayerItem()
        context.coordinator.retainedLoader = source.retainedLoader
        context.coordinator.currentSourceID = source.sourceID

        // Seamless Stage 1 -> Stage 2 upgrade preserving exact playback position and play/pause state.
        if let existingPlayer = context.coordinator.player {
            existingPlayer.isMuted = isMuted
            let resumeTime = existingPlayer.currentTime()
            let wasPlaying = existingPlayer.timeControlStatus != .paused || existingPlayer.rate > 0
            existingPlayer.replaceCurrentItem(with: newItem)
            context.coordinator.attachEndObserver(for: newItem)

            if resumeTime.isValid && resumeTime.isNumeric && CMTimeGetSeconds(resumeTime) > 0.02 {
                existingPlayer.seek(to: resumeTime, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                    if wasPlaying {
                        DispatchQueue.main.async {
                            existingPlayer.play()
                        }
                    }
                }
            } else if wasPlaying {
                existingPlayer.play()
            }
            return
        }

        let player = AVPlayer(playerItem: newItem)
        player.isMuted = isMuted
        nsView.player = player
        context.coordinator.player = player
        context.coordinator.attachEndObserver(for: newItem)
        player.play()
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: Coordinator) {
        coordinator.removeEndObserver()
        coordinator.player?.pause()
        nsView.player = nil
        coordinator.player = nil
        coordinator.currentSourceID = nil
        coordinator.retainedLoader = nil
    }
}

private final class OneShotCompletionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: ((Error?) -> Void)?

    init(_ handler: @escaping (Error?) -> Void) {
        self.handler = handler
    }

    func complete(_ error: Error? = nil) {
        lock.lock()
        let fn = handler
        handler = nil
        lock.unlock()
        fn?(error)
    }
}

final class PreviewViewController: NSViewController, @preconcurrency QLPreviewingController {
    private static let logger = Logger(subsystem: BRAWDConstants.previewExtensionBundleIdentifier, category: "PreviewViewController")

    private let state = PreviewDisplayState()
    private let client = BRAWDClient()
    private var loadTask: Task<Void, Never>?
    private var auxTasks: [Task<Void, Never>] = []
    private var activeFilePath: String?
    private var completedTerminalPreview = false

    override func loadView() {
        let hostingView = NSHostingView(rootView: BRAWPreviewContentView(state: state))
        hostingView.sizingOptions = []
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        self.view = hostingView
        self.preferredContentSize = PreviewLayout.preferredContentSize(
            videoWidth: 16,
            videoHeight: 9,
            screenSize: currentScreenVisibleSize()
        )
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        loadTask?.cancel()
        loadTask = nil
        for task in auxTasks { task.cancel() }
        auxTasks.removeAll()

        if let path = activeFilePath, !completedTerminalPreview {
            let xpcClient = self.client
            Task.detached(priority: .utility) {
                _ = await xpcClient.cancelProxy(path: path, maxWidth: BRAWDConstants.useConfiguredProxyMaxWidth)
            }
        }
        activeFilePath = nil
        state.activePlaybackSource = nil
        state.staticPreviewImage = nil
        state.activeProxyHasAudio = false
        state.shouldLoopVideo = false
        state.isQuickStagePlaying = false
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        let path = url.path
        activeFilePath = path
        completedTerminalPreview = false
        state.fileName = url.lastPathComponent
        state.metadata = nil
        state.activePlaybackSource = nil
        state.staticPreviewImage = nil
        state.activeProxyHasAudio = false
        state.shouldLoopVideo = false
        state.isQuickStagePlaying = false
        state.encodingProgress = 0
        state.placeholderThumbnail = nil
        state.statusMessage = "Preparing preview…"
        state.isLoading = true
        state.isPausedNotice = false

        loadTask?.cancel()
        for task in auxTasks { task.cancel() }
        auxTasks.removeAll()

        let xpcClient = self.client
        let completion = OneShotCompletionBox(handler)
        let proxyHandle = BRAWInputSource.openReadOnlyFileHandle(for: url)

        // Safety deadline so Quick Look never waits more than 300 ms even on slow storage.
        let deadlineTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            completion.complete(nil)
        }
        auxTasks = [deadlineTask]

        loadTask = Task { @MainActor [weak self] in
            guard let self else {
                try? proxyHandle?.close()
                completion.complete(nil)
                return
            }

            let initialStatus: ProxyStatus
            do {
                defer { try? proxyHandle?.close() }
                initialStatus = try await xpcClient.startProxy(
                    path: path,
                    fileHandle: proxyHandle,
                    maxWidth: BRAWDConstants.useConfiguredProxyMaxWidth
                )
            } catch {
                guard !Task.isCancelled else { return }
                Self.logger.error("startProxy failed: \(error.localizedDescription, privacy: .public)")
                self.state.statusMessage = "Failed to start preview: \(error.localizedDescription)"
                self.state.isLoading = false
                completion.complete(nil)
                return
            }

            // If paused on an uncached clip, complete immediately with zero probe/thumbnail SDK calls.
            if initialStatus.state == .paused {
                self.completedTerminalPreview = true
                self.state.isPausedNotice = true
                self.state.isLoading = false
                self.state.statusMessage = "Preview creation is paused in the menu bar."
                completion.complete(nil)
                return
            }

            // Immediate cache hit (.fullReady or .stillReady) or terminal failure:
            if await self.applyProxyStatus(initialStatus) {
                completion.complete(nil)
                // Populate optional metadata pill in background only when unpaused.
                self.scheduleMetadataPillIfUnpaused(url: url, path: path, completion: nil)
                return
            }

            // Cold/active generation: fetch accurate dimensions via probe (<=300ms) and placeholder thumbnail in parallel.
            self.scheduleMetadataPillIfUnpaused(url: url, path: path, completion: completion)
            self.schedulePlaceholderThumbnail(url: url, path: path)

            // Poll lightweight proxyStatus until preview completes, fails, or times out.
            let deadline = Date().addingTimeInterval(180)
            while !Task.isCancelled && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(75))
                guard !Task.isCancelled else { return }

                do {
                    let status = try await xpcClient.proxyStatus(
                        path: path,
                        maxWidth: BRAWDConstants.useConfiguredProxyMaxWidth
                    )
                    if await self.applyProxyStatus(status) {
                        completion.complete(nil)
                        return
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    Self.logger.error("proxyStatus failed: \(error.localizedDescription, privacy: .public)")
                    self.state.statusMessage = "Error checking preview status: \(error.localizedDescription)"
                    self.state.isLoading = false
                    completion.complete(nil)
                    return
                }
            }

            if !Task.isCancelled && !self.completedTerminalPreview {
                self.state.statusMessage = "Timed out waiting for preview."
                self.state.isLoading = false
                completion.complete(nil)
            }
        }
    }

    // MARK: - Auxiliary tasks

    private func schedulePlaceholderThumbnail(url: URL, path: String) {
        guard state.activePlaybackSource == nil, state.staticPreviewImage == nil else { return }
        let xpcClient = self.client
        let thumbHandle = BRAWInputSource.openReadOnlyFileHandle(for: url)
        let task = Task { @MainActor [weak self] in
            defer { try? thumbHandle?.close() }
            if let thumbData = try? await xpcClient.thumbnailPNG(path: path, fileHandle: thumbHandle, maxPixelSize: 960),
               let self,
               !Task.isCancelled,
               self.state.activePlaybackSource == nil,
               self.state.staticPreviewImage == nil {
                self.state.placeholderThumbnail = NSImage(data: thumbData)
            }
        }
        auxTasks.append(task)
    }

    private func scheduleMetadataPillIfUnpaused(url: URL, path: String, completion: OneShotCompletionBox?) {
        let xpcClient = self.client
        let probeHandle = BRAWInputSource.openReadOnlyFileHandle(for: url)
        let task = Task { @MainActor [weak self] in
            defer { try? probeHandle?.close() }
            if completion == nil {
                let activity = try? await xpcClient.activityStatus()
                if activity?.isPaused == true {
                    return
                }
            }
            let probeResult = try? await xpcClient.probe(path: path, fileHandle: probeHandle)
            guard let self, !Task.isCancelled else {
                completion?.complete(nil)
                return
            }
            if let meta = probeResult {
                self.state.metadata = meta
                if self.state.activePlaybackSource == nil && self.state.staticPreviewImage == nil {
                    self.updatePreferredContentSize(
                        videoWidth: CGFloat(meta.width),
                        videoHeight: CGFloat(meta.height),
                        source: "probe"
                    )
                }
            }
            completion?.complete(nil)
        }
        auxTasks.append(task)
    }

    // MARK: - Sizing & status helpers

    private func currentScreenVisibleSize() -> CGSize {
        if let screen = view.window?.screen ?? NSScreen.main ?? NSScreen.screens.first {
            return screen.visibleFrame.size
        }
        return PreviewLayout.defaultScreenSize
    }

    private func updatePreferredContentSize(videoWidth: CGFloat, videoHeight: CGFloat, source: String) {
        let screenSize = currentScreenVisibleSize()
        let newSize = PreviewLayout.preferredContentSize(
            videoWidth: videoWidth,
            videoHeight: videoHeight,
            screenSize: screenSize
        )
        if self.preferredContentSize != newSize {
            self.preferredContentSize = newSize
        }
        Self.logger.notice(
            "preferredContentSize=\(Int(newSize.width))x\(Int(newSize.height)) for video=\(Int(videoWidth))x\(Int(videoHeight)) screen=\(Int(screenSize.width))x\(Int(screenSize.height)) source=\(source, privacy: .public)"
        )
    }

    /// Applies a `ProxyStatus` snapshot. Returns `true` when terminal (`.fullReady`, `.stillReady`, `.paused`, `.failed`, `.cancelled`).
    private func applyProxyStatus(_ status: ProxyStatus) async -> Bool {
        state.encodingProgress = status.progress

        switch status.state {
        case .stillReady:
            if let stillPath = status.stillImagePath,
               let loadedStill = await loadStillPreview(path: stillPath, outsideDefaultSandbox: status.isOutsideDefaultSandboxCache) {
                updatePreferredContentSize(
                    videoWidth: loadedStill.pixelSize.width,
                    videoHeight: loadedStill.pixelSize.height,
                    source: "still-hd"
                )
                completedTerminalPreview = true
                state.isQuickStagePlaying = false
                state.activePlaybackSource = nil
                state.staticPreviewImage = loadedStill.image
                state.statusMessage = "Frame ready."
                state.isLoading = false
                return true
            }
            completedTerminalPreview = true
            state.isQuickStagePlaying = false
            state.isLoading = false
            state.statusMessage = "Failed to load cached frame."
            return true

        case .fullReady:
            if let path = status.fullProxyPath,
               let loadedVideo = await loadVideoPlaybackSource(path: path, outsideDefaultSandbox: status.isOutsideDefaultSandboxCache) {
                updatePreferredContentSize(
                    videoWidth: loadedVideo.displaySize.width,
                    videoHeight: loadedVideo.displaySize.height,
                    source: "proxy-full"
                )
                completedTerminalPreview = true
                state.isQuickStagePlaying = false
                state.shouldLoopVideo = status.shouldLoopPlayback
                state.activeProxyHasAudio = loadedVideo.hasAudio && !status.shouldLoopPlayback
                state.staticPreviewImage = nil
                state.activePlaybackSource = loadedVideo.source
                state.statusMessage = "Proxy ready."
                state.isLoading = false
                return true
            }
            completedTerminalPreview = true
            state.isQuickStagePlaying = false
            state.isLoading = false
            state.statusMessage = "Failed to load cached proxy."
            return true

        case .quickReady:
            if state.activePlaybackSource == nil,
               let quickPath = status.quickProxyPath,
               let loadedQuick = await loadVideoPlaybackSource(path: quickPath, outsideDefaultSandbox: status.isOutsideDefaultSandboxCache) {
                updatePreferredContentSize(
                    videoWidth: loadedQuick.displaySize.width,
                    videoHeight: loadedQuick.displaySize.height,
                    source: "proxy-quick"
                )
                state.shouldLoopVideo = false
                state.activeProxyHasAudio = loadedQuick.hasAudio
                state.activePlaybackSource = loadedQuick.source
                state.isQuickStagePlaying = true
                state.isLoading = false
                state.statusMessage = "Playing initial seconds…"
            }
            return false

        case .encoding, .idle:
            if state.activePlaybackSource == nil && state.staticPreviewImage == nil {
                let pct = Int((status.progress * 100).rounded())
                if status.previewMode == .onlyThumbnails {
                    state.statusMessage = "Decoding high-resolution frame…"
                } else {
                    state.statusMessage = pct > 0
                        ? "Generating H.264 proxy (\(pct)%)…"
                        : "Generating initial seconds…"
                }
            }
            return false

        case .paused:
            completedTerminalPreview = true
            state.isPausedNotice = true
            state.isLoading = false
            state.isQuickStagePlaying = false
            state.statusMessage = "Preview creation is paused in the menu bar."
            return true

        case .failed:
            completedTerminalPreview = true
            state.statusMessage = status.errorMessage ?? "Failed to generate preview."
            state.isLoading = false
            state.isQuickStagePlaying = false
            return true

        case .cancelled:
            completedTerminalPreview = true
            state.isLoading = false
            state.isQuickStagePlaying = false
            return true
        }
    }

    private func loadStillPreview(
        path: String,
        outsideDefaultSandbox: Bool
    ) async -> (image: NSImage, pixelSize: CGSize)? {
        let imageData: Data?
        if outsideDefaultSandbox {
            if let opened = try? await client.openCachedFile(path: path) {
                defer { try? opened.handle.close() }
                imageData = try? opened.handle.readToEnd()
            } else {
                imageData = nil
            }
        } else {
            imageData = try? Data(contentsOf: URL(fileURLWithPath: path))
        }

        guard let data = imageData, !data.isEmpty, let nsImage = NSImage(data: data) else {
            return nil
        }

        var pixelSize = nsImage.size
        if let src = CGImageSourceCreateWithData(data as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
           let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
           pw > 0, ph > 0 {
            pixelSize = CGSize(width: pw, height: ph)
        }
        return (nsImage, pixelSize)
    }

    private func loadVideoPlaybackSource(
        path: String,
        outsideDefaultSandbox: Bool
    ) async -> (source: PreviewPlaybackSource, displaySize: CGSize, hasAudio: Bool)? {
        if outsideDefaultSandbox {
            guard let opened = try? await client.openCachedFile(path: path) else {
                return nil
            }
            defer { try? opened.handle.close() }
            guard let ownedFD = try? OwnedFileDescriptor.duplicating(opened.handle.fileDescriptor) else {
                return nil
            }
            let (asset, loader) = FileHandleAssetResourceLoader.makePlayableAsset(
                ownedFD: ownedFD,
                fileSize: opened.byteLength
            )
            guard let trackInfo = await Self.playableTrackInfo(for: asset) else {
                return nil
            }
            return (
                source: .streamed(id: path, asset: asset, loader: loader),
                displaySize: trackInfo.displaySize,
                hasAudio: trackInfo.hasAudio
            )
        }

        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let asset = AVURLAsset(url: url)
        guard let trackInfo = await Self.playableTrackInfo(for: asset) else { return nil }
        return (
            source: .directURL(url),
            displaySize: trackInfo.displaySize,
            hasAudio: trackInfo.hasAudio
        )
    }

    private static func playableTrackInfo(for asset: AVURLAsset) async -> (displaySize: CGSize, hasAudio: Bool)? {
        do {
            let playable = try await asset.load(.isPlayable)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            guard playable, let videoTrack = tracks.first else { return nil }
            let natural = try await videoTrack.load(.naturalSize)
            let transform = try await videoTrack.load(.preferredTransform)
            let effective = PreviewLayout.effectiveTrackSize(naturalSize: natural, preferredTransform: transform)
            let size = (effective.width > 0 && effective.height > 0) ? effective : natural
            return (displaySize: size, hasAudio: !audioTracks.isEmpty)
        } catch {
            return nil
        }
    }
}
