import XCTest
@testable import UpdateBar

private func app(
    _ id: String = "test.App", _ short: String? = "1.0", build: String? = nil, path: String? = nil
) -> InstalledApp {
    InstalledApp(bundleIdentifier: id, name: id, url: URL(filePath: path ?? "/tmp/none/\(id).app"),
                 shortVersion: short, buildVersion: build, sparkleFeedURL: nil, hasAppStoreReceipt: false)
}

private func update(
    _ id: String = "test.App", _ version: String = "1.1", comparable: String? = nil, source: UpdateSource = .homebrew,
    action: UpdateAction = .brewUpgrade(token: "app"), notes: String? = nil, channel: String? = nil
) -> AvailableUpdate {
    AvailableUpdate(bundleIdentifier: id, source: source, version: version, comparableVersion: comparable ?? version,
                    releaseDate: nil, releaseNotes: notes, releaseNotesURL: nil, downloadURL: nil, action: action, channel: channel)
}

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var number = 0
    var value: Int { lock.withLock { number } }
    @discardableResult func add() -> Int { lock.withLock { number += 1; return number } }
}

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

final class SmarterVersionTests: XCTestCase {
    func testCaskThatAppendsTheBuildIsTheInstalledRelease() {
        XCTAssertTrue(VersionComparator.isSameRelease("26.228.1122.0003", build: "26228.1122.0003", of: "26.228.1122"))
        XCTAssertFalse(VersionComparator.isSameRelease("26.228.1122.0004", build: "26228.1122.0003", of: "26.228.1122"))
        // The same digits by coincidence, in a different release.
        XCTAssertFalse(VersionComparator.isSameRelease("1.23", build: "123", of: "1.1"))
        XCTAssertFalse(VersionComparator.isSameRelease("2.0", build: nil, of: "1.0"))
        let one = app("com.microsoft.OneDrive", "26.228.1122", build: "26228.1122.0003", path: "/Applications/OneDrive.app")
        let cask = Cask(token: "onedrive", version: "26.228.1122.0003", appNames: ["OneDrive.app"], bundleIdentifiers: [one.id], isPackage: true)
        XCTAssertTrue(HomebrewChecker.evaluate([one], casks: [cask], installed: [:]).updates.isEmpty)
    }

    func testMajorUpgradesIgnoreYearsAndRapidReleases() {
        XCTAssertTrue(VersionComparator.isMajorUpgrade(from: "6.8", to: "7.0"))
        XCTAssertFalse(VersionComparator.isMajorUpgrade(from: "6.8", to: "6.9"))
        XCTAssertFalse(VersionComparator.isMajorUpgrade(from: "26.8.1", to: "27.1"))
        XCTAssertFalse(VersionComparator.isMajorUpgrade(from: "2025.1", to: "2026.1"))
        XCTAssertFalse(VersionComparator.isMajorUpgrade(from: "7.0", to: "6.0"))
    }

    func testSecurityFixesAreReadFromTheNotes() {
        XCTAssertTrue(update(notes: "Fixes CVE-2026-12345").mentionsSecurityFix)
        XCTAssertTrue(update(notes: "Includes important security fixes.").mentionsSecurityFix)
        XCTAssertTrue(update(notes: "Resolves a vulnerability in parsing").mentionsSecurityFix)
        XCTAssertFalse(update(notes: "New security settings page").mentionsSecurityFix)
        XCTAssertFalse(update(notes: "Adds a vulnerability scanner").mentionsSecurityFix)
        XCTAssertFalse(update(notes: "## 1.1\nNew icons.\n\n## 1.0\nFixes CVE-2020-12345").mentionsSecurityFix, "an older release's fix")
        XCTAssertTrue(update(notes: "## 1.1\nFixes CVE-2026-12345\n\n## 1.0\nNew icons.").mentionsSecurityFix)
        XCTAssertFalse(update(notes: nil).mentionsSecurityFix)
        // Feeds that append their history shouldn't mark today's release for an old fix.
        XCTAssertFalse(update(notes: String(repeating: "New icons. ", count: 300) + "CVE-2020-12345").mentionsSecurityFix)
    }
}

final class ReconcilerTests: XCTestCase {
    private func reconcile(_ before: [InstalledApp], _ updates: [AvailableUpdate], _ after: [InstalledApp]) -> UpdateReconciler.Outcome {
        UpdateReconciler.reconcile(apps: before, result: CheckerResult(updates: updates), tools: [], scanned: after)
    }

    func testAppThatUpdatedItselfLeavesTheListWithoutACheck() {
        let outcome = reconcile([app()], [update()], [app("test.App", "1.1")])
        XCTAssertTrue(outcome.result.updates.isEmpty)
        XCTAssertFalse(outcome.needsCheck)
        XCTAssertEqual(outcome.apps.first?.shortVersion, "1.1")
    }

    func testUnchangedAppKeepsItsUpdateEvenWhenVersionsLookEqual() {
        // A rebuild of the same readable version; its checker compared builds.
        let rebuilt = update(comparable: "101", source: .sparkle)
        let same = app("test.App", "1.1", build: "100")
        XCTAssertEqual(reconcile([same], [rebuilt], [same]).result.updates.count, 1)
        XCTAssertTrue(reconcile([same], [rebuilt], [app("test.App", "1.1", build: "101")]).result.updates.isEmpty)
    }

    func testAppBackAfterAMissedScanIsNotOfferedTheVersionItHas() {
        let outcome = reconcile([], [update()], [app("test.App", "1.1")])
        XCTAssertTrue(outcome.result.updates.isEmpty)
        XCTAssertTrue(outcome.needsCheck)
    }

    func testUnexplainedChangesAskForACheck() {
        XCTAssertTrue(reconcile([app()], [], [app(), app("test.New")]).needsCheck, "a new app")
        XCTAssertTrue(reconcile([app()], [], [app("test.App", "0.9")]).needsCheck, "a downgrade")
        let partway = reconcile([app()], [update("test.App", "2.0")], [app("test.App", "1.5")])
        XCTAssertTrue(partway.needsCheck)
        XCTAssertEqual(partway.result.updates.count, 1)
        XCTAssertFalse(reconcile([app(), app("test.Gone")], [], [app()]).needsCheck, "a removed app")
    }

