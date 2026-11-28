import AppKit
import Foundation
import Observation

/// Owns the scan → check → resolve cycle, user preferences, and update actions.
@MainActor
@Observable
final class UpdateStore {
    var rows: [AppUpdate] = []
    /// Outdated Homebrew formulae, requested ones first.
    var tools: [ToolUpdate] = []
    /// The brew run in progress for tools, if any.
    var toolRun: BrewRunProgress?
    /// A short result line after an install or upgrade. Successes clear themselves
    /// after `bannerLifetime`; warnings stay until the next run.
    var banner: Banner?

    struct Banner: Equatable, Sendable {
        var text: String
        var isWarning: Bool
        /// A next step rather than a result (a package waiting in Installer).
        var isNotice = false
    }
    var failures: [CheckFailure] = []
    var appCount = 0
    var lastChecked: Date?
    var isChecking = false
    var runningActions: Set<String> = []
    var actionMessages: [String: String] = [:]
    /// Actions whose message is an error rather than progress or a notice.
    var failedActions: Set<String> = []
    /// Package rows already opened in Installer, waiting for it to close.
    var openedPackages: Set<String> = []
    /// The app installer running now, inside a batch.
    var activeAppID: String?
    /// How far an app batch has got, for "Updating 2 of 7…".
    var appBatch: BatchProgress?
    /// The last few in-place installs, newest first.
    var recentInstalls: [RecentInstall]
    /// Apps hidden until a date ("Remind me in a week").

    struct BatchProgress: Equatable, Sendable {
        var done: Int
        var total: Int
    }

    struct RecentInstall: Codable, Equatable, Identifiable, Sendable {
        var name: String
        var version: String
        var date: Date
        var id: String { "\(name)|\(version)|\(date.timeIntervalSince1970)" }
    }

    var checkIntervalHours: Int {
        didSet { defaults.set(checkIntervalHours, forKey: Keys.interval); scheduleChecks() }
    }
    /// Hour (0–23) for the nightly unattended update of apps that aren't open; nil is off.
    var autoInstallHour: Int? {
        didSet {
            defaults.set(autoInstallHour, forKey: Keys.autoInstallHour)
            scheduleAutoInstall()
        }
    }
    var lastAutoInstall: Date?
    @ObservationIgnored var autoInstallTask: Task<Void, Never>?
    var notificationsEnabled: Bool {
        didSet {
            defaults.set(notificationsEnabled, forKey: Keys.notifications)
            if notificationsEnabled { UpdateNotifier.requestPermission() }
        }
    }
    var ignoredApps: Set<String>
    var skippedVersions: [String: String]
    var ignoredAppNames: [String: String]
    /// Apps whose updates are hidden until a date ("Remind me tomorrow").
    var snoozedUntil: [String: Date]
    /// Apps opted into pre-release (beta) updates.
    var betaApps: Set<String>
    var showsTools: Bool {
        didSet {
            defaults.set(showsTools, forKey: Keys.showsTools)
            if showsTools != oldValue { Task { await checkNow(refreshAfterCurrent: true) } }
        }
    }

    var lastResult = CheckerResult()
    var installedApps: [InstalledApp] = []
    var notifiedUpdateIDs: Set<String>
    @ObservationIgnored var checkTask: Task<Void, Never>?
    /// Apps (or Installer) whose quit should trigger a fresh check.
    @ObservationIgnored var handoffWatch: Set<String> = []
    @ObservationIgnored private var terminationObserver: (any NSObjectProtocol)?
    @ObservationIgnored var bannerLifetime: Duration = .seconds(30)
    @ObservationIgnored var toolRunID: UUID?
    @ObservationIgnored var refreshRequested = false
    @ObservationIgnored var shouldNotifyForCheck = false
    let defaults: UserDefaults
    let collect: @Sendable (Set<String>, [String: String], Bool) async -> CheckSnapshot
    let installApp: @MainActor (AppUpdate, Set<String>, @escaping @MainActor (String) -> Void) async -> String?
    let installTools: @Sendable ([String], @escaping @Sendable (BrewOutputParser.Event) -> Void) async -> BrewRunner.Outcome
    private let backgroundChecks: BackgroundCheckScheduler

