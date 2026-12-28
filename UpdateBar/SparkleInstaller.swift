import AppKit
@preconcurrency import Sparkle

/// Installs a Sparkle app's update in place, without opening the app.
///
/// Sparkle 2 can update a bundle other than the one running it: the target app is
/// passed as the host bundle, so Sparkle reads that app's own feed and verifies the
/// download against that app's own `SUPublicEDKey` before installing. Apps without
/// an EdDSA key are never offered this path (see `InstalledApp.hasSparkleEDKey`).
@MainActor
final class SparkleInstaller {
    enum Outcome: Sendable {
        case installed
        case failure(String)
    }

    /// Keeps each in-flight session alive until Sparkle finishes with it.
    private static var sessions: [String: SparkleInstaller] = [:]

    private let app: InstalledApp
    private let driver: SilentUserDriver
    private let delegate: InstallDelegate
    private var updater: SPUUpdater?

    private init(app: InstalledApp, wasRunning: Bool, options: InstallOptions, progress: @escaping @MainActor (String) -> Void) {
        self.app = app
        driver = SilentUserDriver(appName: app.name, options: options, isInUse: { AppEnvironment.isInUse(app) }, progress: progress)
        delegate = InstallDelegate(relaunch: wasRunning, channels: options.channels)
    }

    /// `options.channels` lists the pre-release channels to accept; empty means stable only.
    static func install(
        _ app: InstalledApp,
        options: InstallOptions = InstallOptions(),
        progress: @escaping @MainActor (String) -> Void
    ) async -> Outcome {
        guard sessions[app.bundleIdentifier] == nil else { return .failure("An update for \(app.name) is already running.") }
        guard let bundle = Bundle(url: app.url) else { return .failure("Couldn't read \(app.name)'s bundle.") }

        let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleIdentifier).isEmpty
        let session = SparkleInstaller(app: app, wasRunning: wasRunning, options: options, progress: progress)
        sessions[app.bundleIdentifier] = session
        defer { sessions[app.bundleIdentifier] = nil }

        return await withCheckedContinuation { continuation in
            session.driver.onFinish = { outcome in continuation.resume(returning: outcome) }
            let updater = SPUUpdater(
                hostBundle: bundle,
                applicationBundle: bundle,
                userDriver: session.driver,
                delegate: session.delegate
            )
            session.updater = updater
            do {
                try updater.start()
                progress("Checking \(app.name)'s feed…")
                updater.checkForUpdates()
            } catch {
                session.driver.finish(.failure(error.localizedDescription))
            }
        }
    }
}

/// Answers Sparkle's prompts the way a person clicking "Install" would, and reports
/// progress back to the row instead of showing Sparkle's windows.
@MainActor
private final class SilentUserDriver: NSObject, SPUUserDriver {
    var onFinish: ((SparkleInstaller.Outcome) -> Void)?
    private let appName: String
    private let progress: @MainActor (String) -> Void
    private var expectedLength: UInt64 = 0
    private var receivedLength: UInt64 = 0
    private var lastPercent = -1
    private var installed = false
    private let options: InstallOptions
    private let isInUse: @MainActor () -> Bool
    /// Why an unattended update was called off, reported once Sparkle has ended its session.
    private var stopReason: String?

    init(appName: String, options: InstallOptions, isInUse: @escaping @MainActor () -> Bool, progress: @escaping @MainActor (String) -> Void) {
        self.appName = appName
        self.options = options
        self.isInUse = isInUse
        self.progress = progress
    }

    func finish(_ outcome: SparkleInstaller.Outcome) {
        guard let onFinish else { return }
        self.onFinish = nil
        onFinish(outcome)
    }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        // Never opt the target app into extra automatic checks or profile sharing.
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}

    /// Sparkle ends the session with `dismissUpdateInstallation`, which reports the outcome. The timeout only
    /// matters if it never does: the store's installer reservation must not depend on that.
    private func stop(_ reason: String) {
        stopReason = reason
        Task {
            try? await Task.sleep(for: .seconds(10))
            finish(.failure(reason))
        }
    }

    /// Sparkle reads the feed again, so what it offers may not be what the policy approved.
    private func objection(to item: SUAppcastItem) -> String? {
        guard let approved = options.approvedUpdate else { return nil }
        guard InstallVerification.matchesSparkleOffer(
            build: item.versionString, version: item.displayVersionString, channel: item.channel, approved: approved
        ) else { return InstallOptions.versionChanged }
        if item.isMajorUpgrade, !options.isMajorApproved { return "\(appName) calls this a major upgrade, so it waits for you." }
        // Packages always need an administrator's password, whoever owns the app.
        if item.installationType != "application" { return "This update needs your password. Press Update to install it." }
        return nil
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if let reason = !options.mayQuitApp && isInUse() ? InstallOptions.appInUse : objection(to: appcastItem) {
            stop(reason)
            // Not `.skip`, which would hide this version from the app's own updater.
            reply(.dismiss)
            return
        }
        progress("Downloading \(appcastItem.displayVersionString)…")
        reply(.install)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        acknowledgement()
        finish(.failure("\(appName) says it's already up to date."))
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        acknowledgement()
        finish(.failure(error.localizedDescription))
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        expectedLength = 0
        receivedLength = 0
        lastPercent = -1
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        expectedLength = expectedContentLength
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        receivedLength += length
        guard expectedLength > 0 else { return }
        let percent = min(100, Int(Double(receivedLength) / Double(expectedLength) * 100))
        guard percent != lastPercent else { return }
        lastPercent = percent
        progress("Downloading… \(percent)%")
    }

    func showDownloadDidStartExtractingUpdate() {
        // From here Sparkle's own installer process carries on without Refresh.
        options.willReplace()
        progress("Verifying and unpacking…")
    }

    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if !options.mayQuitApp, isInUse() {
            stop(InstallOptions.appInUse)
            // At this stage `.dismiss` would still install when the app quits; `.skip` cancels the installer.
            reply(.skip)
            return
        }
        progress("Installing…")
        reply(.install)
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        progress(applicationTerminated ? "Installing…" : "Waiting for \(appName) to quit…")
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        installed = true
        acknowledgement()
        finish(.installed)
    }

    func showUpdateInFocus() {}

    func dismissUpdateInstallation() {
        // Sparkle calls this at the end of every session; anything still open here
        // ended without an install.
        if let stopReason { return finish(.failure(stopReason)) }
        finish(installed ? .installed : .failure("The update for \(appName) was cancelled."))
    }
}

private final class InstallDelegate: NSObject, SPUUpdaterDelegate {
    private let relaunch: Bool
    private let channels: Set<String>

    init(relaunch: Bool, channels: Set<String>) {
        self.relaunch = relaunch
        self.channels = channels
    }

    /// Stable releases, plus pre-release channels only for apps you opted into betas.
    func allowedChannels(for updater: SPUUpdater) -> Set<String> { channels }

    /// Reopen the app afterwards only if it was open when the update started.
    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool { relaunch }
}
