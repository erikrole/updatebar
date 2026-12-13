import Foundation
import Observation

/// Tweaks' opt-in menu bar rule: when on, the menu bar item shows only while there's
/// something to act on. Tweaks owns the setting; this app reads it on launch and again
/// whenever Tweaks posts `changedNotification`. Off (or Tweaks missing) keeps the
/// original always-visible item.
@MainActor
@Observable
final class MenuBarRule: NSObject {
    nonisolated static let tweaksSuite = "com.erole.Tweaks"
    nonisolated static let changedNotification = Notification.Name("com.erole.Tweaks.menuBarRulesChanged")

    /// Whether the rule is on: show the item only when there's work.
    private(set) var isConditional: Bool
    /// Set when the user reopens the app while the item is hidden, so they can reach it.
    var revealed = false

    @ObservationIgnored private let key: String
    @ObservationIgnored private let suiteName: String

    init(key: String, suiteName: String = MenuBarRule.tweaksSuite, observe: Bool = true) {
        self.key = key
        self.suiteName = suiteName
        self.isConditional = Self.read(key: key, suiteName: suiteName)
        super.init()
        guard observe else { return }
        // Agent apps are almost never active, and distributed delivery is suspended while
        // an app is inactive, so ask for immediate delivery.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(rulesChanged(_:)), name: Self.changedNotification,
            object: nil, suspensionBehavior: .deliverImmediately
        )
    }

    /// Reads the key from a fresh domain each time so a value Tweaks just wrote is seen.
    nonisolated static func read(key: String, suiteName: String) -> Bool {
        CFPreferencesAppSynchronize(suiteName as CFString)
        return UserDefaults(suiteName: suiteName)?.bool(forKey: key) == true
    }

    nonisolated static func shouldShow(conditional: Bool, hasWork: Bool, revealed: Bool) -> Bool {
        !conditional || hasWork || revealed
    }

    func shouldShow(hasWork: Bool) -> Bool {
        Self.shouldShow(conditional: isConditional, hasWork: hasWork, revealed: revealed)
    }

    func reload() {
        let value = Self.read(key: key, suiteName: suiteName)
        if value != isConditional { isConditional = value }
    }

    /// Reads now and once more shortly after, in case the write hadn't reached this
    /// process's preferences cache when the notification arrived.
    @objc nonisolated private func rulesChanged(_ notification: Notification) {
        Task { @MainActor in
            self.reload()
            try? await Task.sleep(for: .milliseconds(500))
            self.reload()
        }
    }
}
