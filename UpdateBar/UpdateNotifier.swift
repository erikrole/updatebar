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

    static func notifyAboutNewUpdates(_ store: UpdateStore) {
        let pending: [(id: String, name: String)] = store.rows.map { ($0.update.id, $0.app.name) }
            + store.newReleaseTools.map { ($0.notificationID, $0.name) }
        let freshTools = store.newReleaseTools.filter { !store.notifiedUpdateIDs.contains($0.notificationID) }
        let fresh = store.rows.filter { !store.notifiedUpdateIDs.contains($0.update.id) }
        let pendingIDs = Set(pending.map(\.id))
        let hadPriorNotifications = !store.notifiedUpdateIDs.isEmpty
        store.notifiedUpdateIDs.formUnion(pendingIDs)
        // Keep the memory small: only IDs still pending matter.
        store.notifiedUpdateIDs.formIntersection(pendingIDs)
        store.defaults.set(Array(store.notifiedUpdateIDs), forKey: UpdateStore.Keys.notified)

        if pendingIDs.isEmpty, hadPriorNotifications, !isRunningTests {
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        }

        let freshCount = fresh.count + freshTools.count
        guard store.notificationsEnabled, freshCount > 0, !isRunningTests else { return }
        let content = UNMutableNotificationContent()
        if fresh.count == 1, freshTools.isEmpty, let row = fresh.first {
            content.title = "\(row.app.name) \(row.update.version) is available"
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
        let request = UNNotificationRequest(
            identifier: "updates-\(Date().timeIntervalSince1970)", content: content, trigger: nil
        )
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
