import AppKit
import Foundation

/// Keeps the copy an in-place update replaced, so it can be put back. Copies stay until restored or explicitly removed,
/// in a `.noindex` folder so Spotlight doesn't offer it as a second copy of the app.
struct PreviousVersions: Sendable {
    struct Entry: Codable, Equatable, Identifiable, Sendable {
        let bundleIdentifier: String
        let name: String
        let version: String
        /// Where the app lives; a restore puts the old copy back here.
        let installedPath: String
        let savedAt: Date

        var storageID: String? = nil
        var id: String { storageID ?? bundleIdentifier }
        func isExpired(at now: Date = Date()) -> Bool {
            now.timeIntervalSince(savedAt) > TimeInterval(PreviousVersions.keepDays) * 86_400
        }
    }

    static let standard = PreviousVersions(
        root: URL.applicationSupportDirectory.appending(path: "UpdateBar/Previous.noindex", directoryHint: .isDirectory))
    static let keepDays = 14

    let root: URL

    private func folder(for bundleIdentifier: String) -> URL {
        // Bundle IDs are reverse-DNS; anything else is rejected rather than turned into a path.
        root.appending(path: bundleIdentifier, directoryHint: .isDirectory)
    }

    private static func validID(_ id: String) -> Bool {
        !id.isEmpty && !id.hasPrefix(".") && id.allSatisfy { $0.isLetter || $0.isNumber || "-._".contains($0) }
    }

    /// Moves `backup` (the replaced app) into the store. The source stays in place if archiving fails.
    @discardableResult
    func keep(_ backup: URL, for app: InstalledApp, now: Date = Date()) -> Bool {
        let fm = FileManager.default
        guard Self.validID(app.bundleIdentifier) else { return false }
        let storageID = UUID().uuidString
        let target = folder(for: storageID)
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            let entry = Entry(bundleIdentifier: app.bundleIdentifier, name: app.name, version: app.displayVersion,
                              installedPath: app.url.path, savedAt: now, storageID: storageID)
            try JSONEncoder().encode(entry).write(to: target.appending(path: "entry.json"), options: .atomic)
            try fm.moveItem(at: backup, to: target.appending(path: app.url.lastPathComponent))
            return true
        } catch {
            return false
        }
    }

    /// Saved copies, newest first. Listing is read-only.
    func entries() -> [Entry] {
        let fm = FileManager.default
        var result: [Entry] = []
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where Self.validID(name) {
            let folder = folder(for: name)
            guard let data = try? Data(contentsOf: folder.appending(path: "entry.json")),
                  let entry = try? JSONDecoder().decode(Entry.self, from: data),
                  entry.id == name, Self.validID(entry.bundleIdentifier),
                  fm.fileExists(atPath: savedApp(entry).path)
            else {
                continue
            }
            result.append(entry)
        }
        return result.sorted { $0.savedAt > $1.savedAt }
    }

    func deleteExpired(_ entry: Entry, now: Date = Date()) throws {
        guard entry.isExpired(at: now), entries().contains(entry) else {
            throw Failure(message: "This saved version changed. Check the list again.")
        }
        try FileManager.default.removeItem(at: folder(for: entry.id))
    }

    func savedApp(_ entry: Entry) -> URL {
        folder(for: entry.id).appending(path: URL(filePath: entry.installedPath).lastPathComponent)
    }

    struct Failure: Error, Equatable { let message: String }

    /// Swaps the saved copy back into place. The copy it replaces is kept in its stead, so a restore can be undone.
    /// Returns the version that was swapped out, so the caller can skip it.
    @discardableResult
    func restore(_ entry: Entry, now: Date = Date(), isRunning: (String) -> Bool = PreviousVersions.isRunning) throws -> String? {
        let fm = FileManager.default
        let installed = URL(filePath: entry.installedPath)
        let saved = savedApp(entry)
        guard fm.fileExists(atPath: saved.path) else { throw Failure(message: "The saved copy of \(entry.name) is gone.") }
        guard !isRunning(entry.bundleIdentifier) else { throw Failure(message: "Quit \(entry.name), then restore it.") }
        let swap = installed.deletingLastPathComponent().appending(path: ".\(installed.lastPathComponent).updatebar-restore")
        guard (try? fm.attributesOfItem(atPath: swap.path)) == nil else { throw Failure(message: "Restore needs an empty swap path at \(swap.path).") }
        let hadInstalled = fm.fileExists(atPath: installed.path)
        if hadInstalled { try fm.moveItem(at: installed, to: swap) }
        do {
            try fm.moveItem(at: saved, to: installed)
        } catch {
            if hadInstalled, !fm.fileExists(atPath: installed.path) { try? fm.moveItem(at: swap, to: installed) }
            throw Failure(message: "Couldn't restore \(entry.name): \(error.localizedDescription)")
        }
        guard hadInstalled else {
            try? fm.removeItem(at: folder(for: entry.id))
            return nil
        }
        let replacedVersion = Bundle(url: swap)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let replaced = InstalledApp(bundleIdentifier: entry.bundleIdentifier, name: entry.name, url: installed,
                                    shortVersion: replacedVersion, buildVersion: nil, sparkleFeedURL: nil, hasAppStoreReceipt: false)
        guard keep(swap, for: replaced, now: now) else {
            throw Failure(message: "Restored the saved version. The displaced copy is at \(swap.path).")
        }
        try? fm.removeItem(at: folder(for: entry.id))
        return replacedVersion == "?" ? nil : replacedVersion
    }

    static func isRunning(_ bundleIdentifier: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
    }
}
