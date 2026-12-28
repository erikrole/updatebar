import XCTest
@testable import UpdateBar

@MainActor
final class UpdateHistoryTests: XCTestCase {
    private func preferences() -> UserDefaults {
        let name = "UpdateHistoryTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defaults.set(false, forKey: UpdateStore.Keys.notifications)
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return defaults
    }

    private func row(
        version: String = "1.1", build: String = "110", source: UpdateSource = .sparkle,
        action: UpdateAction = .sparkleInstall, channel: String? = nil
    ) -> AppUpdate {
        let app = InstalledApp(
            bundleIdentifier: "test.History", name: "Example", url: URL(filePath: "/tmp/none/History.app"),
            shortVersion: "1.0", buildVersion: "100", sparkleFeedURL: nil, hasAppStoreReceipt: false
        )
        let update = AvailableUpdate(
            bundleIdentifier: app.id, source: source, version: version, comparableVersion: build,
            releaseDate: nil, releaseNotes: nil, releaseNotesURL: nil, downloadURL: nil,
            action: action, channel: channel
        )
        return AppUpdate(app: app, update: update, alsoReportedBy: [])
    }

    func testSavedHistoryPreservesLegacySuccessesAndRecordsVerifiedVersionsAndFailures() throws {
        let defaults = preferences()
        let old = Data(#"[{"name":"Old","version":"4.1","date":50}]"#.utf8)
        defaults.set(old, forKey: UpdateStore.Keys.recent)
        let store = UpdateStore(defaults: defaults)
        let date = Date(timeIntervalSinceReferenceDate: 120)
        store.recordInstall(row(), at: date, mode: .closedApps, installedVersion: "1.1.0")
        store.recordInstall(row(version: "1.2"), mode: .automatic, failure: "Network unavailable")

        let restored = UpdateStore(defaults: defaults)
        XCTAssertEqual(restored.updateHistory, store.updateHistory)
        XCTAssertEqual(restored.updateHistory.map(\.version), ["1.2", "1.1.0", "4.1"])
        XCTAssertEqual(restored.recentInstalls.map(\.version), ["1.1.0", "4.1"])
        let failed = try XCTUnwrap(restored.updateHistory.first?.details)
        XCTAssertEqual(failed.failure, "Network unavailable")
        XCTAssertEqual(failed.mode, .automatic)
        let success = try XCTUnwrap(restored.recentInstalls.first)
        XCTAssertEqual(success.date, date)
        XCTAssertEqual(success.details?.previousVersion, "1.0")
        XCTAssertEqual(success.details?.method, .sparkle)
        XCTAssertEqual(success.details?.mode, .closedApps)
        XCTAssertNil(restored.recentInstalls.last?.details)
    }

    func testBuildOnlyUpdateShowsTheInstalledBuild() {
        let store = UpdateStore(defaults: preferences())
        store.recordInstall(row(version: "1.0"), installedVersion: "1.0", installedBuild: "111")
        XCTAssertEqual(store.recentInstalls.first?.versionChange, "1.0 (build 100 → 111)")
    }

    func testHistoryIsBoundedAndNeverClaimsAHandoffWasInstalled() throws {
        let store = UpdateStore(defaults: preferences())
        for index in 0...UpdateStore.recentLimit { store.recordInstall(row(version: String(index))) }
        XCTAssertEqual(store.updateHistory.count, UpdateStore.recentLimit)
        XCTAssertEqual(store.updateHistory.last?.version, "1")
        XCTAssertEqual(store.recentInstalls.count, 5)

        let package = row(source: .homebrew, action: .pkgInstall(URL(string: "https://example.com/app.pkg")!))
        store.recordInstall(package)
        store.recordInstall(row(action: .launchApp))
        XCTAssertEqual(store.updateHistory.first?.version, String(UpdateStore.recentLimit))
        store.recordInstall(package, failure: "Package download failed")
        let entry = try XCTUnwrap(store.updateHistory.first)
        XCTAssertEqual(entry.details?.method, .package)
        XCTAssertEqual(store.recentInstalls.first?.version, String(UpdateStore.recentLimit))
        store.rows = [package]
        store.lastResult.updates = [package.update]
        XCTAssertEqual(store.retryTarget(for: entry), package)
        store.openedPackages.insert(package.id)
        XCTAssertNil(store.retryTarget(for: entry))
    }

    func testOnlyLatestMatchingFailureWithACurrentAnswerCanRetry() throws {
        let store = UpdateStore(defaults: preferences())
        let current = row()
        store.recordInstall(current, failure: "Download failed")
        let failure = try XCTUnwrap(store.updateHistory.first)
        XCTAssertNil(store.retryTarget(for: failure))
        for changed in [row(version: "1.2"), row(build: "111"), row(channel: "beta"),
                        row(source: .homebrew), row(action: .brewUpgrade(token: "other"))] {
            store.rows = [changed]
            store.lastResult.updates = [changed.update]
            XCTAssertNil(store.retryTarget(for: failure))
        }
        store.rows = [current]
        store.lastResult.updates = [current.update]
        store.isShowingSavedResults = true
        XCTAssertNil(store.retryTarget(for: failure))
        store.isShowingSavedResults = false
        XCTAssertEqual(store.retryTarget(for: failure), current)
        store.recordInstall(current, failure: "Try later")
        XCTAssertNil(store.retryTarget(for: failure))
        let latest = try XCTUnwrap(store.updateHistory.first)
        XCTAssertEqual(store.retryTarget(for: latest), current)
        store.recordInstall(current)
        XCTAssertNil(store.retryTarget(for: latest))
    }

    func testRetryIsExplicitUsesTheManualInstallerAndRespectsItsReservation() async throws {
        let refreshed = expectation(description: "Retried and rechecked")
        let current = row()
        let store = UpdateStore(defaults: preferences(), collect: { _, _, _ in
            refreshed.fulfill()
            return .init()
        }, installApp: { target, options, _ in
            XCTAssertEqual(target, current)
            XCTAssertTrue(options.mayQuitApp)
            return "Still unavailable"
        })
        store.rows = [current]
        store.lastResult.updates = [current.update]
        store.recordInstall(current, mode: .automatic, failure: "Download failed")
        let entry = try XCTUnwrap(store.updateHistory.first)
        XCTAssertTrue(store.runningActions.isEmpty)
        store.runningActions.insert("other")
        store.retryInstall(entry)
        XCTAssertEqual(store.runningActions, ["other"])
        store.runningActions = []
        store.retryInstall(entry)
        XCTAssertEqual(store.runningActions, [current.id])
        await fulfillment(of: [refreshed], timeout: 2)
        XCTAssertEqual(store.updateHistory.first?.details?.failure, "Still unavailable")
        XCTAssertEqual(store.updateHistory.first?.details?.mode, .manual)
        XCTAssertTrue(store.recentInstalls.isEmpty)
    }
}
