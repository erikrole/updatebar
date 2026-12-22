import Foundation

/// One scan → check → resolve pass, including a follow-up when preferences change mid-fetch.
enum UpdateCheckCycle {
    /// Ordinary requests share a running check. Preference changes and completed
    /// installs request one more pass so an older in-flight snapshot cannot win.
    @MainActor
    static func checkNow(
        _ store: UpdateStore,
        refreshAfterCurrent: Bool = false,
        notify: Bool = true
    ) async {
        store.shouldNotifyForCheck = store.shouldNotifyForCheck || notify
        if let checkTask = store.checkTask {
            store.refreshRequested = store.refreshRequested || refreshAfterCurrent
            await checkTask.value
            return
        }
        store.isChecking = true
        let task = Task {
            var hasRepeated = false
            repeat {
                store.refreshRequested = false
                store.diskChanged = false
                let repositories = store.defaults.dictionary(forKey: UpdateStore.Keys.repositories) as? [String: String] ?? [:]
                var snapshot = await store.collect(store.betaApps, repositories, store.showsTools)
                // A setting changed during the fetch. Do not publish its obsolete result.
                guard !store.refreshRequested else { continue }
                // The scan came first and the network took a while. Don't announce, or install, what is already there.
                if store.diskChanged {
                    store.diskChanged = false
                    let current = await UpdateStore.reconciled(
                        apps: snapshot.apps, result: snapshot.result, tools: snapshot.tools, scanned: await store.scan()
                    )
                    guard !store.refreshRequested else { continue }
                    snapshot.apps = current.apps
                    snapshot.result = current.result
                    snapshot.tools = current.tools
                    if current.needsCheck, !hasRepeated { hasRepeated = true; store.refreshRequested = true }
                }
                publish(snapshot, to: store)
                if store.shouldNotifyForCheck { UpdateNotifier.notifyAboutNewUpdates(store) }
            } while store.refreshRequested
            store.shouldNotifyForCheck = false
            store.isChecking = false
            store.checkTask = nil
            AutomaticUpdates.run(store)
            // Once per network return, so a source that is simply down isn't asked in a loop.
            if store.retryAfterCheck {
                store.retryAfterCheck = false
                if store.failures.contains(where: { !$0.answered }) { Task { await store.checkNow() } }
            }
        }
        store.checkTask = task
        await task.value
    }

    @MainActor
    private static func publish(_ snapshot: UpdateStore.CheckSnapshot, to store: UpdateStore) {
        let result = snapshot.result.carryingForward(
            from: store.lastResult, previousApps: store.installedApps, apps: snapshot.apps, betaApps: store.betaApps
        )
        // The formula index didn't answer at all: keep what was known, minus what was upgraded since.
        if store.showsTools, snapshot.tools.isEmpty, snapshot.toolFailures.contains(where: { !$0.answered }) {
            let cellars = HomebrewPlatform.folders("Cellar")
            store.tools = store.tools.filter { cellars.isEmpty || UpdateReconciler.isOutdated($0, cellars: cellars) }
        } else {
            store.tools = snapshot.tools
        }
        store.generation += 1
        store.installedApps = snapshot.apps
        store.appCount = snapshot.apps.count
        store.lastResult = result
        store.failures = (snapshot.result.failures + snapshot.toolFailures)
            .sorted { ($0.source, $0.subject) < ($1.source, $1.subject) }
        store.lastChecked = Date()
        resolve(store)
        store.pruneAutomaticState()
        store.saveCheck()
    }

    @MainActor
    static func resolve(_ store: UpdateStore) {
        var rows = UpdateResolver.resolve(
            apps: store.installedApps,
            result: store.lastResult,
            ignoredApps: store.ignoredApps,
            skippedVersions: store.skippedVersions,
            snoozedUntil: store.snoozedUntil
        )
        // A check can finish while installs run. Their rows stay as they were until the installer lets go.
        let reserved = store.rows.filter { store.runningActions.contains($0.id) }
        if !reserved.isEmpty {
            let ids = Set(reserved.map(\.id))
            rows = (rows.filter { !ids.contains($0.id) } + reserved)
                .sorted { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }
        }
        store.rows = rows
        // Rows that left the list no longer need their package or handoff state.
        let live = Set(store.rows.map(\.id))
        store.openedPackages.formIntersection(live)
    }

    /// Reads just-installed apps back from disk and drops their updates.
    @MainActor
    static func settle(_ installed: [AppUpdate], in store: UpdateStore) {
        for row in installed {
            guard let now = AppScanner.readApp(at: row.app.url), now.bundleIdentifier == row.id,
                  let index = store.installedApps.firstIndex(where: { $0.bundleIdentifier == row.id }) else { continue }
            store.installedApps[index] = now
            store.lastResult.updates.removeAll { $0.bundleIdentifier == row.id && $0.isInstalled(in: now) }
        }
        store.generation += 1
        resolve(store)
    }

    static func collect(
        betaApps: Set<String>, repositories: [String: String], showsTools: Bool
    ) async -> UpdateStore.CheckSnapshot {
        let apps = await Task.detached(priority: .utility) { AppScanner().scan() }.value
        let checkers: [any UpdateChecker] = [
            AppStoreChecker(), SparkleChecker(betaApps: betaApps),
            HomebrewChecker(), GitHubChecker(repositories: repositories, responses: .shared),
        ]
        async let formulae = showsTools ? FormulaChecker().check() : (tools: [], failures: [])
        let combined = await withTaskGroup(of: CheckerResult.self) { group in
            for checker in checkers { group.addTask { await checker.check(apps) } }
            var combined = CheckerResult()
            for await result in group { combined.merge(result) }
            return combined
        }
        let toolResult = await formulae
        return UpdateStore.CheckSnapshot(
            apps: apps, result: combined, tools: toolResult.tools, toolFailures: toolResult.failures
        )
    }
}
