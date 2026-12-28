import AppKit
import Foundation

/// In-place app updates and the actions that open another app instead.
@MainActor
enum AppUpdateActions {
    static func perform(_ row: AppUpdate, store: UpdateStore) {
        let id = row.id
        guard !row.requiresInstallerReservation || store.canInstallUpdates else { return }
        guard !store.openedPackages.contains(id) else { return }
        store.setProgress(nil, for: id)
        switch row.update.action {
        case .brewUpgrade, .sparkleInstall, .dmgInstall, .archiveInstall, .pkgInstall:
            install([row], on: store)
        case .openAppStore:
            NSWorkspace.shared.open(URL(string: "macappstore://apps.apple.com/updates")!)
        case .launchApp:
            if row.app.bundleIdentifier == Bundle.main.bundleIdentifier {
                SelfUpdate.checkNow()
                return
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            // Its own updater takes over; look again once the user quits it.
            store.handoffWatch.insert(row.app.bundleIdentifier)
            let completion: @Sendable (NSRunningApplication?, (any Error)?) -> Void = { [weak store] _, error in
                guard let error else { return }
                let message = error.localizedDescription
                Task { @MainActor in store?.setFailure(message, for: id) }
            }
            if let aboutPage = updatePage(for: row.app.bundleIdentifier) {
                // Browsers check for and apply updates when their About page opens.
                NSWorkspace.shared.open(
                    [aboutPage], withApplicationAt: row.app.url, configuration: configuration, completionHandler: completion
                )
            } else {
                NSWorkspace.shared.openApplication(
                    at: row.app.url, configuration: configuration, completionHandler: completion
                )
            }
        case let .openURL(url):
            NSWorkspace.shared.open(url)
        }
    }

    /// The page that makes a self-updating browser fetch its update right away.
    nonisolated static func updatePage(for bundleIdentifier: String) -> URL? {
        let pages = [
            "com.google.Chrome": "chrome://settings/help",
            "com.google.Chrome.beta": "chrome://settings/help",
            "com.google.Chrome.dev": "chrome://settings/help",
            "com.google.Chrome.canary": "chrome://settings/help",
            "com.microsoft.edgemac": "edge://settings/help",
            "com.brave.Browser": "brave://settings/help",
            "com.vivaldi.Vivaldi": "vivaldi://about",
        ]
        return pages[bundleIdentifier].flatMap(URL.init(string:))
    }

    static func updateAllInPlace(_ store: UpdateStore) {
        install(store.readyRows, on: store)
    }

    /// Runs every update that installs in place (Homebrew, Sparkle and signed DMGs), one at a time
    /// so brew doesn't lock against itself and installers don't compete.
    ///
    /// Installs may start while a check runs: the check leaves reserved rows alone, and the pass requested at the
    /// end replaces whatever it read mid-install. A one-time closed-app batch uses the same installer
    /// restrictions as a scheduled update, without scheduling retries or changing preferences.
    static func install(_ targets: [AppUpdate], on store: UpdateStore, mode: InstallMode = .manual) {
        guard store.canInstallUpdates, !targets.isEmpty else { return }
        let unattended = mode == .automatic || mode == .onQuit
        let closedOnly = mode != .manual
        // Reserve the entire batch before yielding: buttons and queued tasks cannot
        // start a second installer or a competing Homebrew formula upgrade.
        let ids = targets.map(\.id)
        store.runningActions.formUnion(ids)
        store.isUnattended = unattended
        for row in targets { store.setProgress(nil, for: row.id) }
        store.appBatch = UpdateStore.BatchProgress(done: 0, total: targets.count)
        store.banner = nil
        // Keep the Mac from idling to sleep halfway through replacing an app.
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Installing updates")
        let archives = targets.compactMap(\.archiveURL)
        for row in targets {
            guard let url = row.archiveURL else { continue }
            store.downloads?.prefetch(url) { fraction in
                store.setProgress(fraction < 1 ? "Downloading… \(Int(fraction * 100))%" : "Downloaded", for: row.id)
            }
        }
        Task {
            var failed: [String] = []
            var updated: [InstalledApp] = []
            /// Nothing to report: opened first, replaced by another version, already done, or stopped.
            var quiet: Set<String> = []
            var alreadyDone: [InstalledApp] = []
            for (index, target) in targets.enumerated() {
                if store.stopUnattended != nil
                    || (unattended && !AutomaticUpdates.shouldInstall(target, in: store, open: store.environment.openApps()))
                    || (mode == .closedApps && AutomaticUpdates.decision(
                        for: target, open: store.environment.openApps(), store: store
                    ) != .install) {
                    quiet.insert(target.id)
                    store.setProgress(nil, for: target.id)
                    continue
                }
                // The list can be older than the disk: apps update themselves, and this one may have waited its turn.
                var row = target
                if let now = AppScanner.readApp(at: row.app.url), now.bundleIdentifier == row.id, !now.hasSameVersion(as: row.app) {
                    if row.update.isInstalled(in: now) {
                        quiet.insert(row.id)
                        alreadyDone.append(now)
                        store.clearQuitMark(row.id)
                        store.setProgress(nil, for: row.id)
                        store.downloads?.discard([row.archiveURL].compactMap { $0 })
                        continue
                    }
                    row.app = now
                }
                store.appBatch?.done = index
                store.activeAppID = row.id
                store.setProgress("Starting update…", for: row.id)
                let requestedOnQuit = unattended && store.isMarkedForQuit(row)
                let historyMode: InstallMode = requestedOnQuit ? .onQuit : mode
                if unattended { store.recordAutomaticAttempt(row) }
                let options = InstallOptions(
                    channels: store.betaChannels(for: row.id), mayQuitApp: !closedOnly,
                    approvedUpdate: closedOnly ? row.update : nil,
                    isMajorApproved: requestedOnQuit && store.updatesOnQuit[row.id] == row.update.version,
                    willReplace: { store.isReplacing = true }
                )
                let message = await store.installApp(row, options) { status in
                    guard store.activeAppID == row.id else { return }
                    store.setProgress(status, for: row.id)
                }
                store.activeAppID = nil
                store.isReplacing = false
                // An install that stopped early leaves its download behind, and its progress would replace the error.
                store.downloads?.discard([row.archiveURL].compactMap { $0 })
                if closedOnly, message == InstallOptions.appInUse {
                    // The mark, if there is one, stays for the next quit.
                    store.setProgress(nil, for: row.id)
                    if unattended { store.forgetAutomaticAttempt(row.id) }
                    quiet.insert(row.id)
                    continue
                }
                if closedOnly, message == InstallOptions.versionChanged {
                    // The attempt stays on record. If the check and the installer keep disagreeing, the mark goes too.
                    store.setProgress(nil, for: row.id)
                    if requestedOnQuit, let attempt = store.automaticAttempts[row.id], attempt.count > 1 {
                        store.clearQuitMark(row.id)
                    }
                    quiet.insert(row.id)
                    continue
                }
                store.clearQuitMark(row.id)
                let installed = message == nil && row.installsInPlace ? store.readInstalledApp(row) : nil
                if let message = message ?? InstallVerification.failure(for: row, installed: installed, unattended: closedOnly) {
                    store.setFailure(message, for: row.id)
                    store.recordInstall(row, mode: historyMode, failure: message)
                    failed.append(row.app.name)
                } else if case .pkgInstall = row.update.action {
                    // The installer window is the next step; leave its notice on the row
                    // and look again once Installer quits.
                    store.setProgress(PKGInstaller.openedNotice, for: row.id)
                    store.openedPackages.insert(row.id)
                    store.handoffWatch.insert(UpdateStore.installerBundleID)
                } else if let installed {
                    store.setProgress(nil, for: row.id)
                    store.recordInstall(row, mode: historyMode, installedVersion: installed.displayVersion,
                                        installedBuild: installed.buildVersion)
                    updated.append(installed)
                }
                // Keep the batch reserved until every installer has finished.
            }
            let total = targets.count - quiet.count
            if total == 0 {
                if mode == .closedApps {
                    store.showBanner("No closed apps were updated. Checking again…", isWarning: false, isNotice: true)
                } else if !unattended {
                    store.showBanner("Already up to date", isWarning: false)
                }
            } else if failed.isEmpty {
                let packages = targets.filter { !$0.installsInPlace }.count
                let text = packages > 0
                    ? PKGInstaller.openedNotice
                    : "Updated \(total) app\(total == 1 ? "" : "s")"
                // A package isn't installed yet: show it as a notice, not a success.
                store.showBanner(text, isWarning: false, isNotice: packages > 0)
                if !unattended { UpdateNotifier.clearDeliveredNotifications() }
            } else {
                let names = failed.joined(separator: ", ")
                let text = total == failed.count
                    ? "Couldn't update \(names)"
                    : "Updated \(total - failed.count) of \(total). \(names) still \(failed.count == 1 ? "needs" : "need") an update"
                store.showBanner(text, isWarning: true)
            }
            if unattended { UpdateNotifier.notifyAboutAutomaticInstalls(updated, store: store) }
            store.activeAppID = nil
            store.appBatch = nil
            // Everything this batch holds goes with the reservation: another batch can start during the check below.
            store.downloads?.discard(archives)
            store.isUnattended = false
            store.isReplacing = false
            let stopped = store.stopUnattended
            store.stopUnattended = nil
            store.runningActions.subtract(ids)
            ProcessInfo.processInfo.endActivity(activity)
            // Take finished rows off the list now; the full check that follows confirms it.
            UpdateCheckCycle.settle(updated + alreadyDone, in: store)
            // The Mac is waiting to shut down; the next launch checks.
            if let stopped { return stopped() }
            await store.checkNow(refreshAfterCurrent: true)
        }
    }

    static func installUpdate(
        _ row: AppUpdate, options: InstallOptions, progress: @escaping @MainActor (String) -> Void
    ) async -> String? {
        switch row.update.action {
        case let .brewUpgrade(token):
            return await BrewAppInstaller.install(row.app, token: token, options: options, progress: progress)
        case .sparkleInstall:
            if case let .failure(message) = await SparkleInstaller.install(row.app, options: options, progress: progress) {
                return message
            }
        case let .dmgInstall(url):
            if case let .failure(message) = await DMGInstaller.install(row.app, from: url, expectedTeamID: DMGInstaller.ownTeamID, options: options, progress: progress) {
                return message
            }
        case let .archiveInstall(url):
            if case let .failure(message) = await DMGInstaller.install(row.app, from: url, options: options, progress: progress) {
                return message
            }
        case let .pkgInstall(url):
            switch await PKGInstaller.install(row.app, from: url, progress: progress) {
            case .opened: break
            case let .failure(message): return message
            }
        default: break
        }
        return nil
    }
}

extension AppUpdate {
    /// The file Refresh downloads itself. Homebrew and Sparkle do their own downloading.
    var archiveURL: URL? {
        switch update.action {
        case let .dmgInstall(url), let .archiveInstall(url), let .pkgInstall(url): url
        default: nil
        }
    }

    /// Package preparation also reserves the installer, but requires a manual finish.
    var requiresInstallerReservation: Bool {
        if case .pkgInstall = update.action { return true }
        return installsInPlace
    }

    /// Whether installing quits the app and opens it again afterwards, when it's running.
    var quitsRunningApp: Bool {
        switch update.action {
        case .brewUpgrade, .sparkleInstall, .dmgInstall, .archiveInstall: true
        default: false
        }
    }

    /// Whether UpdateBar can finish this update without a separate installer window.
    var installsInPlace: Bool {
        switch update.action {
        case .brewUpgrade, .sparkleInstall, .dmgInstall, .archiveInstall: true
        case .openAppStore, .launchApp, .openURL, .pkgInstall: false
        }
    }
}