    func testUpgradedAndRemovedToolsAreNoLongerOutdated() throws {
        let cellar = FileManager.default.temporaryDirectory.appending(path: "Cellar-\(UUID())")
        defer { try? FileManager.default.removeItem(at: cellar) }
        for folder in ["old/1.0", "new/1.0", "new/1.1"] {
            try FileManager.default.createDirectory(at: cellar.appending(path: folder), withIntermediateDirectories: true)
        }
        func tool(_ name: String) -> ToolUpdate {
            ToolUpdate(name: name, installedVersion: "1.0", latestVersion: "1.1", requested: true, summary: nil, homepage: nil)
        }
        XCTAssertTrue(UpdateReconciler.isOutdated(tool("old"), cellars: [cellar]))
        XCTAssertFalse(UpdateReconciler.isOutdated(tool("new"), cellars: [cellar]))
        XCTAssertFalse(UpdateReconciler.isOutdated(tool("gone"), cellars: [cellar]))
    }

    func testOnlyFoldersThatCanChangeAVersionAreRelevant() {
        for path in ["/Applications", "/Applications/Foo.app", "/Applications/Foo.app/Contents/", "/Applications/Adobe",
                     "/opt/homebrew/Cellar", "/opt/homebrew/Cellar/uv"] {
            XCTAssertTrue(AppFolderWatcher.isRelevant(path), path)
        }
        for path in ["/Applications/Foo.app/Contents/Resources", "/Applications/Foo.app/Contents/MacOS/x", "/opt/homebrew/Cellar/uv/1.0/bin"] {
            XCTAssertFalse(AppFolderWatcher.isRelevant(path), path)
        }
    }
}

final class CarryForwardTests: XCTestCase {
    private let failure = CheckFailure(source: .sparkle, subject: "App", message: "Offline", affected: ["test.App"])

    private func known(_ update: AvailableUpdate?) -> CheckerResult {
        var result = CheckerResult(updates: update.map { [$0] } ?? [])
        result.cover("test.App", by: .sparkle)
        return result
    }

    func testFailedFeedKeepsItsLastAnswer() {
        let merged = CheckerResult(failures: [failure]).carryingForward(
            from: known(update(source: .sparkle)), previousApps: [app()], apps: [app()])
        XCTAssertEqual(merged.updates.count, 1)
        XCTAssertTrue(merged.isCovered("test.App", by: .sparkle))
    }

    func testFailedFeedThatSaidCurrentStillOutranksHomebrew() {
        let fresh = CheckerResult(updates: [update()], failures: [failure])
        let merged = fresh.carryingForward(from: known(nil), previousApps: [app()], apps: [app()])
        let rows = UpdateResolver.resolve(apps: [app()], result: merged, ignoredApps: [], skippedVersions: [:])
        XCTAssertTrue(rows.isEmpty)
    }

    func testOldAnswersAreDroppedWhenInstalledExpiredOrNoLongerWanted() {
        let failed = CheckerResult(failures: [failure])
        let installed = failed.carryingForward(from: known(update(source: .sparkle)), previousApps: [app()], apps: [app("test.App", "1.1")])
        XCTAssertTrue(installed.updates.isEmpty)
        XCTAssertTrue(installed.isCovered("test.App", by: .sparkle))

        let beta = known(update(source: .sparkle, channel: "beta"))
        XCTAssertTrue(failed.carryingForward(from: beta, previousApps: [app()], apps: [app()]).updates.isEmpty)
        XCTAssertEqual(failed.carryingForward(from: beta, previousApps: [app()], apps: [app()], betaApps: ["test.App"]).updates.count, 1)

        let first = failed.carryingForward(from: known(update(source: .sparkle)), previousApps: [app()], apps: [app()])
        let later = Date().addingTimeInterval(CheckerResult.carryLimit + 60)
        XCTAssertTrue(failed.carryingForward(from: first, previousApps: [app()], apps: [app()], now: later).updates.isEmpty)
    }

    func testAnsweredWarningsAndOtherAppsCarryNothing() {
        var warning = failure
        warning.answered = true
        XCTAssertTrue(CheckerResult(failures: [warning]).carryingForward(
            from: known(update(source: .sparkle)), previousApps: [app()], apps: [app()]).updates.isEmpty)
        var other = failure
        other.affected = ["test.Other"]
        XCTAssertTrue(CheckerResult(failures: [other]).carryingForward(
            from: known(update(source: .sparkle)), previousApps: [app()], apps: [app()]).updates.isEmpty)
    }
}

final class GitHubResponsesTests: XCTestCase {
    private let url = URL(string: "https://api.github.com/repos/a/b/releases/latest")!

    func testReusesAnswersThenAsksAgain() async {
        let responses = GitHubResponses(), now = Date()
        await responses.record(Data("x".utf8), status: 200, for: url, remaining: 10, reset: nil, now: now)
        let reused = await responses.answer(for: url, now: now.addingTimeInterval(60))
        XCTAssertEqual(reused?.1, 200)
        let expired = await responses.answer(for: url, now: now.addingTimeInterval(GitHubResponses.lifetime + 1))
        XCTAssertNil(expired)
        await responses.record(Data(), status: 500, for: url, remaining: nil, reset: nil, now: now)
        let failed = await responses.answer(for: url, now: now)
        XCTAssertNil(failed)
    }

    func testSpentLimitIsNotAskedAgainUntilItResets() async {
        let responses = GitHubResponses(), now = Date()
        await responses.record(Data(), status: 403, for: url, remaining: 0, reset: now.addingTimeInterval(9_999_999), now: now)
        let limited = await responses.answer(for: url, now: now.addingTimeInterval(60))
        XCTAssertEqual(limited?.1, 403)
        let after = await responses.answer(for: url, now: now.addingTimeInterval(3601))
        XCTAssertNil(after, "never longer than an hour")
    }
}

final class AutomaticUpdatePolicyTests: XCTestCase {
    private func decide(
        _ update: AvailableUpdate = update(), from version: String = "1.0", inUse: Bool = false, owned: Bool = true,
        excluded: Bool = false, skipped: Bool = false, attempt: AutomaticAttempt? = nil, conditions: AutomaticUpdatePolicy.Conditions = .init()
    ) -> AutomaticUpdatePolicy.Decision {
        AutomaticUpdatePolicy.decide(
            AppUpdate(app: app("test.App", version), update: update, alsoReportedBy: []),
            isInUse: inUse, isOwned: owned, isExcluded: excluded, isSkippedInApp: skipped, attempt: attempt, conditions: conditions
        )
    }

