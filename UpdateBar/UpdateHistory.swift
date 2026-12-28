import Foundation

/// How the install was requested, independently of which installer handled it.
enum InstallMode: String, Codable, Sendable {
    case manual, automatic, closedApps, onQuit

    var label: String {
        switch self {
        case .manual: "Manual"
        case .automatic: "Automatic"
        case .closedApps: "Update Closed Apps"
        case .onQuit: "On quit"
        }
    }
}

extension UpdateStore {
    struct RecentInstall: Codable, Equatable, Identifiable, Sendable {
        let name: String
        let version: String
        let date: Date
        /// Older versions saved only the name, installed version and date of successes.
        var details: Details?
        var id: String { details?.id.uuidString ?? "\(name)|\(version)|\(date.timeIntervalSince1970)" }

        /// Some Sparkle feeds advance the build without changing the version shown in Finder.
        var versionChange: String {
            guard let details else { return version }
            let targetBuild = details.failure == nil ? details.installedBuild : details.comparableVersion
            if details.previousVersion == version, let previous = details.previousBuild,
               let targetBuild, previous != targetBuild {
                return "\(version) (build \(previous) → \(targetBuild))"
            }
            return "\(details.previousVersion) → \(version)"
        }

        struct Details: Codable, Equatable, Sendable {
            var id = UUID()
            let bundleIdentifier: String
            let previousVersion: String
            let previousBuild: String?
            let installedBuild: String?
            let comparableVersion: String
            let source: UpdateSource
            let channel: String?
            let method: Method
            let mode: InstallMode
            let failure: String?
        }

        /// Retain enough to match the offered installer without saving download URLs.
        enum Method: Codable, Equatable, Sendable {
            case brew(token: String), sparkle, archive, package

            init?(_ action: UpdateAction) {
                switch action {
                case let .brewUpgrade(token): self = .brew(token: token)
                case .sparkleInstall: self = .sparkle
                case .archiveInstall, .dmgInstall: self = .archive
                case .pkgInstall: self = .package
                case .launchApp, .openURL, .openAppStore: return nil
                }
            }

            func label(source: UpdateSource) -> String {
                switch self {
                case .brew: "Homebrew upgrade"
                case .sparkle: "Sparkle"
                case .archive: "\(source.label) download"
                case .package: "Installer package"
                }
            }
        }
    }

    /// The short popover list always means successfully updated, even after a partial batch.
    var recentInstalls: [RecentInstall] {
        Array(updateHistory.lazy.filter { $0.details?.failure == nil }.prefix(5))
    }

    func recordInstall(
        _ row: AppUpdate, at date: Date = Date(), mode: InstallMode = .manual,
        failure: String? = nil, installedVersion: String? = nil, installedBuild: String? = nil
    ) {
        // A successful handoff to Installer is not an installed app.
        guard let method = RecentInstall.Method(row.update.action), method != .package || failure != nil else { return }
        let details = RecentInstall.Details(
            bundleIdentifier: row.id, previousVersion: row.app.displayVersion,
            previousBuild: row.app.buildVersion, installedBuild: installedBuild,
            comparableVersion: row.update.comparableVersion, source: row.update.source,
            channel: row.update.channel, method: method, mode: mode, failure: failure
        )
        let version = failure == nil ? (installedVersion ?? row.update.version) : row.update.version
        updateHistory.insert(RecentInstall(name: row.app.name, version: version, date: date, details: details), at: 0)
        updateHistory = Array(updateHistory.prefix(Self.recentLimit))
        if let data = try? JSONEncoder().encode(updateHistory) { defaults.set(data, forKey: Keys.recent) }
    }

    /// Retry only the latest failure, using the current checked row, never a saved download.
    func retryTarget(for entry: RecentInstall) -> AppUpdate? {
        guard let details = entry.details, details.failure != nil,
              updateHistory.first(where: { $0.details?.bundleIdentifier == details.bundleIdentifier })?.id == entry.id,
              !openedPackages.contains(details.bundleIdentifier),
              let row = rows.first(where: { $0.id == details.bundleIdentifier }),
              row.update.source == details.source, row.update.version == entry.version,
              row.update.comparableVersion == details.comparableVersion, row.update.channel == details.channel,
              RecentInstall.Method(row.update.action) == details.method, hasFreshAnswer(for: row) else { return nil }
        return row
    }

    func retryInstall(_ entry: RecentInstall) {
        guard canInstallUpdates, !isChecking, let row = retryTarget(for: entry) else { return }
        perform(row)
    }
}
