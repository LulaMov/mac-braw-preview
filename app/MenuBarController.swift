import AppKit
import Combine
import SwiftUI
#if canImport(MacBRAWCore)
import MacBRAWCore
#endif

@MainActor
final class MenuBarController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let viewModel = PreferencesViewModel()
    private var statusItem: NSStatusItem?
    private let statusMenu = NSMenu()
    private var preferencesWindow: NSWindow?

    // Menu items updated dynamically
    private let statusHeaderItem = NSMenuItem(title: "Status: Idle", action: nil, keyEquivalent: "")
    private let enablePreviewsItem = NSMenuItem(title: "Enable Preview Creation", action: nil, keyEquivalent: "")
    private let modeMenuRootItem = NSMenuItem(title: "Preview Creation", action: nil, keyEquivalent: "")
    private let modeSubmenu = NSMenu(title: "Preview Creation")
    private var modeItems: [PreviewCreationMode: NSMenuItem] = [:]
    private let cacheSummaryItem = NSMenuItem(title: "Cache: 0 KB (0 items)", action: nil, keyEquivalent: "")
    private let cleanCacheItem = NSMenuItem(title: "Clean Cache", action: nil, keyEquivalent: "")

    private var cancellables: Set<AnyCancellable> = []
    private var distributedObserver: NSObjectProtocol?
    private var activePollingTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = notification
        NSApp.setActivationPolicy(.accessory)
        setupStatusBarItem()
        bindViewModel()
        subscribeToActivityNotifications()

        Task { @MainActor in
            await viewModel.refreshCacheAndActivity()
            armPollingOnlyWhileActive()

            let serviceStatus = BRAWDServiceManager.queryStatus(forAppBundle: Bundle.main.bundleURL)
            if serviceStatus.state == .notLoaded {
                viewModel.selectedTab = .service
                showPreferencesWindow()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        _ = sender
        _ = flag
        showPreferencesWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        _ = notification
        activePollingTask?.cancel()
        if let distributedObserver {
            DistributedNotificationCenter.default().removeObserver(distributedObserver)
            self.distributedObserver = nil
        }
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        _ = menu
        Task { @MainActor in
            await viewModel.refreshCacheAndActivity()
            armPollingOnlyWhileActive()
        }
    }

    // MARK: - Setup & Bindings

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusMenu.autoenablesItems = false
        statusMenu.delegate = self

        statusHeaderItem.isEnabled = false
        statusMenu.addItem(statusHeaderItem)

        enablePreviewsItem.target = self
        enablePreviewsItem.action = #selector(handleTogglePreviewCreation)
        statusMenu.addItem(enablePreviewsItem)

        statusMenu.addItem(.separator())

        for mode in PreviewCreationMode.allCases {
            let mItem = NSMenuItem(title: mode.displayTitle, action: #selector(handleSelectPreviewMode(_:)), keyEquivalent: "")
            mItem.target = self
            mItem.representedObject = mode.rawValue
            modeSubmenu.addItem(mItem)
            modeItems[mode] = mItem
        }
        modeMenuRootItem.submenu = modeSubmenu
        statusMenu.addItem(modeMenuRootItem)

        statusMenu.addItem(.separator())

        cacheSummaryItem.isEnabled = false
        statusMenu.addItem(cacheSummaryItem)

        cleanCacheItem.target = self
        cleanCacheItem.action = #selector(handleCleanCache)
        statusMenu.addItem(cleanCacheItem)

        statusMenu.addItem(.separator())

        let prefsItem = NSMenuItem(title: "Preferences…", action: #selector(handleOpenPreferences), keyEquivalent: ",")
        prefsItem.target = self
        statusMenu.addItem(prefsItem)

        let quitItem = NSMenuItem(title: "Quit BRAW Preview", action: #selector(handleQuitApp), keyEquivalent: "q")
        quitItem.target = self
        statusMenu.addItem(quitItem)

        item.menu = statusMenu
        self.statusItem = item
        refreshMenuAndStatusButton()
    }

    private func bindViewModel() {
        Publishers.CombineLatest4(
            viewModel.$activityStatus,
            viewModel.$isPreviewPaused,
            viewModel.$previewMode,
            viewModel.$cacheStats
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _, _ in
            self?.refreshMenuAndStatusButton()
        }
        .store(in: &cancellables)
    }

    private func subscribeToActivityNotifications() {
        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(BRAWDConstants.activityNotificationName),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.viewModel.refreshCacheAndActivity()
                self.armPollingOnlyWhileActive()
            }
        }
    }

    /// Polls progress every 250 ms strictly while `BRAWD` has active background jobs; exits immediately when idle (0% idle CPU).
    private func armPollingOnlyWhileActive() {
        guard viewModel.activityStatus.activeJobCount > 0 && !viewModel.isPreviewPaused else {
            activePollingTask?.cancel()
            activePollingTask = nil
            return
        }
        guard activePollingTask == nil else { return }

        activePollingTask = Task { @MainActor [weak self] in
            defer { self?.activePollingTask = nil }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                guard let snap = try? await self.viewModel.client.activityStatus(timeout: 2) else {
                    return
                }
                self.viewModel.applyActivitySnapshot(snap)
                if snap.activeJobCount == 0 || snap.isPaused {
                    _ = await self.viewModel.refreshCacheAndActivity()
                    return
                }
            }
        }
    }

    private func refreshMenuAndStatusButton() {
        let snap = viewModel.activityStatus
        statusHeaderItem.title = MenuBarStatusFormatter.statusTitle(for: snap)
        enablePreviewsItem.state = viewModel.isPreviewPaused ? .off : .on

        for (mode, mItem) in modeItems {
            mItem.state = (mode == viewModel.previewMode) ? .on : .off
        }
        modeMenuRootItem.title = "Preview Creation: \(viewModel.previewMode.displayTitle)"

        let overview = viewModel.cacheOverviewSnapshot
        cacheSummaryItem.title = MenuBarStatusFormatter.cacheSummaryTitle(for: overview)
        cleanCacheItem.isEnabled = overview.entryCount > 0

        if let button = statusItem?.button {
            let symbolName = MenuBarStatusFormatter.symbolName(for: snap)
            let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "BRAW Preview")
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeading
            if let badge = MenuBarStatusFormatter.statusItemBadgeText(for: snap) {
                button.title = " \(badge)"
            } else {
                button.title = ""
            }
            button.toolTip = MenuBarStatusFormatter.statusTitle(for: snap)
        }
    }

    // MARK: - Menu Actions

    @objc private func handleTogglePreviewCreation() {
        viewModel.togglePreviewPaused()
    }

    @objc private func handleSelectPreviewMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = PreviewCreationMode(rawValue: raw) else {
            return
        }
        viewModel.updatePreviewMode(mode)
    }

    @objc private func handleCleanCache() {
        viewModel.clearCache()
    }

    @objc private func handleOpenPreferences() {
        showPreferencesWindow()
    }

    @objc private func handleQuitApp() {
        NSApp.terminate(nil)
    }

    func showPreferencesWindow() {
        if let existing = preferencesWindow {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            viewModel.refreshStatus()
            return
        }

        let contentView = PreferencesView(model: viewModel)
        let hostingController = NSHostingController(rootView: contentView)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "BRAW Preview Preferences"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 640, height: 560))
        window.minSize = NSSize(width: 620, height: 540)
        window.isReleasedWhenClosed = false
        window.center()

        self.preferencesWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        viewModel.refreshStatus()
    }
}
