import SwiftUI
#if canImport(MacBRAWCore)
import MacBRAWCore
#endif

struct PreferencesView: View {
    @ObservedObject var model: PreferencesViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            statusHeaderBar

            TabView(selection: $model.selectedTab) {
                previewCreationTab
                    .tabItem {
                        Label("Preview Creation", systemImage: "film")
                    }
                    .tag(PreferencesTab.preview)

                cacheTab
                    .tabItem {
                        Label("Cache", systemImage: "externaldrive")
                    }
                    .tag(PreferencesTab.cache)

                serviceAndDiagnosticsTab
                    .tabItem {
                        Label("Service & Diagnostics", systemImage: "gearshape.2")
                    }
                    .tag(PreferencesTab.service)
            }
        }
        .padding(16)
        .frame(minWidth: 620, minHeight: 540)
    }

    private var statusHeaderBar: some View {
        HStack(spacing: 10) {
            Image(systemName: MenuBarStatusFormatter.symbolName(for: model.activityStatus))
                .font(.title3)
                .foregroundStyle(
                    model.isPreviewPaused
                        ? Color.orange
                        : (model.activityStatus.activeJobCount > 0 ? Color.accentColor : Color.secondary)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(MenuBarStatusFormatter.statusTitle(for: model.activityStatus))
                    .font(.subheadline.bold())
                if model.isPreviewPaused {
                    Text("New BRAW decoding is disabled to save CPU/GPU. Cached previews still open normally.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if model.activityStatus.activeJobCount > 0 {
                    Text("BRAWD is processing in the background.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Running quietly in the macOS menu bar (0% CPU while idle).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Toggle(
                "Enable Preview Creation",
                isOn: Binding(
                    get: { !model.isPreviewPaused },
                    set: { enabled in model.setPreviewPaused(!enabled) }
                )
            )
            .toggleStyle(.switch)
        }
        .padding(12)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Tab 1: Preview Creation

    private var previewCreationTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("Preview Creation") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(PreviewCreationMode.allCases, id: \.self) { mode in
                            previewModeOptionRow(mode)
                            if mode != PreviewCreationMode.allCases.last {
                                Divider()
                            }
                        }
                    }
                    .padding(8)
                }

                GroupBox("Video & Prewarm Options") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Max proxy resolution:")
                            Picker(
                                "",
                                selection: Binding(
                                    get: { model.proxyMaxWidth },
                                    set: { model.updateProxyMaxWidth($0) }
                                )
                            ) {
                                Text("960 px (Fastest)").tag(960)
                                Text("1280 px (Default)").tag(1280)
                                Text("1920 px (Full HD)").tag(1920)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: 360)
                        }
                        .disabled(!model.previewMode.supportsProxyResolution)

                        Toggle(
                            "Include stereo audio in video preview (AAC downmix up to 16→2 channels)",
                            isOn: Binding(
                                get: { model.includeAudio },
                                set: { model.updateIncludeAudio($0) }
                            )
                        )
                        .font(.callout)
                        .disabled(!model.previewMode.supportsAudio)

                        Toggle(
                            "Prewarm preview in background when Finder requests a thumbnail",
                            isOn: Binding(
                                get: { model.prewarmOnThumbnail },
                                set: { model.updatePrewarmPreference($0) }
                            )
                        )
                        .font(.callout)
                        .disabled(!model.previewMode.supportsPrewarm)
                    }
                    .padding(8)
                }
            }
            .padding(12)
        }
    }

    private func previewModeOptionRow(_ mode: PreviewCreationMode) -> some View {
        let isSelected = model.previewMode == mode
        return Button {
            model.updatePreviewMode(mode)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .font(.body)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 3) {
                    Text(mode.displayTitle)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(mode.displayDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 2: Cache

    private var cacheTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("Preview Cache Folder") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .center) {
                            Text(model.customCacheDirectoryPath == nil ? "Default Location" : "Custom Location")
                                .font(.caption.bold())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())

                            if model.usingFallbackCacheDirectory {
                                Text("Fallback Active — Custom folder unavailable")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.orange.opacity(0.2), in: Capsule())
                                    .foregroundStyle(.orange)
                            }
                            Spacer()
                        }

                        Text(model.activeCacheDirectoryPath)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))

                        if let configuredCustom = model.customCacheDirectoryPath,
                           model.usingFallbackCacheDirectory {
                            Text("Configured folder unavailable: \(configuredCustom)")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }

                        HStack {
                            Button("Choose Folder…") {
                                model.chooseCacheDirectory()
                            }
                            .buttonStyle(.borderedProminent)

                            Button("Reset to Default") {
                                model.resetCacheDirectoryToDefault()
                            }
                            .disabled(model.customCacheDirectoryPath == nil)

                            Button("Reveal in Finder") {
                                model.revealCacheDirectoryInFinder()
                            }
                        }
                    }
                    .padding(8)
                }

                GroupBox("Automatic & Manual Cleanup") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Auto Clean Cache:")
                            Picker(
                                "",
                                selection: Binding(
                                    get: { model.autoCleanDays },
                                    set: { model.updateAutoCleanDays($0) }
                                )
                            ) {
                                ForEach(model.availableAutoCleanOptions, id: \.self) { days in
                                    Text(CacheSettings.autoCleanDisplayLabel(forDays: days))
                                        .tag(days)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 200)
                            Spacer()
                        }

                        Text("Automatically deletes cached previews that have not been viewed within the selected retention window. Only files created by BRAW Preview are ever removed.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Divider()

                        HStack {
                            Text("Max cache size (GiB):")
                            TextField(
                                "GiB",
                                value: $model.cacheLimitGiB,
                                format: .number.precision(.fractionLength(0...2))
                            )
                            .frame(width: 80)
                            .textFieldStyle(.roundedBorder)
                            Stepper("", value: $model.cacheLimitGiB, in: 0.25...64, step: 0.5)
                                .labelsHidden()
                            Button("Apply") {
                                model.applyCacheLimit()
                            }
                            Spacer()
                        }

                        Divider()

                        HStack {
                            let formattedBytes = ByteCountFormatter.string(
                                fromByteCount: model.cacheStats.totalManagedBytes,
                                countStyle: .file
                            )
                            let noun = model.cacheStats.entryCount == 1 ? "item" : "items"
                            Text("Current usage: \(formattedBytes) (\(model.cacheStats.entryCount) cached \(noun))")
                                .font(.callout)

                            Spacer()

                            Button("Clean Cache") {
                                model.clearCache()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .disabled(model.cacheStats.entryCount == 0)
                        }

                        if let notice = model.cacheActionNotice {
                            Text(notice)
                                .font(.caption)
                                .foregroundStyle(model.cacheActionIsError ? Color.red : Color.secondary)
                        }
                    }
                    .padding(8)
                }
            }
            .padding(12)
        }
    }

    // MARK: - Tab 3: Service & Diagnostics

    private var serviceAndDiagnosticsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                serviceSection
                extensionsSection
                diagnosticsSection
            }
            .padding(12)
        }
    }

    private var serviceSection: some View {
        GroupBox("Decoding Background Service (BRAWD)") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("XPC / Mach LaunchAgent").font(.headline)
                        Text(model.brawdServiceStatus.label)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        if let program = model.brawdServiceStatus.configuredProgramPath {
                            Text(program)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer()
                    Text(model.brawdServiceStatus.state.displayLabel)
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            model.brawdServiceStatus.state.isHealthy
                                ? Color.green.opacity(0.18)
                                : Color.orange.opacity(0.18),
                            in: Capsule()
                        )
                        .foregroundStyle(model.brawdServiceStatus.state.isHealthy ? Color.green : Color.orange)
                }

                if case .outdatedBinary(_, let expectedPath) = model.brawdServiceStatus.state {
                    Text("The registered LaunchAgent points to another build. Click \"Install / Update Service\" to point to \(expectedPath).")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                HStack {
                    Button("Install / Update Service") {
                        model.installOrRepairService()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isManagingService)

                    Button("Remove Service") {
                        model.uninstallService()
                    }
                    .disabled(model.isManagingService || model.brawdServiceStatus.state == .notLoaded)

                    if model.isManagingService {
                        ProgressView()
                            .controlSize(.small)
                    }
                }

                if let notice = model.serviceActionNotice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(8)
        }
    }

    private var extensionsSection: some View {
        GroupBox("Quick Look Extensions") {
            VStack(alignment: .leading, spacing: 12) {
                extensionRow(title: "Preview (Finder Spacebar)", status: model.previewExtensionStatus)
                Divider()
                extensionRow(title: "Thumbnail (Finder Icons & Gallery)", status: model.thumbnailExtensionStatus)

                HStack {
                    Button("Open Extensions Settings") {
                        model.openExtensionSettings()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Refresh Status") {
                        model.refreshStatus()
                    }
                }
                .padding(.top, 4)
            }
            .padding(8)
        }
    }

    private func extensionRow(title: String, status: ExtensionStatus) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(status.bundleIdentifier)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                if let path = status.path {
                    Text(path)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer()
            Text(status.state.displayLabel)
                .font(.caption.bold())
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    status.state.isUsable ? Color.green.opacity(0.18) : Color.orange.opacity(0.18),
                    in: Capsule()
                )
                .foregroundStyle(status.state.isUsable ? Color.green : Color.orange)
        }
    }

    private var diagnosticsSection: some View {
        GroupBox("Diagnostics") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button("Test with BRAW File…") {
                        model.chooseAndTestFile()
                    }
                    .disabled(model.isTesting)

                    if model.isTesting {
                        ProgressView()
                            .controlSize(.small)
                    }
                }

                if let fileName = model.testedFileName {
                    Text("File: \(fileName)")
                        .font(.callout.bold())
                }

                if let notice = model.testNotice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let meta = model.testedMetadata {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                        GridRow {
                            Text("Dimensions:").foregroundStyle(.secondary)
                            Text("\(meta.width) × \(meta.height)")
                        }
                        GridRow {
                            Text("Frames / FPS:").foregroundStyle(.secondary)
                            Text("\(meta.frameCount) frames @ \(String(format: "%.3f", meta.frameRate)) fps (\(String(format: "%.2f", meta.durationSeconds)) s)")
                        }
                        GridRow {
                            Text("Audio:").foregroundStyle(.secondary)
                            Text("\(meta.audioChannels) channels")
                        }
                        GridRow {
                            Text("Decoder:").foregroundStyle(.secondary)
                            Text(meta.isSynthetic ? "FakeDecoder (synthetic)" : "Blackmagic RAW SDK")
                        }
                    }
                    .font(.callout)
                }

                if let image = model.testedThumbnail {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 160)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(8)
        }
    }
}