    func testOnlyUnremarkableUpdatesInstallThemselves() {
        XCTAssertEqual(decide(), .install)
        XCTAssertEqual(decide(inUse: true), .hold(.inUse))
        XCTAssertEqual(decide(owned: false), .hold(.notYours))
        XCTAssertEqual(decide(excluded: true), .hold(.turnedOffForApp))
        XCTAssertEqual(decide(skipped: true), .hold(.skippedInApp))
        XCTAssertEqual(decide(update("test.App", "2.0")), .hold(.major))
        XCTAssertEqual(decide(update(channel: "beta")), .hold(.prerelease))
        XCTAssertEqual(decide(conditions: .init(isLowPower: true)), .hold(.conditions))
        XCTAssertEqual(decide(conditions: .init(isCostlyNetwork: true)), .hold(.conditions))
        for action in [UpdateAction.launchApp, .openAppStore, .pkgInstall(URL(string: "https://example.com/a.pkg")!)] {
            XCTAssertEqual(decide(update(action: action)), .hold(.needsAnotherApp))
        }
    }

    func testFailedTriesAreSpacedOutAndLimited() {
        let now = Date()
        XCTAssertEqual(decide(attempt: .init(version: "1.1", count: 1, date: now)), .hold(.alreadyTried))
        XCTAssertEqual(decide(attempt: .init(version: "1.1", count: 1, date: now.addingTimeInterval(-86400))), .install)
        XCTAssertEqual(decide(attempt: .init(version: "1.1", count: 3, date: now.addingTimeInterval(-86400))), .hold(.alreadyTried))
        XCTAssertEqual(decide(attempt: .init(version: "1.05", count: 3, date: now)), .install, "a newer version starts over")
    }

    func testHelpersInsideTheBundleCountAsOpen() {
        let target = app("test.App", path: "/tmp/none/Tool.app")
        XCTAssertTrue(OpenApps(identifiers: ["test.App"]).contains(target))
        XCTAssertTrue(OpenApps(paths: ["/tmp/none/Tool.app/Contents/Library/Helper.app/Contents/MacOS/Helper"]).contains(target)
            || OpenApps(paths: ["/private/tmp/none/Tool.app/Contents/Library/Helper.app/Contents/MacOS/Helper"]).contains(target))
        XCTAssertFalse(OpenApps(paths: ["/tmp/none/Tool.app.other/x", "/private/tmp/none/Tool.app.other/x"]).contains(target))
    }

    @MainActor
    func testVersionSkippedInTheAppsOwnUpdaterIsRespected() {
        let id = "UpdateBarTests.\(UUID())", defaults = UserDefaults(suiteName: id)!
        defer { UserDefaults.standard.removePersistentDomain(forName: id) }
        func skipped(_ version: String) -> Bool {
            AppEnvironment.isSkippedInApp(AppUpdate(
                app: app(id, "1.0", build: "100"),
                update: update(id, version, comparable: "110", source: .sparkle, action: .sparkleInstall), alsoReportedBy: []
            ))
        }
        XCTAssertFalse(skipped("1.1"))
        defaults.set("110", forKey: "SUSkippedVersion")
        XCTAssertTrue(skipped("1.1"))
        defaults.set("109", forKey: "SUSkippedVersion")
        XCTAssertFalse(skipped("1.1"))
    }

    func testBrewIndexIsRefreshedOnlyWhenItDisagreesWithTheApprovedVersion() async {
        for (before, after, updates, message) in [
            ("1.5,204", "1.5,204", 0, nil), ("1.4", "1.5", 1, nil), ("1.5.1", "2.0", 1, InstallOptions.versionChanged),
        ] as [(String, String, Int, String?)] {
            var events: [String] = []
            let outcome = await BrewAppInstaller.fetchApproved(
                "1.5", offered: { events.contains("update") ? after : before },
                updateIndex: { events.append("update"); return .success }, fetch: { events.append("fetch"); return .success }
            )
            XCTAssertEqual(events.filter { $0 == "update" }.count, updates)
            XCTAssertEqual(events.contains("fetch"), message == nil, "nothing else is downloaded")
            if case let .failure(reason) = outcome { XCTAssertEqual(reason, message) } else { XCTAssertNil(message) }
        }
    }

    func testBrokenTapDoesNotBlockACaskBrewCanSee() async {
        for (after, expected) in [("1.5", nil), ("1.4", "tap failed")] as [(String, String?)] {
            var updated = false
            let outcome = await BrewAppInstaller.fetchApproved(
                "1.5", offered: { updated ? after : "1.4" },
                updateIndex: { updated = true; return .failure("tap failed") }, fetch: { .success }
            )
            if case let .failure(reason) = outcome { XCTAssertEqual(reason, expected) } else { XCTAssertNil(expected) }
        }
    }

    @MainActor
    func testDownloadNewerThanTheApprovedVersionIsNotApproved() {
        XCTAssertTrue(DMGInstaller.isApproved(app("test.App", "1.5.0"), by: update("test.App", "1.5")))
        XCTAssertFalse(DMGInstaller.isApproved(app("test.App", "2.0"), by: update("test.App", "1.5")))
        XCTAssertTrue(DMGInstaller.isApproved(
            app("test.App", "26.228.1122", build: "26228.1122.0003"), by: update("test.App", "26.228.1122.0003")))
    }

    func testUnattendedBrewInstallLeavesAnOpenAppAlone() async {
        var events: [String] = []
        let message = await BrewAppInstaller.lifecycle(
            fetch: { .success }, isRunning: { true }, quit: { InstallOptions.appInUse },
            upgrade: { events.append("upgrade"); return .success }, relaunch: { events.append("relaunch"); return nil }
        )
        XCTAssertEqual(message, InstallOptions.appInUse)
        XCTAssertTrue(events.isEmpty)
    }
}

@MainActor
final class ProactiveStoreTests: XCTestCase {
    private func preferences(automatic: Bool = false) -> UserDefaults {
        let name = "UpdateBarTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defaults.set(false, forKey: "notificationsEnabled")
        defaults.set(automatic, forKey: "updatesAutomatically")
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return defaults
    }

    private func environment(open: Box<Set<String>> = Box([])) -> AppEnvironment {
        AppEnvironment(openApps: { OpenApps(identifiers: open.value) }, isOwned: { _ in true }, isSkippedInApp: { _ in false }, conditions: { .init() })
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for \(what)")
    }

