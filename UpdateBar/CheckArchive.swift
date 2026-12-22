import Foundation

/// The last finished check, kept on disk so a relaunch shows what was known at once
/// instead of an empty list while the network answers.
struct SavedCheck: Codable, Sendable {
    static let currentSchema = 1

    var schema = SavedCheck.currentSchema
    var date: Date
    var apps: [InstalledApp]
    var result: CheckerResult
    var tools: [ToolUpdate]
    var failures: [CheckFailure]
}

actor CheckArchive {
    private let fileURL: URL
    private var newest = Date.distantPast

    init(fileURL: URL) { self.fileURL = fileURL }

    /// The file the installed app uses. Tests and command-line helpers don't get an archive.
    static func standard() -> CheckArchive {
        CheckArchive(fileURL: URL.applicationSupportDirectory.appending(path: "UpdateBar/last-check.json"))
    }

    /// nil when there is no usable file, including one written by a different schema.
    func load() -> SavedCheck? {
        guard let data = try? Data(contentsOf: fileURL),
              let saved = try? JSONDecoder().decode(SavedCheck.self, from: data),
              saved.schema == SavedCheck.currentSchema else { return nil }
        return saved
    }

    func save(_ check: SavedCheck, now: Date = Date()) {
        // Saves arrive from separate tasks; an older one must not land last.
        guard now >= newest else { return }
        newest = now
        guard let data = try? JSONEncoder().encode(check) else { return }
        let manager = FileManager.default
        try? manager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
        // It lists the apps on this Mac, so keep it to this user.
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
