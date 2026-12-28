import AppKit
import Foundation

enum AutomaticPause: Int, CaseIterable {
    case hour, tomorrow, indefinitely

    var title: String {
        switch self {
        case .hour: "For One Hour"
        case .tomorrow: "Until Tomorrow"
        case .indefinitely: "Until I Resume"
        }
    }

    func deadline(from now: Date = Date(), calendar: Calendar = .current) -> Date {
        switch self {
        case .hour: now.addingTimeInterval(3600)
        case .tomorrow: calendar.dateInterval(of: .day, for: now)?.end ?? now.addingTimeInterval(86400)
        case .indefinitely: .distantFuture
        }
    }
}

/// Which updates Refresh may install by itself, and why the others wait.
///
/// The rule is that nobody should notice it happening: never an app that is open, never something that could ask
/// for a password or a payment, and never the same failing update twice.
enum AutomaticUpdatePolicy {
    enum Hold: Equatable, Sendable {
        case needsAnotherApp, turnedOffForApp, inUse, major, prerelease, notYours, skippedInApp, alreadyTried, conditions
        case savedAnswer, settling

        /// Why the row is waiting, when that is worth saying.
        var explanation: String? {
            switch self {
            case .inUse: "Updates after you quit it"
            case .major: "Major version, so it waits for you"
            case .prerelease: "Beta, so it waits for you"
            case .notYours: "Installed by another account, so it waits for you"
            case .skippedInApp: "You skipped this version in the app, so it waits for you"
            case .turnedOffForApp: "Automatic updates are off for this app"
            case .conditions: "Waiting for a better connection or more power"
            case .savedAnswer: "Waiting for a fresh check"
            case .settling: "Checking that the app has finished quitting"
            case .needsAnotherApp, .alreadyTried: nil
            }
        }
    }

    enum Decision: Equatable, Sendable {
        case install
        case hold(Hold)
    }

    /// What the Mac is like right now.
    struct Conditions: Equatable, Sendable {
        var isLowPower = false
        var isCostlyNetwork = false
        var allowDownloads: Bool { !isLowPower && !isCostlyNetwork }
    }

    static func decide(
        _ row: AppUpdate, isInUse: Bool, isOwned: Bool, isExcluded: Bool, isSkippedInApp: Bool = false,
        attempt: AutomaticAttempt?, conditions: Conditions, now: Date = Date()
    ) -> Decision {
        // The reasons that won't change by themselves come first, so the row explains the real one.
        guard row.installsInPlace else { return .hold(.needsAnotherApp) }
        if isExcluded { return .hold(.turnedOffForApp) }
        if row.update.channel != nil { return .hold(.prerelease) }
        if row.isMajorUpgrade { return .hold(.major) }
        if !isOwned { return .hold(.notYours) }
        if isSkippedInApp { return .hold(.skippedInApp) }
        if let attempt, attempt.blocks(row.update.version, now: now) { return .hold(.alreadyTried) }
        if isInUse { return .hold(.inUse) }
        if !conditions.allowDownloads { return .hold(.conditions) }
        return .install
    }
}

/// Refresh's own tries at one version. A dropped connection deserves another go tomorrow; an update that keeps
/// failing is left for a person.
struct AutomaticAttempt: Codable, Equatable, Sendable {
    static let limit = 3
    static let retryAfter: TimeInterval = 20 * 60 * 60

    var version: String
    var count: Int
    var date: Date

    func blocks(_ candidate: String, now: Date) -> Bool {
        version == candidate && (count >= Self.limit || now.timeIntervalSince(date) < Self.retryAfter)
    }

    var retryMessage: String {
        if count >= Self.limit { return "Needs your attention after \(count) attempts. Try updating manually." }
        let next = date.addingTimeInterval(Self.retryAfter)
        return "Will retry on the next check after \(next.formatted(date: .abbreviated, time: .shortened))"
    }
}

/// The apps running at one moment, including helpers running from inside another app's bundle.
struct OpenApps: Equatable, Sendable {
    var identifiers: Set<String> = []
    var paths: [String] = []

    func contains(_ app: InstalledApp) -> Bool {
        if identifiers.contains(app.bundleIdentifier) { return true }
        let bundle = app.url.resolvingSymlinksInPath().standardizedFileURL.path
        return paths.contains { $0 == bundle || $0.hasPrefix(bundle + "/") }
    }

    /// Quit, but a login item or browser helper inside its bundle is still running.
    func hasOnlyHelper(of app: InstalledApp) -> Bool {
        !identifiers.contains(app.bundleIdentifier) && contains(app)
    }

    @MainActor
    static func now() -> OpenApps {
        let running = NSWorkspace.shared.runningApplications
        return OpenApps(
            identifiers: Set(running.compactMap(\.bundleIdentifier)),
            paths: running.compactMap { ($0.executableURL ?? $0.bundleURL)?.path }
        )
    }
}

