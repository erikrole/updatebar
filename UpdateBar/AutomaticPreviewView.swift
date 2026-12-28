import SwiftUI

/// Edits stay local until confirmation. The list follows checks and launches while the sheet is open.
struct AutomaticPreviewView: View {
    let store: UpdateStore
    @Environment(\.dismiss) private var dismiss
    @State private var excluded: Set<String>
    @State private var search = ""

    init(store: UpdateStore) {
        self.store = store
        _excluded = State(initialValue: store.automaticExclusions)
    }

    var body: some View {
        let pending = store.readyRows
        let decisions = Dictionary(uniqueKeysWithValues: pending.map { row in
            (row.id, AutomaticUpdates.decision(for: row, open: store.openApps, store: store, excluding: excluded))
        })
        let ready = pending.filter { decisions[$0.id] == .install }
        let waiting = pending.filter { decisions[$0.id] != .install }
        let pendingIDs = Set(pending.map(\.id))
        let others = store.installedApps.filter { !pendingIDs.contains($0.id) && matches($0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let missing = excluded.subtracting(store.installedApps.map(\.id)).filter {
            search.isEmpty || $0.localizedCaseInsensitiveContains(search)
        }.sorted()
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Automatic Updates")
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    TextField("Search apps", text: $search)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 192)
                }
                Text(summary(count: ready.count))
                Text("Uncheck an app to leave it out of automatic updates. You can still update it yourself or ask Refresh to update it on quit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            List {
                let immediate = ready.filter { matches($0.app) }
                let held = waiting.filter { matches($0.app) }
                if !immediate.isEmpty {
                    Section(store.automaticPauseUntil == nil ? "Ready now" : "Ready when resumed") {
                        ForEach(immediate) { row in
                            choice(row.app, detail: "\(row.app.displayVersion) → \(row.update.version)")
                        }
                    }
                }
                if !held.isEmpty {
                    Section("Waiting or excluded") {
                        ForEach(held) { row in
                            choice(row.app, detail: detail(for: row, decision: decisions[row.id]))
                        }
                    }
                }
                if !others.isEmpty {
                    Section("Other installed apps") {
                        ForEach(others) { app in choice(app, detail: nil) }
                    }
                }
                if !missing.isEmpty {
                    Section("Excluded apps no longer found") {
                        ForEach(missing, id: \.self) { id in
                            LabeledContent(id) {
                                Button("Remove Exclusion") { excluded.remove(id) }
                            }
                        }
                    }
                }
                if immediate.isEmpty && held.isEmpty && others.isEmpty && missing.isEmpty {
                    if search.isEmpty {
                        Text("No apps scanned yet. Eligible apps will appear after the next check.")
                            .foregroundStyle(.secondary)
                    } else {
                        ContentUnavailableView.search(text: search)
                    }
                }
            }
            .listStyle(.plain)
            Divider()
            HStack {
                Text("\(excluded.count) excluded")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(store.updatesAutomatically ? "Save" : "Turn On") {
                    store.enableAutomaticUpdates(excluding: excluded)
                    dismiss()
                }
                .disabled(store.isChecking || !store.canInstallUpdates)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 480, height: 480)
    }

    private func summary(count: Int) -> String {
        if store.isChecking { return "Checking for updates…" }
        if !store.canInstallUpdates { return "Wait for the current update to finish." }
        if store.automaticPauseUntil != nil { return "Updates are paused. Nothing will install now." }
        if count == 0 { return "No apps will update right now." }
        let action = store.updatesAutomatically ? "save" : "turn this on"
        return "\(count) closed app\(count == 1 ? "" : "s") will update when you \(action)."
    }

    private func matches(_ app: InstalledApp) -> Bool {
        search.isEmpty || app.name.localizedCaseInsensitiveContains(search)
            || app.id.localizedCaseInsensitiveContains(search)
    }

    private func detail(for row: AppUpdate, decision: AutomaticUpdatePolicy.Decision?) -> String? {
        if store.isMarkedForQuit(row) { return "Already requested on quit" }
        guard case let .hold(reason) = decision else { return nil }
        if reason == .alreadyTried { return store.automaticAttempts[row.id]?.retryMessage }
        if reason == .inUse && store.openApps.hasOnlyHelper(of: row.app) { return "Waiting for a background helper to close" }
        return reason.explanation
    }

    private func choice(_ app: InstalledApp, detail: String?) -> some View {
        Toggle(isOn: Binding(
            get: { !excluded.contains(app.id) },
            set: { included in
                if included { excluded.remove(app.id) } else { excluded.insert(app.id) }
            }
        )) {
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name).fontWeight(.medium)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 4)
    }
}