    struct CheckSnapshot: Sendable {
        var apps: [InstalledApp] = []
        var result = CheckerResult()
        var tools: [ToolUpdate] = []
        var toolFailures: [CheckFailure] = []
    }

    enum Keys {
        static let interval = "checkIntervalHours"
        static let notifications = "notificationsEnabled"
        static let ignored = "ignoredApps"
        static let ignoredNames = "ignoredAppNames"
        static let skipped = "skippedVersions"
        static let autoInstallHour = "autoInstallHour"
        static let notified = "notifiedUpdateIDs"
        static let repositories = "githubRepositories"
        static let betaApps = "betaApps"
        static let showsTools = "showsCommandLineTools"
        static let snoozed = "snoozedUntil"
        static let recent = "recentInstalls"
    }

    static let installerBundleID = "com.apple.installer"
    static let snoozeInterval: TimeInterval = 7 * 24 * 60 * 60
    static let recentLimit = 5

    init(
        defaults: UserDefaults = .standard,
        collect: @escaping @Sendable (Set<String>, [String: String], Bool) async -> CheckSnapshot = UpdateCheckCycle.collect,
        installApp: @escaping @MainActor (AppUpdate, Set<String>, @escaping @MainActor (String) -> Void) async -> String? = AppUpdateActions.installUpdate,
        installTools: @escaping @Sendable ([String], @escaping @Sendable (BrewOutputParser.Event) -> Void) async -> BrewRunner.Outcome = { names, progress in
            await BrewRunner.upgrade(formulae: names, onEvent: progress)
        },
        backgroundChecks: BackgroundCheckScheduler = BackgroundCheckScheduler()
    ) {
        self.defaults = defaults
        self.collect = collect
        self.installApp = installApp
        self.installTools = installTools
        self.backgroundChecks = backgroundChecks
        checkIntervalHours = defaults.object(forKey: Keys.interval) as? Int ?? 6
        notificationsEnabled = defaults.object(forKey: Keys.notifications) as? Bool ?? true
        autoInstallHour = (defaults.object(forKey: Keys.autoInstallHour) as? Int).flatMap { (0...23).contains($0) ? $0 : nil }
        ignoredApps = Set(defaults.stringArray(forKey: Keys.ignored) ?? [])
        ignoredAppNames = defaults.dictionary(forKey: Keys.ignoredNames) as? [String: String] ?? [:]
        skippedVersions = defaults.dictionary(forKey: Keys.skipped) as? [String: String] ?? [:]
        notifiedUpdateIDs = Set(defaults.stringArray(forKey: Keys.notified) ?? [])
        betaApps = Set(defaults.stringArray(forKey: Keys.betaApps) ?? [])
        showsTools = defaults.object(forKey: Keys.showsTools) as? Bool ?? true
        snoozedUntil = (defaults.dictionary(forKey: Keys.snoozed) ?? [:]).compactMapValues { value in
                if let date = value as? Date { return date }
                return (value as? Double).map(Date.init(timeIntervalSince1970:))
            }
            .filter { $0.value > Date() }
        recentInstalls = defaults.data(forKey: Keys.recent)
            .flatMap { try? JSONDecoder().decode([RecentInstall].self, from: $0) } ?? []
    }

    /// Tools you installed yourself, real releases before rebuilds; dependencies are
    /// upgraded along with them.
    var requestedTools: [ToolUpdate] {
        guard showsTools else { return [] }
        let requested = tools.filter(\.requested)
        return requested.filter { !$0.isRebuild } + requested.filter(\.isRebuild)
    }
    var dependencyTools: [ToolUpdate] { showsTools ? tools.filter { !$0.requested } : [] }

    /// Your tools with a new upstream release. Rebuilds of the same release are listed
    /// but don't count toward the badge or trigger notifications.
    var newReleaseTools: [ToolUpdate] { requestedTools.filter { !$0.isRebuild } }

    /// What the menu bar count shows: app updates plus new releases of your tools.
    var pendingCount: Int { rows.count + newReleaseTools.count }

