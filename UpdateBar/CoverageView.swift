import SwiftUI

/// A read-only breakdown of the same scan and source choices used by the menu.
struct CoverageView: View {
    let store: UpdateStore
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let entries = CheckCoverage.entries(
            apps: store.installedApps, result: store.lastResult, isShowingSavedResults: store.isShowingSavedResults,
            ignoredApps: store.ignoredApps, skippedVersions: store.skippedVersions, snoozedUntil: store.snoozedUntil
        )
        let checked = entries.count { $0.status == .current || $0.status == .update }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let groups = Dictionary(grouping: entries.filter { $0.matches(query) }, by: \.status)

        VStack(spacing: 0) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Scanned Apps")
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(store.isShowingSavedResults ? "Showing the last saved check" : "\(checked) of \(entries.count) apps checked")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
                TextField("Search apps or sources", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 208)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            List {
                ForEach(CheckCoverage.Status.allCases, id: \.self) { status in
                    if let apps = groups[status] {
                        Section("\(status.title) (\(apps.count))") {
                            ForEach(apps) { entry in
                                coverageRow(entry)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if entries.isEmpty {
                    ContentUnavailableView("No apps scanned", systemImage: "app.dashed")
                } else if groups.isEmpty {
                    ContentUnavailableView.search(text: query)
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

    private func coverageRow(_ entry: CheckCoverage) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.app.name)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(entry.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
            if let source = entry.source {
                Text(entry.isHint ? "\(source.label) match" : source.label)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .padding(.vertical, 4)
        .help(entry.app.url.path)
        .accessibilityElement(children: .combine)
    }
}

private extension CheckCoverage.Status {
    var title: String {
        switch self {
        case .update: "Updates found"
        case .hint: "Possible updates"
        case .saved: "Saved results"
        case .waiting: "Couldn’t check"
        case .noSource: "No update source found"
        case .current: "Up to date"
        }
    }
}

private extension CheckCoverage {
    var detail: String {
        var text = app.displayVersion
        if let availableVersion { text += " → \(availableVersion)" }
        switch hidden {
        case .ignored: text += " · Ignored"
        case .skipped: text += " · Version skipped"
        case .snoozed(let until): text += " · Snoozed until \(until.formatted(date: .abbreviated, time: .shortened))"
        case nil: break
        }
        return text
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty || app.name.localizedStandardContains(query) || id.localizedStandardContains(query)
            || source?.label.localizedStandardContains(query) == true || status.title.localizedStandardContains(query)
            || detail.localizedStandardContains(query)
    }
}
