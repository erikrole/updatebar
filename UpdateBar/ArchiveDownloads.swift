import Foundation

/// Downloads for app installers. Update all fetches the next few archives while one app installs, so the
/// batch waits on the network once instead of once per app. Verifying and installing stay one at a time.
@MainActor
final class ArchiveDownloads {
    typealias Progress = @MainActor @Sendable (Double) -> Void
    typealias Fetch = @Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> (URL, URLResponse)

    static let shared = ArchiveDownloads()

    @MainActor
    private final class Entry {
        var task: Task<(URL, URLResponse), any Error>?
        var progress: Progress
        /// An installer is waiting for this file, so its error is the answer rather than a reason to try again.
        var isClaimed = false
        init(progress: @escaping Progress) { self.progress = progress }
    }

    private let limit: Int
    private let fetch: Fetch
    private var entries: [URL: Entry] = [:]
    private var waiting: [URL] = []

    init(limit: Int = 3, fetch: @escaping Fetch = ArchiveDownloads.fetchFile) {
        self.limit = limit
        self.fetch = fetch
    }

    /// Starts downloading ahead. Every URL passed here must later be downloaded or discarded.
    func prefetch(_ url: URL, progress: @escaping Progress) {
        guard entries[url] == nil else { return }
        entries[url] = Entry(progress: progress)
        waiting.append(url)
        pump()
    }

    /// The downloaded file, joining a download already under way. The caller owns (and must move or delete) it.
    func download(_ url: URL, progress: @escaping Progress) async throws -> (URL, URLResponse) {
        let entry = entries[url] ?? Entry(progress: progress)
        entry.progress = progress
        entry.isClaimed = true
        entries[url] = entry
        waiting.removeAll { $0 == url }
        // The installer is waiting for this one, so it doesn't queue behind downloads made ahead of time.
        let task = entry.task ?? start(url, entry)
        defer {
            if entries[url] === entry { entries[url] = nil }
            pump()
        }
        return try await task.value
    }

    /// Drops downloads nobody picked up, such as after a batch that skipped an app.
    func discard(_ urls: [URL]) {
        for url in urls {
            waiting.removeAll { $0 == url }
            guard let entry = entries.removeValue(forKey: url), let task = entry.task else { continue }
            task.cancel()
            Task { if let (file, _) = try? await task.value { try? FileManager.default.removeItem(at: file) } }
        }
        pump()
    }

    /// Finished archives nobody has installed yet count too, so a long batch never fills the disk.
    private func pump() {
        while entries.values.count(where: { $0.task != nil }) < limit, !waiting.isEmpty {
            let url = waiting.removeFirst()
            if let entry = entries[url], entry.task == nil { start(url, entry) }
        }
    }

    @discardableResult
    private func start(_ url: URL, _ entry: Entry) -> Task<(URL, URLResponse), any Error> {
        let fetch = fetch
        let report: @Sendable (Double) -> Void = { [weak entry] fraction in
            Task { @MainActor in entry?.progress(fraction) }
        }
        let task = Task {
            do {
                let (file, response) = try await fetch(url, report)
                if !entry.isClaimed, let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
                    try? FileManager.default.removeItem(at: file)
                    throw URLError(.badServerResponse)
                }
                return (file, response)
            } catch {
                // A download made ahead of time that failed is made again when its turn comes.
                if !entry.isClaimed { entry.task = nil; pump() }
                throw error
            }
        }
        entry.task = task
        return task
    }

    /// `URLSession.download(from:)` reports no progress, which leaves a 100 MB download looking stuck.
    nonisolated static func fetchFile(
        _ url: URL, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> (URL, URLResponse) {
        try await URLSession.shared.download(from: url, delegate: DownloadObserver(progress: progress))
    }
}

private final class DownloadObserver: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let progress: @Sendable (Double) -> Void
    private var last = -1
    init(progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let percent = Int(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) * 100)
        if percent != last, percent % 5 == 0 { last = percent; progress(Double(percent) / 100) }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
