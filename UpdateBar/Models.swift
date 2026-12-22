import Foundation

/// An application bundle found on disk.
struct InstalledApp: Identifiable, Hashable, Codable, Sendable {
    let bundleIdentifier: String
    let name: String
    let url: URL
    /// `CFBundleShortVersionString`, the version people read.
    let shortVersion: String?
    /// `CFBundleVersion`, the build number Sparkle compares against.
    let buildVersion: String?
    let sparkleFeedURL: URL?
    let hasAppStoreReceipt: Bool
    /// Whether the app ships a Sparkle EdDSA key, which in-place installs require so
    /// every download is verified against the developer's own signature.
    var hasSparkleEDKey = false

    var id: String { bundleIdentifier }

    /// The best version string to show and compare when a source only publishes one.
    var displayVersion: String {
        shortVersion ?? buildVersion ?? "?"
    }

    func hasSameVersion(as other: InstalledApp) -> Bool {
        shortVersion == other.shortVersion && buildVersion == other.buildVersion
    }
}

/// Where an update was found. Ordered by how authoritative the source is for an app.
enum UpdateSource: String, Codable, CaseIterable, Sendable, Comparable {
    case appStore
    case sparkle
    case homebrew
    case github

    var label: String {
        switch self {
        case .appStore: "App Store"
        case .sparkle: "Sparkle"
        case .homebrew: "Homebrew"
        case .github: "GitHub"
        }
    }

    private var rank: Int {
        switch self {
        case .appStore: 0
        case .sparkle: 1
        case .homebrew: 2
        case .github: 3
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
}

/// How UpdateBar can act on an update.
enum UpdateAction: Hashable, Codable, Sendable {
    /// `brew upgrade --cask <token>`, run as the current user.
    case brewUpgrade(token: String)
    /// Open the App Store's Updates page.
    case openAppStore
    /// Download, verify and install through Sparkle without opening the app.
    case sparkleInstall
    /// Launch the app so its own updater takes over.
    case launchApp
    /// Download a signed DMG, verify it, and replace the app in place (own apps only).
    case dmgInstall(URL)
    /// Download a Homebrew cask's DMG or zip for an app Homebrew doesn't own, verify it against the installed
    /// app's own Team ID, and replace the app in place.
    case archiveInstall(URL)
    /// Download a signed installer package, verify it against the installed app's Team ID, and open it in
    /// Apple's Installer, which asks for the password itself.
    case pkgInstall(URL)
    /// Open a download or release page in the browser.
    case openURL(URL)
}

/// A newer version published by one source for one installed app.
struct AvailableUpdate: Identifiable, Hashable, Codable, Sendable {
    let bundleIdentifier: String
    let source: UpdateSource
    /// The version people read, e.g. "2.4.1".
    let version: String
    /// The version that was compared against the installed app; may be a build number.
    let comparableVersion: String
    let releaseDate: Date?
    let releaseNotes: String?
    let releaseNotesURL: URL?
    let downloadURL: URL?
    let action: UpdateAction
    /// The pre-release channel ("beta") when this isn't a stable release.
    var channel: String? = nil
    /// Bytes to download, when the source publishes it (GitHub assets, Sparkle enclosures).
    var downloadSize: Int64? = nil

    var id: String { "\(bundleIdentifier)|\(source.rawValue)|\(version)" }

    /// Whether `app`, whose version changed since this update was found, now has it (or something newer).
    /// Only ask about apps that changed: an unchanged app's update was already judged by its checker.
    func isInstalled(in app: InstalledApp) -> Bool {
        let readableIsCurrent = !VersionComparator.isNewer(version, than: app.displayVersion)
        guard source == .sparkle, let build = app.buildVersion else {
            return readableIsCurrent || VersionComparator.isSameRelease(version, build: app.buildVersion, of: app.displayVersion)
        }
        // A feed with one version string doesn't say whether it is the readable version or the build.
        if comparableVersion == version { return readableIsCurrent || VersionComparator.compare(comparableVersion, to: build) == .same }
        return !VersionComparator.isNewer(comparableVersion, than: build)
            || VersionComparator.isNewer(app.displayVersion, than: version)
    }

    /// The release notes say this fixes a security problem. A hint for ordering and labels, from the vendor's own words.
    var mentionsSecurityFix: Bool {
        guard let notes = releaseNotes else { return false }
        return Self.currentNotes(notes, version: version).range(
            of: #"\bCVE-\d{4}-\d{4,}|(?<!no )\bsecurity (fix|update|patch|issue|vulnerabilit|hotfix|flaw|release|bug)|\b(fix|resolv|address|patch|clos)\w*\b[^.\n]{0,40}\bvulnerabilit"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    /// Notes up to the heading of an older release, for feeds that append their history.
    static func currentNotes(_ notes: String, version: String) -> Substring {
        let notes = notes.prefix(3000)
        for match in notes.matches(of: /(?m)^[#*\s]*(?:[Vv]ersion\s+|v)?(\d+(?:\.\d+)+)\b/)
        where VersionComparator.isNewer(version, than: String(match.1)) {
            return notes[..<match.range.lowerBound]
        }
        return notes
    }
}

/// One row in the menu: an installed app and the single update chosen for it.
struct AppUpdate: Identifiable, Hashable, Sendable {
    var app: InstalledApp
    let update: AvailableUpdate
    /// Other sources that also reported a newer version, kept for the detail view.
    let alsoReportedBy: [UpdateSource]
    /// The vendor's notes mention a security fix; these sort first.
    var isSecurityFix = false

    var id: String { app.bundleIdentifier }

    /// A new major version, which vendors often sell as a paid upgrade.
    var isMajorUpgrade: Bool { VersionComparator.isMajorUpgrade(from: app.displayVersion, to: update.version) }
}

/// Whether a source could not answer for one app; shown quietly, never as an update.
struct CheckFailure: Identifiable, Hashable, Codable, Sendable {
    let source: UpdateSource
    let subject: String
    let message: String
    /// Bundle IDs left without an answer. Empty means the whole source.
    var affected: Set<String> = []
    /// The source still answered, from a cached copy, so nothing is missing.
    var answered = false

    var id: String { "\(source.rawValue)|\(subject)" }
}
