import Foundation

/// An installer can finish without putting the expected release on disk.
enum InstallVerification {
    /// Compare the actual bundle, whether it is staged for a swap or already in place.
    static func matches(_ app: InstalledApp?, update: AvailableUpdate) -> Bool {
        guard let app, app.bundleIdentifier == update.bundleIdentifier,
              app.displayVersion.contains(where: \.isNumber), update.version.contains(where: \.isNumber)
        else { return false }

        if update.source == .sparkle {
            // A feed with a separate readable version and build promises both.
            // A single value may instead be just the build, with a different version in Finder.
            if update.comparableVersion != update.version {
                guard let version = app.shortVersion, app.buildVersion == update.comparableVersion else { return false }
                return VersionComparator.compare(version, to: update.version) == .same
            }
            if let build = app.buildVersion { return build == update.comparableVersion }
        }
        if VersionComparator.compare(app.displayVersion, to: update.version) == .same { return true }
        return update.source == .homebrew
            && VersionComparator.isSameRelease(update.version, build: app.buildVersion, of: app.displayVersion)
    }

    /// Sparkle reads the feed again. A matching label alone could hide a different build or channel.
    static func matchesSparkleOffer(
        build: String, version: String, channel: String?, approved: AvailableUpdate
    ) -> Bool {
        let prerelease = channel.flatMap { AppcastItem.isPrereleaseChannel($0) ? $0 : nil }
        return build == approved.comparableVersion && version == approved.version && prerelease == approved.channel
    }

    static func failure(for row: AppUpdate, installed: InstalledApp?, unattended: Bool) -> String? {
        guard row.installsInPlace else { return nil }
        let name = row.app.name
        guard let installed, installed.bundleIdentifier == row.id, row.update.bundleIdentifier == row.id,
              installed.displayVersion.contains(where: \.isNumber)
        else { return "The installer finished, but Refresh couldn’t verify the installed version of \(name)." }
        if installed.hasSameVersion(as: row.app) {
            return "The installer finished, but \(name) is still \(row.app.displayVersion)."
        }
        if matches(installed, update: row.update) { return nil }
        // A manual update can take a newer release published since the check.
        if !unattended, let version = installed.shortVersion,
           VersionComparator.isNewer(version, than: row.update.version) { return nil }
        if row.update.source == .sparkle, row.update.comparableVersion != row.update.version {
            if !unattended, let build = installed.buildVersion,
               VersionComparator.compare(installed.displayVersion, to: row.update.version) == .same,
               VersionComparator.isNewer(build, than: row.update.comparableVersion) { return nil }
            let expected = "\(row.update.version) (build \(row.update.comparableVersion))"
            return "Expected \(name) \(expected), but found \(installed.displayVersion) (build \(installed.buildVersion ?? "unknown"))."
        }
        if row.update.source == .sparkle, let build = installed.buildVersion {
            return "Expected \(name) build \(row.update.comparableVersion), but found build \(build)."
        }
        return "Expected \(name) \(row.update.version), but found \(installed.displayVersion)."
    }
}