    func testClosedAppsUpdateThemselvesOnceAndOpenOnesWaitForQuit() async throws {
        let open = Box<Set<String>>(["test.Open"]), disk = Box([app(), app("test.Open")])
        let updates = [update(), update("test.Open")]
        let installed = Box<[String]>([]), quits = Box<[Bool]>([])
        let store = UpdateStore(defaults: preferences(automatic: true), collect: { _, _, _ in
            let apps = disk.value
            return .init(apps: apps, result: CheckerResult(updates: updates.filter { update in
                apps.contains { $0.id == update.bundleIdentifier && $0.shortVersion == "1.0" }
            }))
        }, installApp: { row, options, _ in
            installed.value.append(row.id)
            quits.value.append(options.mayQuitApp)
            disk.value = disk.value.map { $0.id == row.id ? app(row.id, "1.1") : $0 }
            return nil
        })
        store.environment = environment(open: open)
        store.scan = { disk.value }
        store.readInstalledApp = { row in disk.value.first { $0.id == row.id } }
        store.settleDelay = .milliseconds(20)
        await store.checkNow(notify: false)
        try await wait("the closed app") { store.rows.map(\.id) == ["test.Open"] && store.runningActions.isEmpty }
        XCTAssertEqual(installed.value, ["test.App"])

        open.value = []
        store.applicationDidQuit("test.Open")
        try await wait("the app that quit") { store.rows.isEmpty && store.runningActions.isEmpty }
        XCTAssertEqual(installed.value, ["test.App", "test.Open"])
        XCTAssertEqual(quits.value, [false, false], "an automatic update may never quit an app")
    }

    func testNothingInstallsItselfUnlessTurnedOn() async throws {
        let installs = Calls()
        let store = UpdateStore(defaults: preferences(), collect: { _, _, _ in
            .init(apps: [app()], result: CheckerResult(updates: [update()]))
        }, installApp: { _, _, _ in installs.add(); return nil })
        store.environment = environment()
        store.settleDelay = .milliseconds(1)
        await store.checkNow(notify: false)
        store.applicationDidQuit("test.App")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(installs.value, 0)
    }

    func testUpdateOnQuitWorksOnItsOwnAndIncludesMajorVersions() async throws {
        let open = Box<Set<String>>(["test.App"]), installs = Calls()
        let defaults = preferences()
        let store = UpdateStore(defaults: defaults, collect: { _, _, _ in
            .init(apps: [app()], result: CheckerResult(updates: [update("test.App", "2.0")]))
        }, installApp: { _, options, _ in
            installs.add()
            return options.mayQuitApp || !options.isMajorApproved ? "not what was approved" : nil
        })
        store.readInstalledApp = { app($0.id, $0.update.version) }
        store.environment = environment(open: open)
        store.scan = { [app()] }
        store.settleDelay = .milliseconds(20)
        await store.checkNow(notify: false)
        let row = try XCTUnwrap(store.rows.first)
        store.setUpdateOnQuit(true, for: row)
        XCTAssertEqual(defaults.dictionary(forKey: "updatesOnQuit") as? [String: String], ["test.App": "2.0"])
        await store.checkNow(notify: false)
        XCTAssertEqual(installs.value, 0, "still open")
        open.value = []
        store.applicationDidQuit("test.App")
        try await wait("the install") { installs.value == 1 && store.runningActions.isEmpty }
        XCTAssertTrue(store.updatesOnQuit.isEmpty)
        XCTAssertNil(store.actionMessages["test.App"])
    }

    func testFailedAutomaticUpdateIsNotRepeatedByTheNextCheck() async throws {
        let installs = Calls(), checks = Calls()
        let store = UpdateStore(defaults: preferences(automatic: true), collect: { _, _, _ in
            checks.add()
            return .init(apps: [app()], result: CheckerResult(updates: [update()]))
        }, installApp: { _, _, _ in installs.add(); return "Download failed" })
        store.environment = environment()
        await store.checkNow(notify: false)
        try await wait("the follow-up check") { checks.value >= 2 && !store.isChecking && store.runningActions.isEmpty }
        await store.checkNow(notify: false)
        XCTAssertEqual(installs.value, 1)
        XCTAssertEqual(store.actionMessages["test.App"], "Download failed")
    }

    func testAppOpenedDuringItsDownloadIsPostponedWithoutAnError() async throws {
        let open = Box<Set<String>>([]), installs = Calls(), checks = Calls()
        let store = UpdateStore(defaults: preferences(automatic: true), collect: { _, _, _ in
            checks.add()
            return .init(apps: [app()], result: CheckerResult(updates: [update()]))
        }, installApp: { _, _, _ in installs.add(); open.value = ["test.App"]; return InstallOptions.appInUse })
        store.environment = environment(open: open)
        await store.checkNow(notify: false)
        try await wait("the follow-up check") { checks.value == 2 && !store.isChecking }
        XCTAssertEqual(installs.value, 1)
        XCTAssertTrue(store.failedActions.isEmpty)
        XCTAssertNil(store.banner)
        XCTAssertNil(store.automaticAttempts["test.App"], "the update itself was never tried")
    }

    private func bundle(_ version: String, in folder: URL) throws -> InstalledApp {
        let contents = folder.appending(path: "Own.app/Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "test.Own", "CFBundleName": "Own", "CFBundleShortVersionString": version]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
        return try XCTUnwrap(AppScanner.readApp(at: folder.appending(path: "Own.app")))
    }

    func testAppThatUpdatedItselfIsNeitherReplacedNorReported() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "UpdateBarTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = try bundle("1.0", in: folder)
        let installs = Calls(), checks = Calls()
        let store = UpdateStore(defaults: preferences(), collect: { _, _, _ in
            checks.add()
            return .init(apps: [old], result: CheckerResult(updates: checks.value == 1 ? [update("test.Own")] : []))
        }, installApp: { _, _, _ in installs.add(); return nil })
        await store.checkNow(notify: false)
        _ = try bundle("1.1", in: folder)
        store.updateAllInPlace()
        try await wait("the follow-up check") { checks.value == 2 && !store.isChecking }
        XCTAssertEqual(installs.value, 0)
        XCTAssertTrue(store.recentInstalls.isEmpty)
        XCTAssertTrue(store.failedActions.isEmpty)
    }

    func testUnattendedInstallsCarryTheApprovedVersion() async throws {
        let approved = Box<[String?]>([])
        let store = UpdateStore(defaults: preferences(automatic: true), collect: { _, _, _ in
            .init(apps: [app()], result: CheckerResult(updates: [update()]))
        }, installApp: { _, options, _ in
            approved.value.append(options.approvedUpdate?.version)
            return InstallOptions.versionChanged
        })
        store.environment = environment()
        await store.checkNow(notify: false)
        try await wait("the batch") { store.runningActions.isEmpty && !store.isChecking && !approved.value.isEmpty }
        XCTAssertEqual(approved.value, ["1.1"], "not again for the same version")
        XCTAssertTrue(store.failedActions.isEmpty)
        XCTAssertNil(store.banner)
    }