    var statusSummary: String {
        if let toolRun { return toolRun.summary }
        if let appBatch, appBatch.total > 1 {
            return "Updating \(min(appBatch.done + 1, appBatch.total)) of \(appBatch.total)…"
        }
        if !runningActions.isEmpty { return "Updating apps…" }
        if isChecking && lastChecked == nil { return "Checking for updates…" }
        if pendingCount > 0 {
            let updates = "\(pendingCount) update\(pendingCount == 1 ? "" : "s") available"
            return failures.isEmpty ? updates : "\(updates) · \(failures.count) couldn’t be checked"
        }
        if !failures.isEmpty { return "Some updates couldn’t be checked" }
        if lastChecked == nil { return "Waiting to check for updates" }
        if !requestedTools.isEmpty || !dependencyTools.isEmpty { return "Tool maintenance available" }
        return "Everything is up to date"
    }

    /// Sparkle apps whose feeds publish betas, for the beta toggles.
    var betaCapableApps: [InstalledApp] {
        installedApps.filter { app in
            lastResult.feedChannels[app.bundleIdentifier]?.contains(where: AppcastItem.isPrereleaseChannel) == true
        }
    }

    func isBetaEnabled(_ bundleIdentifier: String) -> Bool {
        betaApps.contains(bundleIdentifier)
    }

    func setBeta(_ enabled: Bool, for bundleIdentifier: String) {
        if enabled { betaApps.insert(bundleIdentifier) } else { betaApps.remove(bundleIdentifier) }
        defaults.set(Array(betaApps), forKey: Keys.betaApps)
        Task { await checkNow(refreshAfterCurrent: true) }
    }

    /// Channels Sparkle may install from: the feed's stable-named channels always,
    /// and its pre-release channels only when you opted the app into betas.
    func betaChannels(for bundleIdentifier: String) -> Set<String> {
        let channels = lastResult.feedChannels[bundleIdentifier] ?? []
        if betaApps.contains(bundleIdentifier) { return channels }
        return channels.filter { !AppcastItem.isPrereleaseChannel($0) }
    }

