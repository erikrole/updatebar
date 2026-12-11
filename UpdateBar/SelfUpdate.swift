import AppKit
import AppUpdater
import AppUpdaterSparkle

@MainActor
enum SelfUpdate {
    nonisolated static let bundleIdentifier = "com.erole.UpdateBar"
    nonisolated static let autoUpdateKey = "autoUpdate"
    nonisolated static let installOnQuitKey = "installUpdatesOnQuit"

    static var busyReason: @MainActor () -> String? = { nil }
    static let updater = StandardSparkleUpdater(
        busyReason: { busyReason() },
        onDeferred: { reason in
            let alert = NSAlert()
            alert.messageText = "Refresh can’t update yet"
            alert.informativeText = reason
            alert.runModal()
        }
    )

    static var isPreparing: Bool {
        updater.isPreparingForApprovedQuit || (updater.isInstalling && !updater.isAwaitingRelaunch)
    }

    static func checkOnLaunch() {
        #if !DEBUG
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              NSClassFromString("XCTestCase") == nil,
              let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return }
        AppUpdater.finishClassicUpgrade(at: Bundle.main.bundleURL, version: version)
        updater.allowsScheduledOffers = { UserDefaults.standard.object(forKey: autoUpdateKey) as? Bool ?? true }
        updater.checkOnLaunch()
        #endif
    }

    static func checkNow() { updater.checkNow() }

    static func isSystemQuit() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              let reason = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue else { return false }
        return [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAERestart, kAEShowShutdownDialog, kAEShutDown]
            .map { OSType($0) }.contains(reason)
    }
}