    func testQuitMarkCoversRoutineFollowUpsOnly() async throws {
        let offered = Box(update("test.App", "1.1"))
        let store = UpdateStore(defaults: preferences(), collect: { _, _, _ in
            .init(apps: [app()], result: CheckerResult(updates: [offered.value]))
        })
        store.environment = environment(open: Box(["test.App"]))
        await store.checkNow(notify: false)
        store.setUpdateOnQuit(true, for: try XCTUnwrap(store.rows.first))
        offered.value = update("test.App", "1.2")
        await store.checkNow(notify: false)
        XCTAssertTrue(store.isMarkedForQuit(try XCTUnwrap(store.rows.first)))
        offered.value = update("test.App", "2.0")
        await store.checkNow(notify: false)
        XCTAssertTrue(store.updatesOnQuit.isEmpty, "nobody approved a major version")
    }

    func testQuitMarkSurvivesTheAppBeingReopenedAndNeedsOwnership() async throws {
        let open = Box<Set<String>>([]), installs = Calls(), checks = Calls()
        let store = UpdateStore(defaults: preferences(automatic: true), collect: { _, _, _ in
            checks.add()
            return .init(apps: [app()], result: CheckerResult(updates: [update("test.App", "2.0")]))
        }, installApp: { _, _, _ in installs.add(); open.value = ["test.App"]; return InstallOptions.appInUse })
        store.environment = environment(open: open)
        store.environment.isOwned = { _ in false }
        await store.checkNow(notify: false)
        store.setUpdateOnQuit(true, for: try XCTUnwrap(store.rows.first))
        AutomaticUpdates.run(store)
        XCTAssertTrue(store.runningActions.isEmpty, "it would ask for a password")
        store.environment.isOwned = { _ in true }
        AutomaticUpdates.run(store)
        try await wait("the follow-up check") { checks.value == 2 && !store.isChecking && store.runningActions.isEmpty }
        XCTAssertEqual(installs.value, 1)
        XCTAssertEqual(store.updatesOnQuit, ["test.App": "2.0"])
    }

    func testShutdownWaitsOnlyForTheAppBeingReplaced() async throws {
        for replacing in [false, true] {
            let installed = Box<[String]>([]), finish = Box(false), replies = Calls(), checks = Calls()
            let store = UpdateStore(defaults: preferences(automatic: true), collect: { _, _, _ in
                checks.add()
                return .init(apps: [app(), app("test.Second")], result: CheckerResult(updates: [update(), update("test.Second")]))
            }, installApp: { row, options, _ in
                installed.value.append(row.id)
                if replacing { options.willReplace() }
                while !finish.value { try? await Task.sleep(for: .milliseconds(5)) }
                return nil
            })
            store.environment = environment()
            store.readInstalledApp = { app($0.id, $0.update.version) }
            XCTAssertNil(store.yieldToSystemQuit { }, "nothing is running")
            await store.checkNow(notify: false)
            try await wait("the first install") { installed.value.count == 1 && store.isReplacing == replacing }
            let reply = store.yieldToSystemQuit { replies.add() }
            XCTAssertEqual(reply, replacing ? .terminateLater : .terminateNow)
            XCTAssertTrue(store.isSystemQuitting())
            finish.value = true
            guard replacing else { XCTAssertTrue(store.automaticAttempts.isEmpty); continue }
            XCTAssertEqual(replies.value, 0)
            try await wait("the reply") { replies.value == 1 }
            XCTAssertEqual(installed.value.count, 1, "nothing starts after the app being replaced")
            XCTAssertEqual(checks.value, 1, "shutting down doesn't wait for the network")
            XCTAssertNil(store.automaticAttempts["test.Second"])
        }
    }

    func testBatchStartedByTheFollowUpCheckKeepsItsOwnState() async throws {
        let checks = Calls(), finish = Box(false), installed = Box<[String]>([]), approvedMajor = Box<[Bool]>([])
        let store = UpdateStore(defaults: preferences(automatic: true), collect: { _, _, _ in
            let id = checks.add() == 1 ? "test.App" : "test.Second"
            return .init(apps: [app(), app("test.Second")], result: CheckerResult(updates: [update(id)]))
        }, installApp: { row, options, _ in
            installed.value.append(row.id)
            approvedMajor.value.append(options.isMajorApproved)
            if row.id == "test.Second" { while !finish.value { try? await Task.sleep(for: .milliseconds(5)) } }
            return nil
        })
        store.environment = environment()
        store.readInstalledApp = { app($0.id, $0.update.version) }
        await store.checkNow(notify: false)
        try await wait("the second batch") { installed.value == ["test.App", "test.Second"] }
        // Let the first batch's task return from its check.
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(store.isUnattended)
        XCTAssertTrue(UpdateNotifier.takeUnannounced(store).apps.isEmpty, "it is being installed right now")
        XCTAssertEqual(store.yieldToSystemQuit { }, .terminateNow)
        XCTAssertEqual(approvedMajor.value, [false, false])
        finish.value = true
        try await wait("the end") { store.runningActions.isEmpty && !store.isChecking }
        XCTAssertFalse(store.isUnattended)
    }

    func testUserStartedInstallStillBlocksShutdown() async throws {
        let finish = Box(false)
        let store = UpdateStore(defaults: preferences(), collect: { _, _, _ in
            .init(apps: [app()], result: CheckerResult(updates: [update()]))
        }, installApp: { _, _, _ in
            while !finish.value { try? await Task.sleep(for: .milliseconds(5)) }
            return nil
        })
        store.readInstalledApp = { app($0.id, $0.update.version) }
        await store.checkNow(notify: false)
        store.updateAllInPlace()
        XCTAssertNil(store.yieldToSystemQuit { })
        finish.value = true
        try await wait("the install") { store.runningActions.isEmpty }
    }

    func testAppThatUpdatedDuringACheckIsNotPublished() async throws {
        let disk = Box([app()]), checks = Calls(), release = Box(false)
        let store = UpdateStore(defaults: preferences(), collect: { _, _, _ in
            let apps = disk.value
            checks.add()
            while !release.value { try? await Task.sleep(for: .milliseconds(5)) }
            return .init(apps: apps, result: CheckerResult(updates: [update()]))
        })
        store.scan = { disk.value }
        let check = Task { await store.checkNow(notify: false) }
        try await wait("the check") { checks.value == 1 }
        disk.value = [app("test.App", "1.1")]
        await store.reconcile()
        release.value = true
        await check.value
        XCTAssertTrue(store.rows.isEmpty)
        XCTAssertEqual(checks.value, 1)
    }