/// What the policy needs to know about an app outside its version. Injected so tests don't depend on this Mac.
@MainActor
struct AppEnvironment {
    var openApps: @MainActor () -> OpenApps = OpenApps.now
    var isOwned: @MainActor (InstalledApp) -> Bool = AppEnvironment.isOwned
    var isSkippedInApp: @MainActor (AppUpdate) -> Bool = AppEnvironment.isSkippedInApp
    var conditions: @MainActor () -> AutomaticUpdatePolicy.Conditions = {
        .init(isLowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    /// Asked by installers at the last moment, so it always looks at the real Mac.
    static func isInUse(_ app: InstalledApp) -> Bool { OpenApps.now().contains(app) }

    /// "Skip This Version" in the app's own Sparkle window. Installing would override it, and erase it.
    static func isSkippedInApp(_ row: AppUpdate) -> Bool {
        guard case .sparkleInstall = row.update.action else { return false }
        let domain = Bundle(url: row.app.url)?.object(forInfoDictionaryKey: "SUDefaultsDomain") as? String
        guard let defaults = UserDefaults(suiteName: domain ?? row.app.bundleIdentifier) else { return false }
        if defaults.string(forKey: "SUSkippedVersion") == row.update.comparableVersion { return true }
        guard let major = defaults.string(forKey: "SUSkippedMajorVersion") else { return false }
        return VersionComparator.isNewer(major, than: row.app.buildVersion ?? row.app.displayVersion)
    }

    /// This account owns the bundle and can replace it, so no installer has to ask for a password.
    static func isOwned(_ app: InstalledApp) -> Bool {
        let manager = FileManager.default
        guard let attributes = try? manager.attributesOfItem(atPath: app.url.path),
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else { return false }
        return manager.isWritableFile(atPath: app.url.path)
            && manager.isWritableFile(atPath: app.url.deletingLastPathComponent().path)
    }
}

/// How an installer may behave for one app.
struct InstallOptions: Sendable {
    /// Sparkle channels it may install from.
    var channels: Set<String> = []
    /// False when nobody asked for this update just now: an open app is left alone.
    var mayQuitApp = true
    /// The exact update that was approved, when nobody is there to notice a different one.
    var approvedUpdate: AvailableUpdate?
    /// Someone chose "Update when I quit it" for exactly this version, so it may be a major one.
    var isMajorApproved = false
    /// Called right before the installed app is touched. Until then stopping loses nothing.
    var willReplace: @MainActor @Sendable () -> Void = {}

    /// Returned when the app was opened while its update downloaded. Not a failure; it waits for the next quit.
    static let appInUse = "The app is open. Refresh will update it after you quit it."
    /// Returned when the source now offers another version. The check that follows decides about that one.
    static let versionChanged = "A different version is out now."
}

@MainActor
enum AutomaticUpdates {
    static func decision(
        for row: AppUpdate, open: OpenApps, store: UpdateStore, excluding: Set<String>? = nil
    ) -> AutomaticUpdatePolicy.Decision {
        guard row.installsInPlace else { return .hold(.needsAnotherApp) }
        guard store.hasFreshAnswer(for: row) else { return .hold(.savedAnswer) }
        guard store.settling[row.id] == nil else { return .hold(.settling) }
        return AutomaticUpdatePolicy.decide(
            row,
            isInUse: open.contains(row.app),
            isOwned: store.environment.isOwned(row.app),
            isExcluded: (excluding ?? store.automaticExclusions).contains(row.id),
            isSkippedInApp: store.environment.isSkippedInApp(row),
            attempt: store.automaticAttempts[row.id],
            conditions: store.environment.conditions()
        )
    }

    static func eligible(in store: UpdateStore, open: OpenApps) -> [AppUpdate] {
        store.readyRows.filter { decision(for: $0, open: open, store: store) == .install }
    }

    /// Also called when a queued item reaches the front. A pause, a new check or
    /// an app opening during the previous download can change the decision.
    static func shouldInstall(_ row: AppUpdate, in store: UpdateStore, open: OpenApps) -> Bool {
        guard store.automaticPauseUntil == nil, !store.isSystemQuitting() else { return false }
        if store.isMarkedForQuit(row) {
            return store.settling[row.id] == nil && store.hasFreshAnswer(for: row)
                && store.canUpdateOnQuit(row) && !open.contains(row.app)
        }
        return store.updatesAutomatically && decision(for: row, open: open, store: store) == .install
    }

    /// Installs what the policy allows, plus rows marked "Update when I quit it" whose app has closed.
    static func run(_ store: UpdateStore) {
        // While the Mac logs out or shuts down every app is closing, and none of them for good.
        guard store.canInstallUpdates, store.automaticPauseUntil == nil, !store.isSystemQuitting() else { return }
        guard store.updatesAutomatically || !store.updatesOnQuit.isEmpty else { return }
        let open = store.environment.openApps()
        let targets = store.readyRows.filter { shouldInstall($0, in: store, open: open) }
        AppUpdateActions.install(targets, on: store, mode: .automatic)
    }
}
