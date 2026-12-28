import SwiftUI

struct UpdateHistoryView: View {
    let store: UpdateStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Update History")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("The last \(UpdateStore.recentLimit) app update attempts on this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            List(store.updateHistory) { entry in
                historyRow(entry)
            }
            .listStyle(.plain)
            .overlay {
                if store.updateHistory.isEmpty {
                    ContentUnavailableView("No updates yet", systemImage: "clock")
                }
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 480, height: 480)
        .onExitCommand { dismiss() }
    }

    private func historyRow(_ entry: UpdateStore.RecentInstall) -> some View {
        let failed = entry.details?.failure != nil
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: failed ? "exclamationmark.triangle" : "checkmark.circle")
                .foregroundStyle(failed ? Color.orange : Color.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.name).fontWeight(.semibold)
                    Spacer(minLength: 8)
                    Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if let details = entry.details {
                    Text(failed ? "Failed to update \(entry.versionChange)" : "Updated \(entry.versionChange)")
                        .textSelection(.enabled)
                    Text("\(details.method.label(source: details.source)) · \(details.mode.label)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let failure = details.failure {
                        Text(failure)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        if let row = store.retryTarget(for: entry) {
                            retryButton(entry, row: row)
                        }
                    }
                } else {
                    Text("Updated to \(entry.version)")
                }
            }
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func retryButton(_ entry: UpdateStore.RecentInstall, row: AppUpdate) -> some View {
        if store.runningActions.contains(row.id) {
            Text(store.actionMessages[row.id] ?? "Waiting to update")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            let reopens = row.quitsRunningApp && store.openApps.contains(row.app)
            let title = reopens ? "Quit and Retry" : (row.installsInPlace ? "Retry" : "Retry in Installer…")
            Button(title) { store.retryInstall(entry) }
                .controlSize(.small)
                .disabled(!store.canInstallUpdates || store.isChecking)
                .accessibilityLabel("\(title) for \(entry.name) \(entry.version)")
        }
    }
}