    func testUpdateThatFailsToInstallItselfIsAnnouncedLater() async throws {
        let store = UpdateStore(defaults: preferences(automatic: true), collect: { _, _, _ in
            .init(apps: [app(), app("test.Open")], result: CheckerResult(updates: [update(), update("test.Open")]))
        }, installApp: { _, _, _ in "Download failed" })
        store.environment = environment(open: Box(["test.Open"]))
        store.installedApps = [app(), app("test.Open")]
        store.lastResult = CheckerResult(updates: [update(), update("test.Open")])
        UpdateCheckCycle.resolve(store)
        XCTAssertEqual(UpdateNotifier.takeUnannounced(store).apps.map(\.id), ["test.Open"], "the other is about to install itself")
        XCTAssertTrue(UpdateNotifier.takeUnannounced(store).apps.isEmpty)
        store.recordAutomaticAttempt(try XCTUnwrap(store.rows.first { $0.id == "test.App" }))
        XCTAssertEqual(UpdateNotifier.takeUnannounced(store).apps.map(\.id), ["test.App"])
    }

    func testHelperClosingStartsTheWaitingUpdate() async throws {
        let paths = Box(["/tmp/none/test.App.app/Contents/Helper", "/private/tmp/none/test.App.app/Contents/Helper"]), installs = Calls()
        let store = UpdateStore(defaults: preferences(automatic: true), collect: { _, _, _ in
            .init(apps: [app()], result: CheckerResult(updates: [update()]))
        }, installApp: { _, _, _ in installs.add(); return nil })
        store.environment = environment()
        store.environment.openApps = { OpenApps(paths: paths.value) }
        store.scan = { [app()] }
        store.settleDelay = .milliseconds(10)
        store.readInstalledApp = { app($0.id, $0.update.version) }
        await store.checkNow(notify: false)
        store.runningAppsChanged()
        XCTAssertTrue(store.openApps.hasOnlyHelper(of: app()))
        XCTAssertEqual(installs.value, 0)
        paths.value = []
        store.runningAppsChanged()
        try await wait("the install") { installs.value == 1 && store.runningActions.isEmpty }
    }

    func testResultsSurviveARelaunch() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "UpdateBarTests-\(UUID())/last-check.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let archive = CheckArchive(fileURL: file)
        await archive.save(SavedCheck(
            date: Date(timeIntervalSinceNow: -3600), apps: [app(), app("test.Updated")],
            result: CheckerResult(updates: [update(source: .sparkle, action: .sparkleInstall), update("test.Updated")]), tools: [], failures: []
        ))
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)

        let reachedNetwork = Calls(), release = Box(false)
        let store = UpdateStore(defaults: preferences(), collect: { _, _, _ in
            reachedNetwork.add()
            while !release.value { try? await Task.sleep(for: .milliseconds(5)) }
            return .init(apps: [app()])
        })
        store.scan = { [app(), app("test.Updated", "1.1")] }
        store.start(archive: archive)
        try await wait("the first check") { reachedNetwork.value == 1 }
        XCTAssertEqual(store.rows.map(\.id), ["test.App"], "shown before the network answered, without the app that updated itself")
        XCTAssertTrue(store.isChecking)
        release.value = true
        try await wait("the check") { !store.isChecking }
        XCTAssertTrue(store.rows.isEmpty)
    }

    func testUnreadableArchiveIsIgnored() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "UpdateBarTests-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("{\"schema\": 0}".utf8).write(to: file)
        let loaded = await CheckArchive(fileURL: file).load()
        XCTAssertNil(loaded)
    }

    func testReconcileUsesTheNetworkOnlyForSurprises() async throws {
        let checks = Calls(), disk = Box([app()])
        let store = UpdateStore(defaults: preferences(), collect: { _, _, _ in
            checks.add()
            let apps = disk.value
            return .init(apps: apps, result: CheckerResult(updates: apps.first?.shortVersion == "1.0" ? [update()] : []))
        })
        store.scan = { disk.value }
        await store.checkNow(notify: false)
        await store.reconcile()
        XCTAssertEqual(store.rows.count, 1)
        disk.value = [app("test.App", "1.1")]
        await store.reconcile()
        XCTAssertTrue(store.rows.isEmpty)
        XCTAssertEqual(checks.value, 1)
        disk.value.append(app("test.New"))
        await store.reconcile()
        XCTAssertEqual(checks.value, 2)
    }

    func testNetworkReturnRetriesOnlyIncompleteOrOverdueChecks() async throws {
        let checks = Calls(), failing = Box(true)
        let store = UpdateStore(defaults: preferences(), collect: { _, _, _ in
            checks.add()
            return .init(result: CheckerResult(failures: failing.value ? [.init(source: .sparkle, subject: "App", message: "Offline")] : []))
        })
        await store.checkNow(notify: false)
        failing.value = false
        store.networkReturned()
        try await wait("the retry") { checks.value == 2 && !store.isChecking }
        store.networkReturned()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(checks.value, 2)
        store.networkReturned(now: Date().addingTimeInterval(7 * 3600))
        try await wait("the overdue check") { checks.value == 3 }
    }

    func testNetworkWatcherReportsOnlyARealReturn() {
        let watcher = NetworkWatcher(), returns = Calls()
        watcher.onReturn = { returns.add() }
        watcher.update(online: true, costly: false)
        watcher.update(online: true, costly: true)
        XCTAssertEqual(returns.value, 0)
        XCTAssertTrue(watcher.isCostly)
        watcher.update(online: false, costly: false)
        watcher.update(online: true, costly: false)
        XCTAssertEqual(returns.value, 1)
    }

    func testInstallerThatChangedNothingIsReported() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "UpdateBarTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let bundle = folder.appending(path: "Same.app/Contents")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "test.Same", "CFBundleName": "Same", "CFBundleShortVersionString": "1.0"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: bundle.appending(path: "Info.plist"))
        let same = try XCTUnwrap(AppScanner.readApp(at: folder.appending(path: "Same.app")))
        let checks = Calls()
        let store = UpdateStore(defaults: preferences(), collect: { _, _, _ in
            checks.add()
            return .init(apps: [same], result: CheckerResult(updates: [update("test.Same")]))
        }, installApp: { _, _, _ in nil })
        await store.checkNow(notify: false)
        store.updateAllInPlace()
        try await wait("the follow-up check") { checks.value == 2 && !store.isChecking }
        XCTAssertEqual(store.actionMessages["test.Same"], "The installer finished, but Same is still 1.0.")
        XCTAssertTrue(store.recentInstalls.isEmpty)
    }
}

@MainActor
final class ArchiveDownloadsTests: XCTestCase {
    private func url(_ name: String) -> URL { URL(string: "https://example.com/\(name)")! }