    func start() {
        // Notification permission is asked the first time there is an update to
        // announce, so the prompt arrives with context.
        scheduleChecks()
        scheduleAutoInstall()
        PKGInstaller.sweepStaging()
        terminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let bundleIdentifier = app?.bundleIdentifier else { return }
            MainActor.assumeIsolated { self?.applicationDidQuit(bundleIdentifier) }
        }
        Task { await checkNow() }
    }

    /// Installer or a self-updating app we handed off to has quit: its update is
    /// probably on disk now, so look again.
    func applicationDidQuit(_ bundleIdentifier: String) {
        guard handoffWatch.remove(bundleIdentifier) != nil else { return }
        if bundleIdentifier == Self.installerBundleID { openedPackages.removeAll() }
        Task { await checkNow(refreshAfterCurrent: true) }
    }

    /// Opening the menu re-checks when the last result is older than `maxAge`.
    func checkIfStale(maxAge: TimeInterval = 15 * 60, now: Date = Date()) {
        guard !isChecking, runningActions.isEmpty, let lastChecked,
              now.timeIntervalSince(lastChecked) > maxAge else { return }
        Task { await checkNow(notify: false) }
    }

    // MARK: - Messages and banners

    func setProgress(_ text: String?, for id: String) {
        actionMessages[id] = text
        failedActions.remove(id)
    }

    func setFailure(_ text: String, for id: String) {
        actionMessages[id] = text
        failedActions.insert(id)
    }

    /// Shows a result line. Successes clear themselves; warnings stay.
    func showBanner(_ text: String, isWarning: Bool, isNotice: Bool = false) {
        let shown = Banner(text: text, isWarning: isWarning, isNotice: isNotice)
        banner = shown
        guard !isWarning else { return }
        let lifetime = bannerLifetime
        Task { [weak self] in
            try? await Task.sleep(for: lifetime)
            if self?.banner == shown { self?.banner = nil }
        }
    }

    func recordInstall(_ row: AppUpdate, at date: Date = Date()) {
        recentInstalls.insert(RecentInstall(name: row.app.name, version: row.update.version, date: date), at: 0)
        recentInstalls = Array(recentInstalls.prefix(Self.recentLimit))
        if let data = try? JSONEncoder().encode(recentInstalls) { defaults.set(data, forKey: Keys.recent) }
    }

    func checkNow(refreshAfterCurrent: Bool = false, notify: Bool = true) async {
        await UpdateCheckCycle.checkNow(self, refreshAfterCurrent: refreshAfterCurrent, notify: notify)
    }

    private func scheduleChecks() {
        backgroundChecks.schedule(intervalHours: checkIntervalHours) { [weak self] in
            await self?.checkNow()
        }
    }

    // MARK: - Skip and ignore

    func skip(_ row: AppUpdate) {
        guard !runningActions.contains(row.id) else { return }
        skippedVersions[row.app.bundleIdentifier] = row.update.version
        defaults.set(skippedVersions, forKey: Keys.skipped)
        UpdateCheckCycle.resolve(self)
    }

    func ignore(_ row: AppUpdate) {
        guard !runningActions.contains(row.id) else { return }
        ignoredApps.insert(row.app.bundleIdentifier)
        ignoredAppNames[row.app.bundleIdentifier] = row.app.name
        defaults.set(Array(ignoredApps), forKey: Keys.ignored)
        defaults.set(ignoredAppNames, forKey: Keys.ignoredNames)
        UpdateCheckCycle.resolve(self)
    }

    func unignore(_ bundleIdentifier: String) {
        ignoredApps.remove(bundleIdentifier)
        ignoredAppNames[bundleIdentifier] = nil
        defaults.set(Array(ignoredApps), forKey: Keys.ignored)
        defaults.set(ignoredAppNames, forKey: Keys.ignoredNames)
        UpdateCheckCycle.resolve(self)
    }

    /// Hides this app's update for `days`, then it comes back on the next check.
    func snooze(_ row: AppUpdate, days: Int = 7, now: Date = Date()) {
        guard !runningActions.contains(row.id) else { return }
        snoozedUntil[row.app.bundleIdentifier] = now.addingTimeInterval(TimeInterval(days) * 86_400)
        saveSnoozes()
        UpdateCheckCycle.resolve(self)
    }

    /// Apps still snoozed at `now`; expired entries are dropped.
    func activeSnoozes(now: Date = Date()) -> Set<String> {
        let active = snoozedUntil.filter { $0.value > now }
        if active.count != snoozedUntil.count {
            snoozedUntil = active
            saveSnoozes()
        }
        return Set(active.keys)
    }

    func clearSnoozes() {
        snoozedUntil = [:]
        saveSnoozes()
        UpdateCheckCycle.resolve(self)
    }

    private func saveSnoozes() {
        defaults.set(snoozedUntil, forKey: Keys.snoozed)
    }

    /// After a restore, skip the version that was swapped out so a later "Update all" or nightly run
    /// doesn't quietly reinstall it.
    func skip(version: String, of bundleIdentifier: String) {
        skippedVersions[bundleIdentifier] = version
        defaults.set(skippedVersions, forKey: Keys.skipped)
        UpdateCheckCycle.resolve(self)
    }

    func clearSkippedVersions() {
        skippedVersions = [:]
        defaults.set(skippedVersions, forKey: Keys.skipped)
        UpdateCheckCycle.resolve(self)
    }

    // MARK: - Actions

    func perform(_ row: AppUpdate) {
        AppUpdateActions.perform(row, store: self)
    }

    /// The page that makes a self-updating browser fetch its update right away.
    nonisolated static func updatePage(for bundleIdentifier: String) -> URL? {
        AppUpdateActions.updatePage(for: bundleIdentifier)
    }

    /// Runs every update that installs in place (Homebrew and Sparkle), one at a time
    /// so brew doesn't lock against itself and installers don't compete.
    var canInstallUpdates: Bool { runningActions.isEmpty }

    func updateAllInPlace() {
        AppUpdateActions.updateAllInPlace(self)
    }

    var inPlaceUpdateCount: Int {
        rows.filter(\.installsInPlace).count
    }

    // MARK: - Command-line tools

    static let allToolsID = "formula|*"

    func upgrade(_ tool: ToolUpdate) {
        ToolUpgradeActions.upgrade(tool, store: self)
    }

    /// Upgrades every outdated formula, dependencies included, in one brew run.
    func upgradeAllTools() {
        ToolUpgradeActions.upgradeAll(self)
    }

    /// The stage of one tool while an upgrade is running, if it's part of it.
    func stage(of tool: ToolUpdate) -> BrewStage? {
        toolRun?.stages[tool.name]
    }
}
