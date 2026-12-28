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
    var isShowingSavedResults = false
    enum SettingsSheet: String, Identifiable {
        case coverage, history, automaticPreview
        var id: Self { self }
    }
    var settingsSheet: SettingsSheet?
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
    /// Verified installations and failed attempts, newest first.
    var updateHistory: [RecentInstall]
    /// Apps hidden until a date ("Remind me in a week").
    var snoozedUntil: [String: Date]

    /// Install in-place updates without asking, whenever the app is closed.
    var updatesAutomatically: Bool {
        didSet {
            defaults.set(updatesAutomatically, forKey: Keys.automatic)
            if updatesAutomatically, !oldValue { AutomaticUpdates.run(self) }
        }
    }
    /// Apps left out of automatic updates.
    private(set) var automaticExclusions: Set<String>
    /// A pause covers both scheduled updates and requests to install on quit.
    private(set) var automaticPauseUntil: Date?
    @ObservationIgnored private var resumeTask: Task<Void, Never>?
    /// Updates marked "Update when I quit it": the version that was approved, by bundle ID.
    private(set) var updatesOnQuit: [String: String]
    /// What Refresh last tried by itself, per app, so a failing update isn't retried on every check.
    private(set) var automaticAttempts: [String: AutomaticAttempt]
    /// Apps that quit moments ago and may be finishing their own update. The value is that quit's own mark, so a
    /// second quit restarts the wait.
    var settling: [String: UUID] = [:]
    /// What was running when last looked at. The view reads this, since launches don't redraw it by themselves.
    private(set) var openApps = OpenApps()
    /// An unattended batch is running, and whether its current app is being replaced right now.
    @ObservationIgnored var isUnattended = false
    @ObservationIgnored var isReplacing = false
    /// Set during an unattended batch to end it after the current app, then called once.
    @ObservationIgnored var stopUnattended: (@MainActor () -> Void)?
    @ObservationIgnored private var systemQuitBegan: Date?
    /// Files changed while a check was reading the network, so its scan is out of date.
    @ObservationIgnored var diskChanged = false
    @ObservationIgnored var retryAfterCheck = false
    @ObservationIgnored private var runningAppsObserver: NSKeyValueObservation?
    @ObservationIgnored var settleDelay: Duration = .seconds(20)
    @ObservationIgnored var environment = AppEnvironment()
    @ObservationIgnored var readInstalledApp: @MainActor (AppUpdate) -> InstalledApp? = {
        AppScanner.readApp(at: $0.app.url)
    }
    /// Starts downloads for a batch ahead of time. Nil in tests, whose fixture URLs must never be fetched.
    @ObservationIgnored var downloads: ArchiveDownloads?
    @ObservationIgnored private var archive: CheckArchive?
    /// Goes up whenever results are published, so a slower disk scan can tell it is out of date.
    @ObservationIgnored var generation = 0
    @ObservationIgnored private var isReconciling = false
    @ObservationIgnored private var reconcileAgain = false
    @ObservationIgnored var scan: @Sendable () async -> [InstalledApp] = {
        await Task.detached(priority: .utility) { AppScanner().scan() }.value
    }

    struct BatchProgress: Equatable, Sendable {
        var done: Int
        var total: Int
    }

    var checkIntervalHours: Int {
        didSet { defaults.set(checkIntervalHours, forKey: Keys.interval); scheduleChecks() }
    }
    var notificationsEnabled: Bool {
        didSet {
            defaults.set(notificationsEnabled, forKey: Keys.notifications)
            if notificationsEnabled { UpdateNotifier.requestPermission() }
        }
    }
    var ignoredApps: Set<String>
    var skippedVersions: [String: String]
    var ignoredAppNames: [String: String]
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
    let installApp: @MainActor (AppUpdate, InstallOptions, @escaping @MainActor (String) -> Void) async -> String?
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
        static let notified = "notifiedUpdateIDs"
        static let repositories = "githubRepositories"
        static let betaApps = "betaApps"
        static let showsTools = "showsCommandLineTools"
        static let snoozed = "snoozedUntil"
        static let recent = "recentInstalls"
        static let automatic = "updatesAutomatically"
        static let automaticExclusions = "automaticExclusions"
        static let automaticPauseUntil = "automaticPauseUntil"
        static let automaticAttempts = "automaticAttempts"
        static let updatesOnQuit = "updatesOnQuit"
    }

    static let installerBundleID = "com.apple.installer"
    static let snoozeInterval: TimeInterval = 7 * 24 * 60 * 60
    static let recentLimit = 50

    init(
        defaults: UserDefaults = .standard,
        collect: @escaping @Sendable (Set<String>, [String: String], Bool) async -> CheckSnapshot = UpdateCheckCycle.collect,
        installApp: @escaping @MainActor (AppUpdate, InstallOptions, @escaping @MainActor (String) -> Void) async -> String? = AppUpdateActions.installUpdate,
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
        ignoredApps = Set(defaults.stringArray(forKey: Keys.ignored) ?? [])
        ignoredAppNames = defaults.dictionary(forKey: Keys.ignoredNames) as? [String: String] ?? [:]
        skippedVersions = defaults.dictionary(forKey: Keys.skipped) as? [String: String] ?? [:]
        notifiedUpdateIDs = Set(defaults.stringArray(forKey: Keys.notified) ?? [])
        betaApps = Set(defaults.stringArray(forKey: Keys.betaApps) ?? [])
        showsTools = defaults.object(forKey: Keys.showsTools) as? Bool ?? true
        snoozedUntil = (defaults.dictionary(forKey: Keys.snoozed) as? [String: Date] ?? [:])
            .filter { $0.value > Date() }
        updatesAutomatically = defaults.bool(forKey: Keys.automatic)
        automaticExclusions = Set(defaults.stringArray(forKey: Keys.automaticExclusions) ?? [])
        if let date = defaults.object(forKey: Keys.automaticPauseUntil) as? Date, date > Date() {
            automaticPauseUntil = date
        } else {
            defaults.removeObject(forKey: Keys.automaticPauseUntil)
        }
        automaticAttempts = defaults.data(forKey: Keys.automaticAttempts)
            .flatMap { try? JSONDecoder().decode([String: AutomaticAttempt].self, from: $0) } ?? [:]
        updatesOnQuit = defaults.dictionary(forKey: Keys.updatesOnQuit) as? [String: String] ?? [:]
        updateHistory = defaults.data(forKey: Keys.recent)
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

    /// Updates Refresh can act on itself. Self-updating apps that only offer "Open" are
    /// excluded, so Tweaks' conditional menu bar rule doesn't keep the item up for them.
    var actionableCount: Int { rows.filter { $0.update.action != .launchApp }.count + newReleaseTools.count }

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
        return "No updates found"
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

    /// `archive` keeps results across launches. Only the menu bar app passes one.
    func start(archive: CheckArchive? = nil) {
        self.archive = archive
        scheduleAutomaticResume()
        // Notification permission is asked the first time there is an update to
        // announce, so the prompt arrives with context.
        scheduleChecks()
        PKGInstaller.sweepStaging()
        terminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let bundleIdentifier = app?.bundleIdentifier else { return }
            MainActor.assumeIsolated { self?.applicationDidQuit(bundleIdentifier) }
        }
        openApps = environment.openApps()
        // Unlike the termination notification, this also covers background helpers.
        runningAppsObserver = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor in self?.runningAppsChanged() }
        }
        Task {
            await restore()
            await checkNow()
        }
    }

    /// Shows the last session's results, minus anything that was updated since, while the first check runs.
    func restore() async {
        guard let saved = await archive?.load() else { return }
        let scanned = await scan()
        let current = await Self.reconciled(
            apps: saved.apps, result: saved.result, tools: showsTools ? saved.tools : [], scanned: scanned
        )
        // A check that finished first knows better.
        guard lastChecked == nil else { return }
        isShowingSavedResults = true
        publish(current, failures: saved.failures)
        lastChecked = saved.date
    }

    nonisolated static func reconciled(
        apps: [InstalledApp], result: CheckerResult, tools: [ToolUpdate], scanned: [InstalledApp]
    ) async -> UpdateReconciler.Outcome {
        await Task.detached(priority: .utility) {
            let cellars = HomebrewPlatform.folders("Cellar")
            return UpdateReconciler.reconcile(
                apps: apps, result: result, tools: tools, scanned: scanned,
                // Without Homebrew there is nothing to compare with, so keep what the check said.
                isOutdated: { cellars.isEmpty || UpdateReconciler.isOutdated($0, cellars: cellars) }
            )
        }.value
    }

    private func publish(_ outcome: UpdateReconciler.Outcome, failures: [CheckFailure]) {
        generation += 1
        installedApps = outcome.apps
        appCount = outcome.apps.count
        lastResult = outcome.result
        tools = outcome.tools
        self.failures = failures
        UpdateCheckCycle.resolve(self)
    }

    /// Compares the list with the disk, with no network requests, and checks only if something is unexplained.
    func reconcile() async {
        // The check scanned before it went to the network; it looks again before publishing.
        if isChecking { diskChanged = true }
        // An install ends with a check of its own.
        guard lastChecked != nil, !isChecking, runningActions.isEmpty else { return }
        guard !isReconciling else { reconcileAgain = true; return }
        isReconciling = true
        defer { isReconciling = false }
        var needsCheck = false
        repeat {
            reconcileAgain = false
            let started = generation
            let scanned = await scan()
            let current = await Self.reconciled(apps: installedApps, result: lastResult, tools: tools, scanned: scanned)
            guard started == generation, !isChecking, runningActions.isEmpty else { return }
            // Publishing unchanged results would redraw the menu for nothing.
            if current.apps != installedApps || current.result.updates != lastResult.updates || current.tools != tools {
                publish(current, failures: failures)
                saveCheck()
            }
            needsCheck = needsCheck || current.needsCheck
        } while reconcileAgain
        if needsCheck { await checkNow() }
    }

    func saveCheck() {
        guard let archive, let lastChecked else { return }
        let saved = SavedCheck(date: lastChecked, apps: installedApps, result: lastResult, tools: tools, failures: failures)
        let now = Date()
        Task { await archive.save(saved, now: now) }
    }

    /// The network is back: retry only if the last check was incomplete or is overdue.
    func networkReturned(now: Date = Date()) {
        // The running check may have started before the network was usable.
        if isChecking { retryAfterCheck = true; return }
        guard let lastChecked else { return }
        let overdue = now.timeIntervalSince(lastChecked) > TimeInterval(checkIntervalHours * 3600)
        guard !failures.isEmpty || overdue else { return }
        Task { await checkNow() }
    }

    /// Installer or a self-updating app we handed off to has quit: its update is
    /// probably on disk now, so look again.
    func applicationDidQuit(_ bundleIdentifier: String) {
        settleThenUpdate(bundleIdentifier)
        guard handoffWatch.remove(bundleIdentifier) != nil else { return }
        if bundleIdentifier == Self.installerBundleID { openedPackages.removeAll() }
        Task { await checkNow(refreshAfterCurrent: true) }
    }

    /// An app that just closed can take its pending update. Many apps finish their own update as they quit, so
    /// wait, look at the disk again, and only then decide.
    private func settleThenUpdate(_ bundleIdentifier: String) {
        guard updatesAutomatically || updatesOnQuit[bundleIdentifier] != nil else { return }
        let quit = UUID(), delay = settleDelay
        settling[bundleIdentifier] = quit
        Task {
            try? await Task.sleep(for: delay)
            guard settling[bundleIdentifier] == quit else { return }
            settling[bundleIdentifier] = nil
            // Its row may have appeared since, from a check that was running when it quit.
            guard rows.contains(where: { $0.id == bundleIdentifier && $0.installsInPlace }) else { return }
            await reconcile()
            AutomaticUpdates.run(self)
        }
    }

    /// Looks at what is running now. An app counts as closed once its helpers are gone too.
    func runningAppsChanged() {
        let now = environment.openApps(), before = openApps
        guard now != before else { return }
        openApps = now
        for row in rows where before.contains(row.app) && !now.contains(row.app) { settleThenUpdate(row.id) }
    }

    func systemWillQuit(at date: Date = Date()) { systemQuitBegan = date }

    /// A logout can be cancelled without telling anyone, so this wears off.
    func isSystemQuitting(now: Date = Date()) -> Bool {
        systemQuitBegan.map { now.timeIntervalSince($0) < 3 * 60 } ?? false
    }

    /// Whether the Mac can shut down over a batch nobody asked for. If an app is being replaced, that one is
    /// finished first and `finished` is called; nothing after it starts.
    func yieldToSystemQuit(finished: @escaping @MainActor () -> Void) -> NSApplication.TerminateReply? {
        guard isUnattended else { return nil }
        systemWillQuit()
        guard isReplacing else {
            if let activeAppID { forgetAutomaticAttempt(activeAppID) }
            return .terminateNow
        }
        stopUnattended = finished
        return .terminateLater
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

    func checkNow(refreshAfterCurrent: Bool = false, notify: Bool = true) async {
        await UpdateCheckCycle.checkNow(self, refreshAfterCurrent: refreshAfterCurrent, notify: notify)
    }

    /// Check Now, by hand: also ask sources that would otherwise reuse a recent answer.
    func checkNowByHand() {
        Task {
            await GitHubResponses.shared.expire()
            await checkNow()
        }
    }

    private func scheduleChecks() {
        backgroundChecks.schedule(intervalHours: checkIntervalHours) { [weak self] in
            await self?.checkNow()
        }
    }

    // MARK: - Automatic updates

    /// Commit the preview's exclusions before enabling the first batch.
    func enableAutomaticUpdates(excluding excluded: Set<String>) {
        automaticExclusions = excluded
        defaults.set(Array(excluded), forKey: Keys.automaticExclusions)
        if updatesAutomatically { AutomaticUpdates.run(self) }
        else { updatesAutomatically = true }
    }

    func pauseAutomaticUpdates(until deadline: Date) {
        automaticPauseUntil = deadline
        defaults.set(deadline, forKey: Keys.automaticPauseUntil)
        scheduleAutomaticResume()
    }

    private func scheduleAutomaticResume() {
        resumeTask?.cancel()
        guard let deadline = automaticPauseUntil, deadline != .distantFuture else { return }
        resumeTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            } catch { return }
            guard let self, self.automaticPauseUntil == deadline else { return }
            if deadline > Date() { self.scheduleAutomaticResume() }
            else { self.resumeAutomaticUpdates() }
        }
    }

    func resumeAutomaticUpdates() {
        resumeTask?.cancel()
        resumeTask = nil
        automaticPauseUntil = nil
        defaults.removeObject(forKey: Keys.automaticPauseUntil)
        guard updatesAutomatically || !updatesOnQuit.isEmpty else { return }
        if isChecking { return } // Its completion runs the policy.
        if let lastChecked, Date().timeIntervalSince(lastChecked) > TimeInterval(checkIntervalHours * 3600) {
            Task { await checkNow(notify: false) }
        } else {
            AutomaticUpdates.run(self)
        }
    }

    func setAutomaticUpdates(_ enabled: Bool, for bundleIdentifier: String) {
        if enabled { automaticExclusions.remove(bundleIdentifier) } else { automaticExclusions.insert(bundleIdentifier) }
        defaults.set(Array(automaticExclusions), forKey: Keys.automaticExclusions)
        if enabled { AutomaticUpdates.run(self) }
    }

    /// Installs this one update as soon as its app closes, whether or not automatic updates are on.
    func setUpdateOnQuit(_ enabled: Bool, for row: AppUpdate) {
        guard !runningActions.contains(row.id) else { return }
        updatesOnQuit[row.id] = enabled ? row.update.version : nil
        saveAutomaticState()
        if enabled { AutomaticUpdates.run(self) }
    }

    /// Whether the mark covers this row. It carries over to a routine follow-up release, never to a major version
    /// or beta that took the place of the one approved.
    func isMarkedForQuit(_ row: AppUpdate) -> Bool {
        guard let approved = updatesOnQuit[row.id] else { return false }
        return approved == row.update.version || (!row.isMajorUpgrade && row.update.channel == nil)
    }

    /// An update that would ask for a password can't wait for a moment when nobody is looking.
    func canUpdateOnQuit(_ row: AppUpdate) -> Bool { row.installsInPlace && environment.isOwned(row.app) }

    func recordAutomaticAttempt(_ row: AppUpdate, at date: Date = Date()) {
        let earlier = automaticAttempts[row.id].flatMap { $0.version == row.update.version ? $0.count : nil } ?? 0
        automaticAttempts[row.id] = AutomaticAttempt(version: row.update.version, count: earlier + 1, date: date)
        saveAutomaticState()
    }

    /// The update was never really tried: its app was opened first, or the Mac shut down.
    func forgetAutomaticAttempt(_ bundleIdentifier: String) {
        automaticAttempts[bundleIdentifier] = nil
        saveAutomaticState()
    }

    func clearQuitMark(_ bundleIdentifier: String) {
        guard updatesOnQuit.removeValue(forKey: bundleIdentifier) != nil else { return }
        saveAutomaticState()
    }

    private func saveAutomaticState() {
        defaults.set(try? JSONEncoder().encode(automaticAttempts), forKey: Keys.automaticAttempts)
        defaults.set(updatesOnQuit, forKey: Keys.updatesOnQuit)
    }

    /// Forgets marks for updates that are gone, however they were installed.
    func pruneAutomaticState() {
        let pending = Set(lastResult.updates.map(\.bundleIdentifier))
        let replaced = Set(rows.filter { !isMarkedForQuit($0) }.map(\.id))
        let marks = updatesOnQuit.filter { pending.contains($0.key) && !replaced.contains($0.key) }
        let attempts = automaticAttempts.filter { pending.contains($0.key) }
        guard marks != updatesOnQuit || attempts != automaticAttempts else { return }
        updatesOnQuit = marks
        automaticAttempts = attempts
        saveAutomaticState()
    }

    // MARK: - Skip and ignore

    func skip(_ row: AppUpdate) {
        guard !runningActions.contains(row.id) else { return }
        clearQuitMark(row.id)
        skippedVersions[row.app.bundleIdentifier] = row.update.version
        defaults.set(skippedVersions, forKey: Keys.skipped)
        UpdateCheckCycle.resolve(self)
    }

    func ignore(_ row: AppUpdate) {
        guard !runningActions.contains(row.id) else { return }
        clearQuitMark(row.id)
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

    /// Hides the app's update for a week; it comes back on the first check after that.
    func snooze(_ row: AppUpdate, now: Date = Date()) {
        guard !runningActions.contains(row.id) else { return }
        clearQuitMark(row.id)
        snoozedUntil[row.app.bundleIdentifier] = now.addingTimeInterval(Self.snoozeInterval)
        defaults.set(snoozedUntil, forKey: Keys.snoozed)
        UpdateCheckCycle.resolve(self)
    }

    func clearSnoozes() {
        snoozedUntil = [:]
        defaults.set(snoozedUntil, forKey: Keys.snoozed)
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
    var canInstallUpdates: Bool {
        runningActions.isEmpty && !SelfUpdate.updater.isInstalling && !SelfUpdate.updater.isPreparingForApprovedQuit
    }

    func updateAllInPlace() {
        AppUpdateActions.updateAllInPlace(self)
    }

    var closedAppCount: Int { AutomaticUpdates.eligible(in: self, open: openApps).count }

    /// A one-time request. It neither enables future installs nor authorizes quitting an app.
    func updateClosedApps() {
        guard canInstallUpdates, !isSystemQuitting() else { return }
        let closed = AutomaticUpdates.eligible(in: self, open: environment.openApps())
        guard !closed.isEmpty else {
            showBanner("No closed apps are ready to update.", isWarning: false, isNotice: true)
            return
        }
        AppUpdateActions.install(closed, on: self, mode: .closedApps)
    }

    var inPlaceUpdateCount: Int { readyRows.count }

    /// Updates Refresh can finish by itself, security fixes first.
    var readyRows: [AppUpdate] { Self.securityFirst(rows.filter(\.installsInPlace)) }

    /// Updates that end in another app: Installer, the App Store, a browser or the app itself.
    var handoffRows: [AppUpdate] { Self.securityFirst(rows.filter { !$0.installsInPlace }) }

    private static func securityFirst(_ rows: [AppUpdate]) -> [AppUpdate] {
        rows.filter(\.isSecurityFix) + rows.filter { !$0.isSecurityFix }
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