    private func file() throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: "UpdateBarTests-\(UUID())")
        try Data().write(to: file)
        return file
    }

    func testInstallerJoinsTheDownloadAlreadyUnderWay() async throws {
        let fetches = Calls(), result = try file()
        defer { try? FileManager.default.removeItem(at: result) }
        let downloads = ArchiveDownloads { url, progress in
            fetches.add()
            try await Task.sleep(for: .milliseconds(30))
            progress(1)
            return (result, URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
        }
        downloads.prefetch(url("a")) { _ in }
        downloads.prefetch(url("a")) { _ in }
        let got = try await downloads.download(url("a")) { _ in }
        XCTAssertEqual(got.0, result)
        XCTAssertEqual(fetches.value, 1)
    }

    func testLimitsDownloadsAheadButNeverTheOneBeingInstalled() async throws {
        let running = Box(0), most = Box(0), release = Box(false), result = try file()
        defer { try? FileManager.default.removeItem(at: result) }
        let downloads = ArchiveDownloads(limit: 2) { url, _ in
            running.value += 1
            most.value = max(most.value, running.value)
            defer { running.value -= 1 }
            if url.lastPathComponent != "urgent" { while !release.value { try await Task.sleep(for: .milliseconds(5)) } }
            return (result, URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
        }
        for name in ["a", "b", "c", "urgent"] { downloads.prefetch(url(name)) { _ in } }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(most.value, 2)
        _ = try await downloads.download(url("urgent")) { _ in }
        release.value = true
        for name in ["a", "b", "c"] { _ = try await downloads.download(url(name)) { _ in } }
    }

    func testFailedDownloadAheadIsTriedAgainWhenItsTurnComes() async throws {
        for failsWithError in [true, false] {
            let fetches = Calls(), bad = try file(), good = try file()
            defer { try? FileManager.default.removeItem(at: good) }
            let downloads = ArchiveDownloads { url, _ in
                let first = fetches.add() == 1
                if first, failsWithError { throw URLError(.networkConnectionLost) }
                return (first ? bad : good, HTTPURLResponse(url: url, statusCode: first ? 503 : 200, httpVersion: nil, headerFields: nil)!)
            }
            downloads.prefetch(url("a")) { _ in }
            try await Task.sleep(for: .milliseconds(30))
            let got = try await downloads.download(url("a")) { _ in }
            XCTAssertEqual(got.0, good)
            if failsWithError { try? FileManager.default.removeItem(at: bad) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: bad.path))
        }
    }

    func testFinishedDownloadsCountTowardsTheLimit() async throws {
        let fetches = Calls(), result = try file()
        defer { try? FileManager.default.removeItem(at: result) }
        let downloads = ArchiveDownloads(limit: 2) { url, _ in
            fetches.add()
            return (result, URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
        }
        for name in ["a", "b", "c"] { downloads.prefetch(url(name)) { _ in } }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(fetches.value, 2)
        _ = try await downloads.download(url("a")) { _ in }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(fetches.value, 3)
    }

    func testDiscardedDownloadsLeaveNoFile() async throws {
        let result = try file()
        let downloads = ArchiveDownloads { url, _ in
            (result, URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
        }
        downloads.prefetch(url("a")) { _ in }
        try await Task.sleep(for: .milliseconds(30))
        downloads.discard([url("a")])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.path))
    }
}

extension ProactiveStoreTests {
    func testOneTimeBatchNeverEnablesAutomationOrQuitsApps() async throws {
        let ids = ["Closed", "Excluded", "Open", "Major", "Beta", "Package", "Helper", "Settling"]
        let apps = ids.map { app($0) }
        let updates = [update("Closed"), update("Excluded"), update("Open"), update("Major", "2.0"),
                       update("Beta", channel: "beta"), update("Package", action: .pkgInstall(URL(filePath: "/tmp/test.pkg"))),
                       update("Helper"), update("Settling")]
        let defaults = preferences()
        let checks = Calls()
        var requests: [String] = []
        let store = UpdateStore(defaults: defaults, collect: { _, _, _ in
            checks.add()
            return .init(apps: apps, result: CheckerResult(updates: updates))
        }, installApp: { row, options, _ in
            XCTAssertFalse(options.mayQuitApp)
            XCTAssertFalse(options.isMajorApproved)
            XCTAssertEqual(options.approvedUpdate, row.update)
            requests.append(row.id)
            return nil
        })
        store.environment = environment()
        store.environment.openApps = {
            OpenApps(identifiers: ["Open"], paths: [app("Helper").url.resolvingSymlinksInPath().path + "/Contents/Helper"])
        }
        store.readInstalledApp = { app($0.id, $0.update.version) }
        store.runningAppsChanged()
        store.setAutomaticUpdates(false, for: "Excluded")
        store.settling["Settling"] = UUID()
        await store.checkNow(notify: false)
        XCTAssertEqual(store.closedAppCount, 1)
        store.updateClosedApps()
        store.updateClosedApps()
        XCTAssertEqual(store.runningActions, ["Closed"])
        try await wait("closed batch recheck") { checks.value == 2 && !store.isChecking }
        XCTAssertEqual(requests, ["Closed"])
        XCTAssertFalse(store.updatesAutomatically)
        XCTAssertFalse(defaults.bool(forKey: UpdateStore.Keys.automatic))
        XCTAssertTrue(store.automaticAttempts.isEmpty)
        XCTAssertEqual(store.updateHistory.first?.details?.mode, .closedApps)
    }

    func testExclusionsApplyBeforeFirstAutomaticInstall() async throws {
        let defaults = preferences()
        let checks = Calls()
        var requests: [String] = []
        let store = UpdateStore(defaults: defaults, collect: { _, _, _ in
            let active = checks.add() == 1
            return .init(apps: [app(), app("Other")], result: CheckerResult(updates: active ? [update(), update("Other")] : [update()]))
        }, installApp: { row, _, _ in requests.append(row.id); return nil })
        store.environment = environment()
        store.readInstalledApp = { app($0.id, $0.update.version) }
        await store.checkNow(notify: false)
        let excluded = Set(["test.App"])
        let preview = store.readyRows.filter {
            AutomaticUpdates.decision(for: $0, open: store.openApps, store: store, excluding: excluded) == .install
        }
        XCTAssertEqual(preview.map(\.id), ["Other"])
        XCTAssertFalse(store.updatesAutomatically)
        XCTAssertTrue(store.automaticExclusions.isEmpty)
        XCTAssertTrue(requests.isEmpty)
        store.enableAutomaticUpdates(excluding: excluded)
        XCTAssertEqual(store.runningActions, ["Other"])
        try await wait("the first automatic batch") { checks.value == 2 && !store.isChecking }
        XCTAssertEqual(requests, ["Other"])
        XCTAssertEqual(UpdateStore(defaults: defaults).automaticExclusions, excluded)
    }

