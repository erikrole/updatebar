import XCTest
@testable import UpdateBar

final class CheckCoverageTests: XCTestCase {
    private func app(_ id: String) -> InstalledApp {
        InstalledApp(bundleIdentifier: id, name: id, url: URL(filePath: "/tmp/\(id).app"),
                     shortVersion: "1.0", buildVersion: nil, sparkleFeedURL: nil, hasAppStoreReceipt: false)
    }

    private func update(_ id: String, _ source: UpdateSource = .homebrew) -> AvailableUpdate {
        AvailableUpdate(bundleIdentifier: id, source: source, version: "1.1", comparableVersion: "1.1",
                        releaseDate: nil, releaseNotes: nil, releaseNotesURL: nil, downloadURL: nil,
                        action: source == .sparkle ? .sparkleInstall : .brewUpgrade(token: "fixture"))
    }

    func testCoverageUsesTheSameAnswerAsTheMenuAndSeparatesUnmatchedAppsFromFailures() throws {
        let apps = ["Current", "Hint", "Outdated", "Unknown", "Waiting"].map(app)
        let failure = CheckFailure(source: .appStore, subject: "App Store", message: "Offline", affected: ["Waiting"])
        let result = CheckerResult(
            updates: [update("Current"), update("Hint"), update("Outdated"), update("Outdated", .sparkle)],
            covered: [.sparkle: ["Current", "Outdated"], .homebrew: ["Outdated"]], failures: [failure]
        )
        let entries = CheckCoverage.entries(apps: apps, result: result)
        XCTAssertEqual(entries.map(\.status), [.current, .hint, .update, .noSource, .waiting])
        XCTAssertEqual(entries.map(\.source), [.sparkle, .homebrew, .sparkle, nil, .appStore])
        XCTAssertNil(entries[0].availableVersion, "A current feed vetoes a fallback hint")
        XCTAssertTrue(entries[1].isHint)
        let rows = UpdateResolver.resolve(apps: apps, result: result, ignoredApps: [], skippedVersions: [:])
        XCTAssertEqual(rows.map(\.id), entries.filter { $0.availableVersion != nil }.map(\.id))
        for row in rows {
            let entry = try XCTUnwrap(entries.first { $0.id == row.id })
            XCTAssertEqual(entry.source, row.update.source)
            XCTAssertEqual(entry.availableVersion, row.update.version)
        }
    }

    func testHiddenVersionsAppearWithTheCorrectReasonOnlyWhileThePreferenceApplies() {
        let now = Date(timeIntervalSince1970: 1_000)
        let until = now.addingTimeInterval(60)
        let ids = ["Expired", "Ignored", "Newer", "Skipped", "Snoozed"]
        let result = CheckerResult(updates: ids.map { update($0) }, covered: [.homebrew: Set(ids)])
        let entries = CheckCoverage.entries(
            apps: ids.map(app), result: result, ignoredApps: ["Ignored"],
            skippedVersions: ["Newer": "1.0", "Skipped": "1.1"], snoozedUntil: ["Expired": now, "Snoozed": until], now: now
        )
        XCTAssertEqual(entries.map(\.hidden), [nil, .ignored, nil, .skipped, .snoozed(until: until)])
        XCTAssertTrue(entries.allSatisfy { $0.status == .update })
    }

    func testSavedCurrentAnswerStillVetoesAFreshHint() throws {
        let apps = [app("Current")]
        let failure = CheckFailure(source: .sparkle, subject: "Current", message: "Offline", affected: ["Current"])
        let result = CheckerResult(updates: [update("Current")], failures: [failure]).carryingForward(
            from: CheckerResult(covered: [.sparkle: ["Current"]]), previousApps: apps, apps: apps
        )
        let entry = try XCTUnwrap(CheckCoverage.entries(apps: apps, result: result).first)
        XCTAssertEqual(entry.status, .saved)
        XCTAssertEqual(entry.source, .sparkle)
        XCTAssertNil(entry.availableVersion)
    }

    @MainActor
    func testOverdueOrSupersededUpdatesCannotStartFromTheQueue() throws {
        let suite = "CheckCoverageTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UpdateStore(defaults: defaults)
        let time = Date(timeIntervalSince1970: 1_000_000)
        store.lastChecked = time
        let item = update("Queued")
        let row = AppUpdate(app: app("Queued"), update: item, alsoReportedBy: [])
        store.lastResult = CheckerResult(updates: [item])
        XCTAssertTrue(store.hasFreshAnswer(for: row, now: time))
        XCTAssertFalse(store.hasFreshAnswer(for: row, now: time.addingTimeInterval(7 * 3600)))
        store.lastResult.cover(row.id, by: .sparkle)
        XCTAssertFalse(store.hasFreshAnswer(for: row, now: time), "A new current Sparkle answer vetoes the cask")
    }

    @MainActor
    func testOnlyTheAffectedAppAndSourceWaitForFreshConfirmation() throws {
        let suite = "CheckCoverageTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UpdateStore(defaults: defaults)
        let apps = [app("First"), app("Second"), app("Third")]
        let updates = [update("First"), update("Second"), update("Third", .sparkle)]
        let fresh = CheckerResult(updates: updates)
        let rows = UpdateResolver.resolve(apps: apps, result: fresh, ignoredApps: [], skippedVersions: [:])
        store.lastResult = fresh
        store.isShowingSavedResults = true
        XCTAssertTrue(rows.allSatisfy { !store.hasFreshAnswer(for: $0) })
        XCTAssertTrue(CheckCoverage.entries(apps: apps, result: fresh, isShowingSavedResults: true)
            .allSatisfy { $0.status == .saved })

        store.isShowingSavedResults = false
        store.failures = [CheckFailure(source: .homebrew, subject: "Command-line tools", message: "Offline")]
        XCTAssertTrue(rows.allSatisfy { store.hasFreshAnswer(for: $0) })

        let warning = CheckFailure(source: .homebrew, subject: "Homebrew", message: "Using cache", answered: true)
        store.lastResult.failures = [warning]
        XCTAssertEqual(rows.map { store.hasFreshAnswer(for: $0) }, [false, false, true])
        XCTAssertEqual(CheckCoverage.entries(apps: apps, result: store.lastResult).map(\.status), [.saved, .saved, .hint])

        let failure = CheckFailure(source: .homebrew, subject: "First", message: "Offline", affected: ["First"])
        store.lastResult = CheckerResult(updates: Array(updates.dropFirst()), failures: [failure])
            .carryingForward(from: fresh, previousApps: apps, apps: apps)
        XCTAssertEqual(rows.map { store.hasFreshAnswer(for: $0) }, [false, true, true])
        store.lastResult.failures = [] // the carried marker alone must keep the row on hold
        XCTAssertEqual(rows.map { store.hasFreshAnswer(for: $0) }, [false, true, true])
        store.lastResult = CheckerResult()
        XCTAssertTrue(rows.allSatisfy { !store.hasFreshAnswer(for: $0) }, "Withdrawn results cannot authorize a retry")
    }
}
