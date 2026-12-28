import AppKit
import SwiftUI
import UserNotifications

@main
struct UpdateBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            RefreshSettingsView(store: appDelegate.store, launchAtLogin: appDelegate.launchAtLogin)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Opens the SwiftUI Settings scene. The popover's view hands over its
    /// `openSettings` environment action, so the status item menu uses the same route.
    static var openSettings: (@MainActor () -> Void)?

    let store = UpdateStore()
    let launchAtLogin = LaunchAtLoginController()
    /// Tweaks' opt-in "show Refresh only when updates are available" rule.
    let menuBarRule = MenuBarRule(key: "menuBarRefresh")
    private let popover = NSPopover()
    private var statusItem: NSStatusItem?
    private var outsideClickMonitor: Any?
    private var folderWatcher: AppFolderWatcher?
    private let network = NetworkWatcher()

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        if let index = CommandLine.arguments.firstIndex(of: "--install"),
           CommandLine.arguments.indices.contains(index + 1) {
            let bundleIdentifier = CommandLine.arguments[index + 1]
            Task { await installAndExit(bundleIdentifier) }
            return
        }
        if CommandLine.arguments.contains("--report") {
            Task { await printReportAndExit() }
            return
        }
        UNUserNotificationCenter.current().delegate = self
        UpdateNotifier.registerCategories()
        configurePopover()
        configureStatusItem()
        observeStore()
        observeMenuBarRule()
        store.downloads = .shared
        store.environment.conditions = { [network] in
            .init(isLowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, isCostlyNetwork: network.isCostly)
        }
        store.start(archive: .standard())
        startWatching()
        SelfUpdate.busyReason = { [weak self] in
            self?.store.runningActions.isEmpty == false ? "Wait for app and tool updates to finish before updating Refresh." : nil
        }
        SelfUpdate.checkOnLaunch()
    }

    /// The two things that make a finished check out of date: apps changing on disk, and the network coming back.
    private func startWatching() {
        let watcher = AppFolderWatcher { [weak self] in
            Task { await self?.store.reconcile() }
        }
        watcher.start(folders: AppScanner.defaultRoots + HomebrewPlatform.folders("Cellar"))
        folderWatcher = watcher
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(systemWillPowerOff), name: NSWorkspace.willPowerOffNotification, object: nil
        )
        network.onReturn = { [weak self] in
            Task {
                // Wi-Fi reports a path before DNS works.
                try? await Task.sleep(for: .seconds(5))
                self?.store.networkReturned()
            }
        }
        network.start()
    }

    @objc private func systemWillPowerOff() { store.systemWillQuit() }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.font = NSFont.menuBarFont(ofSize: 0)
        statusItem = item
        updateStatusItem()
    }

    /// Installed only while the menu is open. A permanent global monitor wakes
    /// the process on every click, including while the menu is closed.
    private func installOutsideClickMonitor() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.popover.isShown else { return }
                self.popover.performClose(nil)
            }
        }
    }

    private func removeOutsideClickMonitor() {
        guard let outsideClickMonitor else { return }
        NSEvent.removeMonitor(outsideClickMonitor)
        self.outsideClickMonitor = nil
    }

    @objc private func popoverDidClose(_ notification: Notification) {
        removeOutsideClickMonitor()
        menuBarRule.revealed = false
        updateStatusItemVisibility()
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        let host = NSHostingController(rootView: UpdateBarView(store: store))
        // The popover follows the view's height: short when there's little to show.
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(popoverDidClose(_:)),
            name: NSPopover.didCloseNotification,
            object: popover
        )
    }

    private func observeStore() {
        withObservationTracking {
            // statusSummary returns early during installs, so read the count and
            // activity directly as well.
            _ = store.statusSummary
            _ = store.pendingCount
            _ = store.actionableCount
            _ = store.runningActions
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.updateStatusItem()
                self.observeStore()
            }
        }
    }

    private func observeMenuBarRule() {
        withObservationTracking {
            _ = menuBarRule.isConditional
            _ = menuBarRule.revealed
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.updateStatusItemVisibility()
                self.observeMenuBarRule()
            }
        }
    }

    /// With Tweaks' rule on, the item shows only while Refresh can install an update itself;
    /// "Open"-only rows for self-updating apps don't count. It stays while
    /// the popover is open or an install runs, since both anchor to or report through it.
    /// `isVisible` persists across launches, so the state is set explicitly every time.
    private func updateStatusItemVisibility() {
        guard let statusItem else { return }
        let hasWork = Self.statusItemHasWork(pendingCount: store.actionableCount, installing: !store.runningActions.isEmpty, popoverShown: popover.isShown)
        let visible = menuBarRule.shouldShow(hasWork: hasWork)
        if statusItem.isVisible != visible { statusItem.isVisible = visible }
    }

    nonisolated static func statusItemHasWork(pendingCount: Int, installing: Bool, popoverShown: Bool) -> Bool {
        pendingCount > 0 || installing || popoverShown
    }

    /// Opening Refresh again (Finder, Spotlight) while the rule hides the item shows it
    /// with the popover. Otherwise keeps the original behavior.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard statusItem?.isVisible == false else { return true }
        showPopover()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !SelfUpdate.isPreparing else {
            store.banner = UpdateStore.Banner(text: "Refresh is preparing an update. Wait for it to finish before quitting.", isWarning: true)
            if !popover.isShown { togglePopover(nil) }
            return .terminateCancel
        }
        if SelfUpdate.isSystemQuit(), let reply = store.yieldToSystemQuit(finished: { sender.reply(toApplicationShouldTerminate: true) }) {
            return reply
        }
        guard store.runningActions.isEmpty else {
            store.banner = UpdateStore.Banner(text: "An update is still running. Wait for it to finish before quitting.", isWarning: true)
            if !popover.isShown { togglePopover(nil) }
            return .terminateCancel
        }
        if !SelfUpdate.isSystemQuit(), UserDefaults.standard.bool(forKey: SelfUpdate.installOnQuitKey),
           SelfUpdate.updater.prepareForApprovedQuit(completion: { ready in
               sender.reply(toApplicationShouldTerminate: ready)
           }) {
            return .terminateLater
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
        }
    }

    private func updateStatusItem() {
        updateStatusItemVisibility()
        guard let button = statusItem?.button else { return }
        let count = store.pendingCount
        let summary = "Refresh: \(store.statusSummary)"
        let symbol = if !store.runningActions.isEmpty {
            "arrow.triangle.2.circlepath"
        } else {
            count == 0 ? "arrow.down.app" : "arrow.down.app.fill"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: summary)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .medium))
        image?.isTemplate = true
        button.image = image
        button.title = count == 0 ? "" : "\(count)"
        button.imagePosition = count == 0 ? .imageOnly : .imageLeading
        button.toolTip = summary
        button.setAccessibilityLabel(summary)
    }

    /// `UpdateBar --report` runs one check, prints what it found and exits; handy for
    /// debugging a wrong result without opening the menu.
    private func printReportAndExit() async {
        await store.checkNow(notify: false)
        var lines = ["\(store.appCount) apps, \(store.pendingCount) updates"]
        for row in store.rows {
            let others = row.alsoReportedBy.isEmpty ? "" : " (also \(row.alsoReportedBy.map(\.label).joined(separator: ", ")))"
            lines.append("UPDATE  \(row.app.name)  \(row.app.displayVersion) -> \(row.update.version)  [\(row.update.source.label)]\(others)")
        }
        for tool in store.tools {
            let kind = tool.requested ? "TOOL" : "DEP "
            lines.append("\(kind)    \(tool.name)  \(tool.installedVersion) -> \(tool.latestVersion)\(tool.isRebuild ? "  (rebuild)" : "")")
        }
        if !store.betaCapableApps.isEmpty {
            lines.append("BETAS   " + store.betaCapableApps.map(\.name).joined(separator: ", "))
        }
        for failure in store.failures {
            lines.append("FAILED  \(failure.subject) [\(failure.source.label)]: \(failure.message)")
        }
        print(lines.joined(separator: "\n"))
        exit(0)
    }

    /// `UpdateBar --install <bundle ID>` checks, installs that app's pending update the
    /// way the Update button would (using its supported installer), prints the outcome and exits.
    private func installAndExit(_ bundleIdentifier: String) async {
        await store.checkNow(notify: false)
        guard let row = store.rows.first(where: { $0.app.bundleIdentifier == bundleIdentifier }) else {
            print("No pending update for \(bundleIdentifier)")
            exit(1)
        }
        let outcome: String
        switch row.update.action {
        case .sparkleInstall:
            switch await SparkleInstaller.install(row.app, options: InstallOptions(channels: store.betaChannels(for: row.id)), progress: { print("  \($0)") }) {
            case .installed: outcome = "INSTALLED \(row.app.name) \(row.update.version)"
            case let .failure(message): outcome = "FAILED \(message)"
            }
        case let .brewUpgrade(token):
            switch await BrewAppInstaller.install(row.app, token: token, progress: { print("  \($0)") }) {
            case nil: outcome = "INSTALLED \(row.app.name) \(row.update.version)"
            case let message?: outcome = "FAILED \(message)"
            }
        case let .dmgInstall(url), let .archiveInstall(url):
            let team: String? = if case .dmgInstall = row.update.action { DMGInstaller.ownTeamID } else { nil }
            switch await DMGInstaller.install(row.app, from: url, expectedTeamID: team, progress: { print("  \($0)") }) {
            case .installed: outcome = "INSTALLED \(row.app.name) \(row.update.version)"
            case let .failure(message): outcome = "FAILED \(message)"
            }
        case let .pkgInstall(url):
            switch await PKGInstaller.install(row.app, from: url, progress: { print("  \($0)") }) {
            case .opened: outcome = "OPENED \(row.app.name) in Installer; finish there, then check again"
            case let .failure(message): outcome = "FAILED \(message)"
            }
        default:
            outcome = "\(row.app.name) doesn't install in place"
        }
        print(outcome)
        exit(outcome.hasPrefix("INSTALLED") || outcome.hasPrefix("OPENED") ? 0 : 1)
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showStatusMenu()
        } else {
            togglePopover(sender)
        }
    }

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        // The popover anchors to the status button, so a hidden item is revealed first and
        // the popover opens once the menu bar has placed it.
        if statusItem?.isVisible == false {
            menuBarRule.revealed = true
            updateStatusItemVisibility()
            Task { @MainActor in
                for _ in 0..<25 where statusItem?.button?.window == nil {
                    try? await Task.sleep(for: .milliseconds(20))
                }
                guard statusItem?.button?.window != nil else {
                    menuBarRule.revealed = false
                    updateStatusItemVisibility()
                    return
                }
                showPopover()
            }
            return
        }
        guard let button = statusItem?.button, button.window != nil, !popover.isShown else { return }
        store.runningAppsChanged()
        store.checkIfStale()
        Task { await store.reconcile() }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // An agent app has to activate before the popover can take ⌘R, ⌘, and ⌘Q.
        NSApp.activate()
        popover.contentViewController?.view.window?.makeKey()
        installOutsideClickMonitor()
    }

    /// Right-click (or Control-click): the common actions without opening the popover.
    private func showStatusMenu() {
        guard let button = statusItem?.button else { return }
        if popover.isShown { popover.performClose(nil) }
        let menu = NSMenu()
        // Items have targets, so NSMenu would otherwise re-enable the disabled ones.
        menu.autoenablesItems = false
        let check = NSMenuItem(title: store.isChecking ? "Checking…" : "Check Now", action: #selector(menuCheckNow), keyEquivalent: "")
        check.isEnabled = !store.isChecking
        menu.addItem(check)
        store.runningAppsChanged()
        let closed = store.closedAppCount
        if closed > 0 {
            let item = NSMenuItem(title: "Update Closed Apps (\(closed))", action: #selector(menuUpdateClosed), keyEquivalent: "")
            item.isEnabled = store.canInstallUpdates
            menu.addItem(item)
        }
        if store.inPlaceUpdateCount > 1 {
            let all = NSMenuItem(title: "Update All (\(store.inPlaceUpdateCount))", action: #selector(menuUpdateAll), keyEquivalent: "")
            all.isEnabled = store.canInstallUpdates
            menu.addItem(all)
        }
        if store.automaticPauseUntil != nil {
            menu.addItem(NSMenuItem(title: "Resume Automatic Updates", action: #selector(menuResume), keyEquivalent: ""))
        } else if store.updatesAutomatically || !store.updatesOnQuit.isEmpty {
            let item = NSMenuItem(title: "Pause Automatic Updates", action: nil, keyEquivalent: "")
            let choices = NSMenu()
            for choice in AutomaticPause.allCases {
                let entry = NSMenuItem(title: choice.title, action: #selector(menuPause(_:)), keyEquivalent: "")
                entry.target = self
                entry.tag = choice.rawValue
                choices.addItem(entry)
            }
            item.submenu = choices
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(menuOpenSettings), keyEquivalent: ","))
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Refresh", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
    }

    @objc private func menuCheckNow() {
        store.checkNowByHand()
    }

    @objc private func menuUpdateAll() {
        store.updateAllInPlace()
    }

    @objc private func menuUpdateClosed() {
        store.updateClosedApps()
    }

    @objc private func menuPause(_ sender: NSMenuItem) {
        guard let choice = AutomaticPause(rawValue: sender.tag) else { return }
        store.pauseAutomaticUpdates(until: choice.deadline())
    }

    @objc private func menuResume() {
        store.resumeAutomaticUpdates()
    }

    @objc private func menuOpenSettings() {
        if let open = Self.openSettings {
            open()
            NSApp.activate()
            return
        }
        // The popover's view hasn't appeared yet, so it hasn't handed over the
        // Settings action. Show it once, wait (briefly) for the handover, then
        // close it and open Settings.
        showPopover()
        Task { @MainActor in
            for _ in 0..<50 where Self.openSettings == nil {
                try? await Task.sleep(for: .milliseconds(20))
            }
            popover.performClose(nil)
            Self.openSettings?()
            NSApp.activate()
        }
    }

    // MARK: - Notifications

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let action = response.actionIdentifier
        let bundleIdentifier = response.notification.request.content.userInfo[UpdateNotifier.bundleIdentifierKey] as? String
        await MainActor.run {
            if action == UpdateNotifier.updateActionID,
               let bundleIdentifier,
               let row = store.rows.first(where: { $0.app.bundleIdentifier == bundleIdentifier }),
               row.installsInPlace {
                store.perform(row)
            }
            showPopover()
        }
    }
}
