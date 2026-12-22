import CoreServices
import Foundation
import Network

/// Watches the application folders, so an app that updates itself, arrives or leaves is noticed
/// without polling. The kernel delivers these; nothing runs while the folders are quiet.
@MainActor
final class AppFolderWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: @MainActor () -> Void

    init(onChange: @escaping @MainActor () -> Void) { self.onChange = onChange }

    func start(folders: [URL]) {
        stop()
        let paths = folders.map(\.path).filter { FileManager.default.fileExists(atPath: $0) }
        guard !paths.isEmpty else { return }
        // Unretained: `stop()` invalidates the stream, and the app delegate keeps the watcher for the process's life.
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, _, eventPaths, _, _ in
            guard let info, let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String],
                  paths.contains(where: AppFolderWatcher.isRelevant) else { return }
            let watcher = Unmanaged<AppFolderWatcher>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.onChange() }
        }
        guard let created = FSEventStreamCreate(
            nil, callback, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            3, FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)
        ) else { return }
        FSEventStreamSetDispatchQueue(created, .main)
        FSEventStreamStart(created)
        stream = created
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    /// Whether a changed folder can mean a different app version. Apps that write inside their own bundle while
    /// they run would otherwise cause a scan each time. FSEvents reports the folder that changed, not the file.
    nonisolated static func isRelevant(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        if let cellar = parts.firstIndex(of: "Cellar") { return parts.count - cellar <= 2 }
        guard let app = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return true }
        let inside = parts[(app + 1)...]
        return inside.isEmpty || inside.elementsEqual(["Contents"])
    }
}

/// Reports when the network comes back, and whether it is one to avoid big downloads on.
@MainActor
final class NetworkWatcher {
    private let monitor = NWPathMonitor()
    private var wasOnline: Bool?
    private(set) var isCostly = false
    var onReturn: (@MainActor () -> Void)?

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            let costly = path.isExpensive || path.isConstrained
            Task { @MainActor in self?.update(online: online, costly: costly) }
        }
        monitor.start(queue: DispatchQueue(label: "com.erole.UpdateBar.network"))
    }

    func update(online: Bool, costly: Bool) {
        isCostly = costly
        let returned = wasOnline == false && online
        wasOnline = online
        if returned { onReturn?() }
    }
}