    func testPauseAppliesBetweenInstallsAndSurvivesRelaunch() async throws {
        let defaults = preferences(automatic: true), checks = Calls()
        let snapshot = UpdateStore.CheckSnapshot(apps: [app("First"), app("Second")],
                                                  result: CheckerResult(updates: [update("First"), update("Second")]))
        var requests: [String] = []
        let finish = Box(false)
        let store = UpdateStore(defaults: defaults, collect: { _, _, _ in
            checks.add()
            return snapshot
        }, installApp: { row, _, _ in
            requests.append(row.id)
            while !finish.value { await Task.yield() }
            return nil
        })
        store.environment = environment()
        store.readInstalledApp = { app($0.id, $0.update.version) }
        await store.checkNow(notify: false)
        try await wait("first app started") { !requests.isEmpty }
        store.pauseAutomaticUpdates(until: .distantFuture)
        finish.value = true
        try await wait("the paused batch") { checks.value == 2 && !store.isChecking }
        XCTAssertEqual(requests, ["First"])
        XCTAssertNil(store.automaticAttempts["Second"])
        XCTAssertEqual(store.updateHistory.map(\.name), ["First"])

        let restored = UpdateStore(defaults: defaults, collect: { _, _, _ in
            checks.add()
            return snapshot
        }, installApp: { row, _, _ in requests.append(row.id); return "Offline" })
        restored.environment = environment()
        XCTAssertEqual(restored.automaticPauseUntil, .distantFuture)
        await restored.checkNow(notify: false)
        let second = try XCTUnwrap(restored.rows.first { $0.id == "Second" })
        restored.setUpdateOnQuit(true, for: second)
        XCTAssertTrue(restored.runningActions.isEmpty)
        restored.resumeAutomaticUpdates()
        try await wait("scheduled update after resume") { checks.value == 4 && !restored.isChecking }
        XCTAssertEqual(requests, ["First", "Second"])
        XCTAssertNil(defaults.object(forKey: UpdateStore.Keys.automaticPauseUntil))
        XCTAssertEqual(restored.updateHistory.first?.details?.mode, .onQuit)
    }

    func testPauseChoicesAndExpiration() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1)))
        XCTAssertEqual(AutomaticPause.hour.deadline(from: now), now.addingTimeInterval(3600))
        let tomorrow = AutomaticPause.tomorrow.deadline(from: now, calendar: calendar)
        XCTAssertEqual(calendar.component(.day, from: tomorrow), 9)
        XCTAssertEqual(calendar.component(.hour, from: tomorrow), 0)
        XCTAssertEqual(AutomaticPause.indefinitely.deadline(), .distantFuture)
        let defaults = preferences()
        defaults.set(Date.distantPast, forKey: UpdateStore.Keys.automaticPauseUntil)
        let store = UpdateStore(defaults: defaults)
        XCTAssertNil(store.automaticPauseUntil)
        store.pauseAutomaticUpdates(until: Date(timeIntervalSinceNow: 3600))
        XCTAssertNotNil(UpdateStore(defaults: defaults).automaticPauseUntil)
        store.pauseAutomaticUpdates(until: Date.distantPast)
        try await wait("automatic resume") { store.automaticPauseUntil == nil }
        XCTAssertNil(defaults.object(forKey: UpdateStore.Keys.automaticPauseUntil))
    }

    func testSavedAnswersWaitForFreshConfirmationEvenOnQuit() async throws {
        let checks = Calls(), installs = Calls()
        let failure = CheckFailure(source: .homebrew, subject: "Homebrew", message: "Offline")
        let store = UpdateStore(defaults: preferences(automatic: true), collect: { _, _, _ in
            switch checks.add() {
            case 1: return .init(apps: [app()], result: CheckerResult(failures: [failure]))
            case 2: return .init(apps: [app()], result: CheckerResult(updates: [update()]))
            default: return .init(apps: [app("test.App", "1.1")])
            }
        }, installApp: { _, _, _ in installs.add(); return nil })
        store.environment = environment()
        store.readInstalledApp = { app($0.id, $0.update.version) }
        store.installedApps = [app()]
        store.lastResult = CheckerResult(updates: [update()])
        store.isShowingSavedResults = true
        UpdateCheckCycle.resolve(store)
        store.setUpdateOnQuit(true, for: try XCTUnwrap(store.rows.first))
        XCTAssertTrue(store.runningActions.isEmpty)
        await store.checkNow(notify: false)
        XCTAssertEqual(store.rows.count, 1)
        XCTAssertEqual(store.closedAppCount, 0)
        XCTAssertTrue(store.runningActions.isEmpty)
        XCTAssertTrue(store.automaticAttempts.isEmpty)
        XCTAssertEqual(UpdateNotifier.takeUnannounced(store).apps.count, 1)
        await store.checkNow(notify: false)
        try await wait("confirmed install") { checks.value == 3 && !store.isChecking }
        XCTAssertEqual(installs.value, 1)
    }

    func testWrongReadbackIsAFailureAndRetryStateIsDurable() async throws {
        let defaults = preferences(automatic: true), checks = Calls()
        let store = UpdateStore(defaults: defaults, collect: { _, _, _ in
            checks.add()
            return .init(apps: [app()], result: CheckerResult(updates: [update("test.App", "1.5")]))
        }, installApp: { _, _, _ in nil })
        store.environment = environment()
        store.readInstalledApp = { app($0.id, "1.4") }
        await store.checkNow(notify: false)
        try await wait("verification failure") { checks.value == 2 && !store.isChecking }
        XCTAssertTrue(store.failedActions.contains("test.App"))
        XCTAssertTrue(store.recentInstalls.isEmpty)
        let restored = UpdateStore(defaults: defaults)
        XCTAssertTrue(restored.updateHistory.first?.details?.failure?.contains("1.4") == true)
        let attempt = try XCTUnwrap(restored.automaticAttempts["test.App"])
        XCTAssertTrue(attempt.retryMessage.contains("Will retry"))
        let row = try XCTUnwrap(store.rows.first)
        restored.recordAutomaticAttempt(row)
        restored.recordAutomaticAttempt(row)
        XCTAssertTrue(restored.automaticAttempts[row.id]?.retryMessage.contains("Needs your attention") == true)
    }
}
