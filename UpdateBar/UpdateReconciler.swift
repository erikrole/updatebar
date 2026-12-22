import Foundation

/// Compares what the last check found with what is on disk now, without the network.
/// Apps that updated themselves drop off the list in a moment instead of at the next check.
enum UpdateReconciler {
    struct Outcome: Sendable {
        var apps: [InstalledApp]
        var result: CheckerResult
        var tools: [ToolUpdate]
        /// Something the last check knows nothing about: a new app, or a version it can't explain.
        var needsCheck: Bool
    }

    static func reconcile(
        apps previous: [InstalledApp], result: CheckerResult, tools: [ToolUpdate],
        scanned: [InstalledApp], isOutdated: (ToolUpdate) -> Bool = { _ in true }
    ) -> Outcome {
        let before = Dictionary(previous.map { ($0.bundleIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        var satisfied: Set<String> = []
        var needsCheck = false
        for app in scanned {
            let old = before[app.bundleIdentifier]
            if let old, old.hasSameVersion(as: app) { continue }
            // An app replaced by deleting and copying can be missing from one scan and back, updated, in the next.
            let installed = result.updates.filter { $0.bundleIdentifier == app.bundleIdentifier && $0.isInstalled(in: app) }
            satisfied.formUnion(installed.map(\.id))
            // New here, or moved to a version no source had announced (or back to an older one).
            if old == nil || installed.isEmpty { needsCheck = true }
        }
        var next = result
        next.updates.removeAll { satisfied.contains($0.id) }
        return Outcome(apps: scanned, result: next, tools: tools.filter(isOutdated), needsCheck: needsCheck)
    }

    /// Whether a formula still lacks its new version. A formula removed from the Cellar isn't outdated either.
    static func isOutdated(_ tool: ToolUpdate, cellars: [URL]) -> Bool {
        let manager = FileManager.default
        let folders = cellars.map { $0.appending(path: tool.name) }.filter { manager.fileExists(atPath: $0.path) }
        return !folders.isEmpty && !folders.contains { manager.fileExists(atPath: $0.appending(path: tool.latestVersion).path) }
    }
}
