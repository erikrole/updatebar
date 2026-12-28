import Foundation

extension UpdateStore {
    /// A restored or carried update is useful to show, but cannot authorize an unattended install.
    /// Use the app checkers' failures only. A formula index warning is unrelated to casks.
    func hasFreshAnswer(for row: AppUpdate, now: Date = Date()) -> Bool {
        guard !isShowingSavedResults, !lastResult.isSavedAnswer(row.id, by: row.update.source) else { return false }
        if let lastChecked, now.timeIntervalSince(lastChecked) > TimeInterval(checkIntervalHours * 3600) { return false }
        // A reserved row can outlive its source's authority while another check finishes.
        let candidates = lastResult.updates.filter { $0.bundleIdentifier == row.id }
        return candidates.contains(row.update)
            && lastResult.decidingSource(for: row.id, among: candidates) == row.update.source
    }
}

/// One entry per scanned app, including those without a visible update in the menu.
struct CheckCoverage: Identifiable, Sendable {
    enum Status: CaseIterable, Sendable {
        case update, hint, saved, waiting, noSource, current
    }

    enum Hidden: Equatable, Sendable {
        case ignored, skipped, snoozed(until: Date)
    }

    let app: InstalledApp
    let source: UpdateSource?
    let availableVersion: String?
    let isHint: Bool
    let status: Status
    let hidden: Hidden?
    var id: String { app.id }

    static func entries(
        apps: [InstalledApp], result: CheckerResult, isShowingSavedResults: Bool = false,
        ignoredApps: Set<String> = [], skippedVersions: [String: String] = [:],
        snoozedUntil: [String: Date] = [:], now: Date = Date()
    ) -> [CheckCoverage] {
        let byApp = Dictionary(grouping: result.updates, by: \.bundleIdentifier)
        return apps.map { app in
            let id = app.id
            let candidates = byApp[id] ?? []
            let answeringSource = result.decidingSource(for: id, among: candidates)
            let version = candidates.first { $0.source == answeringSource }?.version
            let isHint = answeringSource.map { !result.isCovered(id, by: $0) } ?? false

            let status: Status
            var source = answeringSource
            if let answeringSource {
                if isShowingSavedResults || result.isSavedAnswer(id, by: answeringSource) {
                    status = .saved
                } else if isHint {
                    status = .hint
                } else {
                    status = version == nil ? .current : .update
                }
            } else {
                // An unanswered lookup is different from a scan that found no source.
                source = result.failures.lazy.filter {
                    !$0.answered && ($0.affected.isEmpty || $0.affected.contains(id))
                }.map(\.source).min()
                status = source == nil ? .noSource : .waiting
            }

            let hidden: Hidden?
            if ignoredApps.contains(id) {
                hidden = .ignored
            } else if let until = snoozedUntil[id], until > now {
                hidden = .snoozed(until: until)
            } else if let version, skippedVersions[id] == version {
                hidden = .skipped
            } else {
                hidden = nil
            }
            return CheckCoverage(app: app, source: source, availableVersion: version, isHint: isHint,
                                 status: status, hidden: hidden)
        }.sorted { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }
    }
}
