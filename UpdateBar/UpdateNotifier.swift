import Foundation
@preconcurrency import UserNotifications

/// Notification permission and the "something new" alert. History is updated even
/// when alerts are off, so turning them back on does not repeat old updates.
@MainActor
enum UpdateNotifier {
    nonisolated static let singleUpdateCategory = "single-update"
    nonisolated static let updateActionID = "update"
    nonisolated static let bundleIdentifierKey = "bundleIdentifier"

    /// Refresh has no Dock icon, so alerts only; no badge.
    static func requestPermission() {
        guard !isRunningTests else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    /// Registers the "Update" button offered on a single in-place update.
    static func registerCategories() {
        guard !isRunningTests else { return }
        let update = UNNotificationAction(identifier: updateActionID, title: "Update", options: [])
        let category = UNNotificationCategory(identifier: singleUpdateCategory, actions: [update], intentIdentifiers: [])
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    static func clearDeliveredNotifications() {
        guard !isRunningTests else { return }
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    /// What hasn't been announced yet, recorded as announced. Updates about to install themselves are left out of
    /// both: they are reported when done, and if one fails the next check announces it.
    static func takeUnannounced(_ store: UpdateStore) -> (apps: [AppUpdate], tools: [ToolUpdate]) {
        let open = store.updatesAutomatically ? store.environment.openApps() : OpenApps()
        let rows = (store.readyRows + store.handoffRows).filter { row in
            // Being installed right now. The check after it announces the update if that fails.
            if store.runningActions.contains(row.id) { return false }
            return !store.updatesAutomatically || AutomaticUpdates.decision(for: row, open: open, store: store) != .install
        }
        let known = store.notifiedUpdateIDs
        let pending = Set(store.rows.map(\.update.id) + store.newReleaseTools.map(\.notificationID))
        // Keep the memory small: only IDs still pending matter.
        store.notifiedUpdateIDs = known
            .union(rows.map(\.update.id)).union(store.newReleaseTools.map(\.notificationID))
            .intersection(pending)
        store.defaults.set(Array(store.notifiedUpdateIDs), forKey: UpdateStore.Keys.notified)
        return (rows.filter { !known.contains($0.update.id) }, store.newReleaseTools.filter { !known.contains($0.notificationID) })
    }

    static func notifyAboutNewUpdates(_ store: UpdateStore) {
        let pendingIDs = Set(store.rows.map(\.update.id) + store.newReleaseTools.map(\.notificationID))
        let hadPriorNotifications = !store.notifiedUpdateIDs.isEmpty
        let (fresh, freshTools) = takeUnannounced(store)

        if pendingIDs.isEmpty, hadPriorNotifications, !isRunningTests {
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        }

        let freshCount = fresh.count + freshTools.count
        guard store.notificationsEnabled, freshCount > 0, !isRunningTests else { return }
        let content = UNMutableNotificationContent()
        if fresh.count == 1, freshTools.isEmpty, let row = fresh.first {
            content.title = row.isSecurityFix
                ? "\(row.app.name) \(row.update.version) mentions a security fix"
                : "\(row.app.name) \(row.update.version) is available"
            content.body = "You have \(row.app.displayVersion). Click to open Refresh."
            content.userInfo = [bundleIdentifierKey: row.app.bundleIdentifier]
            // Packages need Installer and other actions open another app, so only
            // in-place updates get a one-click button.
            if row.installsInPlace { content.categoryIdentifier = singleUpdateCategory }
        } else if fresh.isEmpty, freshTools.count == 1, let tool = freshTools.first {
            content.title = "\(tool.name) \(tool.latestVersion) is available"
            content.body = "You have \(tool.installedVersion). Click to open Refresh."
        } else {
            content.title = "\(freshCount) updates available"
            let names = fresh.map(\.app.name) + freshTools.map(\.name)
            content.body = names.prefix(4).joined(separator: ", ") + (names.count > 4 ? ", and more" : "")
        }
        deliver(content, identifier: "updates-\(Date().timeIntervalSince1970)")
    }

    /// One quiet line after updates nobody had to click. Failures stay on their rows.
    static func notifyAboutAutomaticInstalls(_ installed: [AppUpdate], store: UpdateStore) {
        guard store.notificationsEnabled, !installed.isEmpty, !isRunningTests else { return }
        let content = UNMutableNotificationContent()
        if installed.count == 1, let row = installed.first {
            content.title = "Updated \(row.app.name) to \(row.update.version)"
            content.body = "It was closed, so Refresh updated it for you."
        } else {
            content.title = "Updated \(installed.count) apps"
            content.body = installed.map(\.app.name).formatted(.list(type: .and))
        }
        deliver(content, identifier: "installed-\(Date().timeIntervalSince1970)")
    }

    private static func deliver(_ content: UNMutableNotificationContent, identifier: String) {
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        // Asking here, not at launch, means the first prompt arrives with an update
        // to show for it. Once decided, the request returns without a prompt.
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            try? await center.add(request)
        }
    }

    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}
