import AppKit
import SwiftUI

/// Popover measurements. Insets line text up with the column after a row's icon.
enum PopoverMetrics {
    static let width: CGFloat = 380
    /// Tallest the scrolling list gets; with the header and footer the popover stays near 520.
    static let maxListHeight: CGFloat = 400
    static let emptyStateHeight: CGFloat = 240
    static let iconSize: CGFloat = 32
    static let gutter: CGFloat = 16
    static let iconSpacing: CGFloat = 12
    /// From a row's leading edge (inside its padding) to its text column.
    static let detailInset: CGFloat = iconSize + iconSpacing
    /// From the popover edge to a row's text column, for dividers.
    static let textInset: CGFloat = gutter + detailInset
    static let stageMinWidth: CGFloat = 90
    static let notesPreviewLines = 8
    static let motion: Animation = .easeOut(duration: 0.2)
}

struct UpdateBarView: View {
    @Bindable var store: UpdateStore
    @State private var expanded: String?
    @State private var listHeight: CGFloat = 0
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: Animation? { reduceMotion ? nil : PopoverMetrics.motion }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: PopoverMetrics.width)
        .animation(motion, value: store.banner)
        .onAppear {
            let action = openSettings
            AppDelegate.openSettings = { action() }
        }
    }

    // MARK: - Header and footer

    private func showSettings(_ sheet: UpdateStore.SettingsSheet? = nil) {
        if let sheet { store.settingsSheet = sheet }
        openSettings()
        NSApp.activate()
    }

    private var isBusy: Bool {
        store.isChecking || !store.runningActions.isEmpty || store.toolRun != nil
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                FamilyHeader(title: "Refresh", subtitle: store.statusSummary,
                             statusSymbol: statusSymbol,
                             statusColor: store.failures.isEmpty || isBusy ? .secondary : .orange)
                Button {
                    store.checkNowByHand()
                } label: {
                    if store.isChecking {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .controlSize(.small)
                .disabled(store.isChecking)
                .help(store.isChecking ? "Checking for updates…" : "Check for updates (⌘R)")
                .accessibilityLabel(store.isChecking ? "Checking for updates" : "Check for updates")
                .keyboardShortcut("r", modifiers: .command)
            }
            if let banner = store.banner {
                Label {
                    Text(banner.text)
                } icon: {
                    if banner.isWarning {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    } else if banner.isNotice {
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity)
            }
            if let lastChecked = store.lastChecked {
                // The view outlives popover closes; keep the relative time current.
                HStack(spacing: 8) {
                    Button("\(store.appCount) apps scanned") { showSettings(.coverage) }
                        .buttonStyle(.link)
                        .help("See which apps were checked and which sources answered")
                    TimelineView(.periodic(from: .now, by: 60)) { _ in
                        Text("· \(lastChecked.formatted(.relative(presentation: .named)))")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 0)
                    if !store.updateHistory.isEmpty {
                        Button("History") { showSettings(.history) }
                            .buttonStyle(.link)
                            .help("View app updates and retry failures")
                    }
                }
                .font(.caption)
            }
            if let until = store.automaticPauseUntil {
                HStack(spacing: 8) {
                    Label(until == .distantFuture ? "Automatic updates paused" :
                            "Paused until \(until.formatted(date: .abbreviated, time: .shortened))", systemImage: "pause.circle")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Resume") { store.resumeAutomaticUpdates() }.buttonStyle(.link)
                }
                .font(.caption)
            }
        }
        .padding(.horizontal, PopoverMetrics.gutter)
        .padding(.vertical, 12)
    }

    /// Activity wins over an old failure, so the symbol agrees with the subtitle.
    private var statusSymbol: String {
        if isBusy { return "arrow.triangle.2.circlepath" }
        if !store.failures.isEmpty { return "exclamationmark.triangle" }
        return store.pendingCount > 0 ? "arrow.down.circle" : "checkmark.circle"
    }

    /// Apps that Update all will ask to quit and then reopen.
    private var appsUpdateAllReopens: [String] {
        let open = store.openApps
        return store.readyRows.filter { $0.quitsRunningApp && open.identifiers.contains($0.id) }.map(\.app.name)
    }

    private var footer: some View {
        let closed = store.appBatch == nil ? store.closedAppCount : 0
        return HStack(spacing: 8) {
            Button { showSettings() } label: {
                Label("Settings…", systemImage: "gearshape")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Settings… (⌘,)")
            .keyboardShortcut(",")
            Spacer(minLength: 0)
            if let batch = store.appBatch, batch.total > 1 {
                Text("Updating \(min(batch.done + 1, batch.total)) of \(batch.total)…")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(motion, value: batch)
            } else {
                if closed > 0 {
                    Button("Update closed apps (\(closed))") { store.updateClosedApps() }
                        .disabled(!store.canInstallUpdates)
                        .accessibilityLabel("Update \(closed) closed app\(closed == 1 ? "" : "s")")
                        .help("Update eligible closed apps once without quitting apps or changing your settings.")
                }
                if store.inPlaceUpdateCount > 1 {
                    Button("Update all (\(store.inPlaceUpdateCount))") {
                        store.updateAllInPlace()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!store.canInstallUpdates)
                    .help(updateAllHelp)
                }
            }
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .disabled(!store.runningActions.isEmpty || SelfUpdate.isPreparing)
                .help(store.runningActions.isEmpty && !SelfUpdate.isPreparing ? "Quit Refresh" : "Wait for the current update to finish")
                .keyboardShortcut("q")
        }
        .controlSize(.small)
        .font(.caption)
        .padding(.horizontal, PopoverMetrics.gutter)
        .padding(.vertical, 12)
    }

    private var updateAllHelp: String {
        if let reason = blockedReason { return reason }
        let reopens = appsUpdateAllReopens
        guard !reopens.isEmpty else { return "Install every update that doesn't need another app" }
        return "Quits and reopens \(ListFormatter.localizedString(byJoining: reopens))"
    }

    /// Why install buttons are disabled, for their tooltips.
    private var blockedReason: String? {
        if !store.canInstallUpdates { return "Wait for the current update to finish" }
        return nil
    }

    // MARK: - List

    private var isEmpty: Bool {
        store.rows.isEmpty && store.requestedTools.isEmpty && store.dependencyTools.isEmpty
    }

    private var content: some View {
        ScrollView {
            if isEmpty {
                emptyState
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { listHeight = $0 }
            } else {
                VStack(spacing: 0) {
                    let open = store.openApps
                    let ready = store.readyRows, handoff = store.handoffRows
                    // One kind of update needs no heading; the buttons already say what they do.
                    let showsHeadings = !ready.isEmpty && !handoff.isEmpty
                    if showsHeadings { sectionHeading("Ready to update") }
                    ForEach(ready) { updateRow($0, open: open) }
                    if showsHeadings { sectionHeading("Needs you to finish") }
                    ForEach(handoff) { updateRow($0, open: open) }
                    if !store.requestedTools.isEmpty || !store.dependencyTools.isEmpty {
                        toolsSection
                    }
                    if !store.failures.isEmpty {
                        failureDisclosure.padding(PopoverMetrics.gutter)
                    }
                    if !store.recentInstalls.isEmpty {
                        recentDisclosure
                            .padding(.horizontal, PopoverMetrics.gutter)
                            .padding(.bottom, 12)
                            .padding(.top, store.failures.isEmpty ? 12 : 0)
                    }
                }
                .animation(motion, value: store.rows.map(\.id))
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { listHeight = $0 }
            }
        }
        // Short lists keep the popover short; long ones (and expanded failures) scroll.
        .frame(height: listHeight == 0 ? PopoverMetrics.emptyStateHeight : min(listHeight, PopoverMetrics.maxListHeight))
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, PopoverMetrics.gutter)
            .padding(.top, 12)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func updateRow(_ row: AppUpdate, open: OpenApps) -> some View {
        UpdateRow(
            row: row,
            isExpanded: expanded == row.id,
            state: rowState(row),
            isAppRunning: open.identifiers.contains(row.id),
            blockedReason: row.requiresInstallerReservation ? blockedReason : nil,
            message: store.actionMessages[row.id],
            messageIsError: store.failedActions.contains(row.id),
            automatic: automaticState(row, open: open),
            toggle: {
                withAnimation(motion) { expanded = expanded == row.id ? nil : row.id }
            },
            perform: { store.perform(row) },
            skip: { store.skip(row) },
            snooze: { store.snooze(row) },
            ignore: { store.ignore(row) },
            setUpdateOnQuit: { store.setUpdateOnQuit($0, for: row) },
            setAutomatic: { store.setAutomaticUpdates($0, for: row.id) }
        )
        .transition(.opacity)
        Divider().padding(.leading, PopoverMetrics.textInset)
    }

    private func automaticState(_ row: AppUpdate, open: OpenApps) -> UpdateRow.Automatic {
        let waits = store.isMarkedForQuit(row)
        var state = UpdateRow.Automatic(
            isOn: store.updatesAutomatically && row.installsInPlace,
            isExcluded: store.automaticExclusions.contains(row.id),
            updatesOnQuit: waits,
            canUpdateOnQuit: store.canUpdateOnQuit(row)
        )
        let afterQuit = open.hasOnlyHelper(of: row.app)
            ? "Updates once its background helper closes" : AutomaticUpdatePolicy.Hold.inUse.explanation
        if row.installsInPlace && !store.hasFreshAnswer(for: row) {
            state.note = "Saved result · Waiting for a fresh check"
        } else if store.automaticPauseUntil != nil {
            if waits { state.note = "Update on quit paused" }
        } else if waits {
            state.note = afterQuit
        } else if state.isOn, case let .hold(reason) = AutomaticUpdates.decision(for: row, open: open, store: store) {
            state.note = reason == .inUse ? afterQuit : reason.explanation
            if reason == .alreadyTried { state.note = store.automaticAttempts[row.id]?.retryMessage }
            state.isWaitingForQuit = reason == .inUse
        }
        return state
    }

    private func rowState(_ row: AppUpdate) -> UpdateRow.State {
        if store.runningActions.contains(row.id) {
            return store.activeAppID == row.id ? .active : .queued
        }
        if store.openedPackages.contains(row.id) { return .openedInInstaller }
        return .idle
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 0)
            if store.lastChecked == nil {
                ProgressView().controlSize(.regular)
                Text("Looking for updates…")
                    .font(.headline)
            } else {
                Image(systemName: store.failures.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(.largeTitle)
                    .foregroundStyle(store.failures.isEmpty ? Color.secondary : Color.orange)
                    .accessibilityHidden(true)
                Text(store.failures.isEmpty ? "No updates found" : "Check incomplete")
                    .font(.headline)
                Text(store.failures.isEmpty ? "New updates will appear here." : "Some sources could not be checked.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !store.failures.isEmpty {
                    failureDisclosure.padding(.horizontal, PopoverMetrics.gutter)
                }
                if !store.recentInstalls.isEmpty {
                    recentDisclosure.padding(.horizontal, PopoverMetrics.gutter)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
        .frame(minHeight: PopoverMetrics.emptyStateHeight)
    }

    // MARK: - Command-line tools

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Command-line tools")
                    .font(.headline)
                Spacer()
                if store.toolRun == nil {
                    Button("Upgrade all (\(store.tools.count))") { store.upgradeAllTools() }
                        .controlSize(.small)
                        .disabled(blockedReason != nil)
                        .help(blockedReason ?? "Upgrade every outdated formula with Homebrew")
                }
            }
            .padding(.horizontal, PopoverMetrics.gutter)
            .padding(.top, PopoverMetrics.gutter)
            .padding(.bottom, 8)

            if let run = store.toolRun {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: run.fraction)
                        .progressViewStyle(.linear)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: run.fraction)
                    Text(run.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .animation(motion, value: run.summary)
                }
                .padding(.horizontal, PopoverMetrics.gutter)
                .padding(.bottom, 8)
            }

            if let message = store.actionMessages[UpdateStore.allToolsID] {
                RowMessage(text: message, isError: store.failedActions.contains(UpdateStore.allToolsID))
                    .padding(.horizontal, PopoverMetrics.gutter)
                    .padding(.bottom, 8)
            }

            Divider().padding(.leading, PopoverMetrics.gutter)
            ForEach(store.requestedTools) { tool in
                let id = "formula|\(tool.name)"
                ToolRow(
                    tool: tool,
                    stage: store.stage(of: tool),
                    blockedReason: blockedReason,
                    message: store.actionMessages[id],
                    messageIsError: store.failedActions.contains(id),
                    upgrade: { store.upgrade(tool) }
                )
                Divider().padding(.leading, PopoverMetrics.gutter)
            }

            if !store.dependencyTools.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(store.dependencyTools) { tool in
                            HStack(spacing: 4) {
                                Text("\(tool.name)  \(tool.installedVersion) → \(tool.latestVersion)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if let stage = store.stage(of: tool) {
                                    StageBadge(stage: stage, compact: true)
                                }
                            }
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    Text("\(store.dependencyTools.count) dependencies, included in Upgrade all")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, PopoverMetrics.gutter)
                .padding(.vertical, 8)
            }
        }
    }

    private var failureDisclosure: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(store.failures) { failure in
                    Text("\(failure.subject) (\(failure.source.label)): \(failure.message)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button("Copy details") {
                    Clipboard.copy(store.failures.map { "\($0.subject) (\($0.source.label)): \($0.message)" }.joined(separator: "\n"))
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            .padding(.top, 4)
        } label: {
            Label {
                Text("\(store.failures.count) couldn't be checked")
            } icon: {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var recentDisclosure: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(store.recentInstalls) { install in
                    HStack {
                        Text("\(install.name) \(install.version)")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(install.date.formatted(.relative(presentation: .named)))
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 4)
        } label: {
            Text("Recently updated")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

enum Clipboard {
    @MainActor static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// A row's progress, notice or error line. Progress and notices stay neutral; only
/// errors get the warning colour, and then only on the symbol.
private struct RowMessage: View {
    let text: String
    let isError: Bool

    var body: some View {
        if isError {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Error")
                Text(text)
                    .foregroundStyle(.primary)
                    .lineLimit(4)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                Button("Copy") { Clipboard.copy(text) }
                    .buttonStyle(.link)
                    .help("Copy this error")
            }
            .font(.caption)
        } else {
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .textSelection(.enabled)
        }
    }
}

private struct UpdateRow: View {
    enum State: Equatable { case idle, queued, active, openedInInstaller }

    /// How automatic updates treat this row.
    struct Automatic: Equatable {
        var isOn = false
        var isExcluded = false
        var updatesOnQuit = false
        var canUpdateOnQuit = false
        /// Refresh will install it at the next quit without being asked.
        var isWaitingForQuit = false
        var note: String?
    }

    let row: AppUpdate
    let isExpanded: Bool
    let state: State
    let isAppRunning: Bool
    /// Set when another install or a check blocks this row's button.
    let blockedReason: String?
    let message: String?
    let messageIsError: Bool
    let automatic: Automatic
    let toggle: () -> Void
    let perform: () -> Void
    let skip: () -> Void
    let snooze: () -> Void
    let ignore: () -> Void
    let setUpdateOnQuit: (Bool) -> Void
    let setAutomatic: (Bool) -> Void

    @SwiftUI.State private var showsFullNotes = false

    private var isBusy: Bool { state == .active || state == .queued }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: PopoverMetrics.iconSpacing) {
                AppIcon(app: row.app)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(row.app.name)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                            .help(row.app.name)
                        if row.isSecurityFix {
                            Label("Security", systemImage: "lock.shield")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize()
                                .help("The release notes mention a security fix")
                        }
                    }
                    Text("\(versionLine) · \(row.update.source.label)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help("\(versionLine) · \(row.update.source.label)")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityDescription)

                Spacer(minLength: 4)

                Button(action: toggle) {
                    Image(systemName: "chevron.down")
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(isExpanded ? "Hide details" : "Release notes and options")
                .accessibilityLabel("\(isExpanded ? "Hide" : "Show") details for \(row.app.name)")

                trailingControl
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            .contextMenu { contextMenu }
            .accessibilityAction(named: "Skip \(row.update.version)") { if !isBusy { skip() } }
            .accessibilityAction(named: "Remind me in a week") { if !isBusy { snooze() } }
            .accessibilityAction(named: "Ignore \(row.app.name)") { if !isBusy { ignore() } }
            .accessibilityAction(named: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([row.app.url]) }

            if let message {
                RowMessage(text: message, isError: messageIsError)
                    .padding(.leading, PopoverMetrics.detailInset)
            }
            if let note = automatic.note, state == .idle, message == nil || messageIsError {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, PopoverMetrics.detailInset)
            }

            if isExpanded {
                details
                    .padding(.leading, PopoverMetrics.detailInset)
                    .padding(.top, 4)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, PopoverMetrics.gutter)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var trailingControl: some View {
        switch state {
        case .active:
            ProgressView().controlSize(.small)
                .accessibilityLabel(message ?? "Updating")
        case .queued:
            Label("Waiting", systemImage: "clock")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Waiting to update")
        case .openedInInstaller:
            Button("Opened in Installer") {}
                .controlSize(.small)
                .disabled(true)
                .help("Finish in Installer. Refresh checks again when Installer closes.")
        case .idle:
            Button(actionTitle, action: perform)
                .controlSize(.small)
                .disabled(blockedReason != nil)
                .help(blockedReason ?? actionHelp)
        }
    }

    @ViewBuilder
    private var contextMenu: some View {
        if offersUpdateOnQuit {
            Button(updateOnQuitTitle) { setUpdateOnQuit(!automatic.updatesOnQuit) }.disabled(isBusy)
        }
        if automatic.isOn {
            Button(automatic.isExcluded ? "Update Automatically" : "Don’t Update Automatically") {
                setAutomatic(automatic.isExcluded)
            }
            .disabled(isBusy)
        }
        if offersUpdateOnQuit || automatic.isOn { Divider() }
        Button("Skip \(row.update.version)", action: skip).disabled(isBusy)
        Button("Remind Me in a Week", action: snooze).disabled(isBusy)
        Button("Ignore \(row.app.name)", action: ignore).disabled(isBusy)
        Divider()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([row.app.url]) }
        if let url = row.update.releaseNotesURL {
            Button("Open Release Page") { NSWorkspace.shared.open(url) }
        }
        if let message, messageIsError {
            Divider()
            Button("Copy Error") { Clipboard.copy("\(row.app.name) \(row.update.version): \(message)") }
        }
    }

    private var versionLine: String {
        if let channel = row.update.channel {
            return "\(row.app.displayVersion) → \(row.update.version) \(channel)"
        }
        return "\(row.app.displayVersion) → \(row.update.version)"
    }

    private var accessibilityDescription: String {
        let channel = row.update.channel.map { " \($0)" } ?? ""
        let security = row.isSecurityFix ? ", security fix" : ""
        return "\(row.app.name), \(row.app.displayVersion) to \(row.update.version)\(channel)\(security), from \(row.update.source.label)"
    }

    /// For an open app: get the update without being interrupted now.
    private var offersUpdateOnQuit: Bool {
        automatic.updatesOnQuit || (willReopen && automatic.canUpdateOnQuit && !automatic.isWaitingForQuit)
    }

    private var updateOnQuitTitle: String {
        automatic.updatesOnQuit ? "Don’t Update When I Quit It" : "Update When I Quit It"
    }

    private var willReopen: Bool { isAppRunning && row.quitsRunningApp }

    private var actionTitle: String {
        switch row.update.action {
        case .brewUpgrade, .sparkleInstall, .dmgInstall, .archiveInstall: "Update"
        case .pkgInstall: "Install…"
        case .openAppStore: "Open App Store"
        case .launchApp: "Open"
        case .openURL: "Download"
        }
    }

    private var actionHelp: String {
        switch row.update.action {
        case .brewUpgrade, .sparkleInstall, .dmgInstall, .archiveInstall:
            willReopen ? "Quits \(row.app.name), updates it and opens it again" : "Update \(row.app.name)"
        case .pkgInstall: "Download, verify and open the package in Installer"
        case .openAppStore: "Open the App Store's Updates page"
        case .launchApp: handoffExplanation
        case .openURL: "Open the download page in your browser"
        }
    }

    private var handoffExplanation: String {
        UpdateStore.updatePage(for: row.app.bundleIdentifier) == nil
            ? "\(row.app.name) installs this itself when it opens. Refresh checks again after you quit it."
            : "\(row.app.name) installs this itself. Refresh opens its update page and checks again after you quit it."
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let explanation = detailExplanation {
                Text(explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let meta = metaLine {
                Text(meta)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if let notes = row.update.releaseNotes {
                let formatted = ReleaseNotesFormatter.attributed(notes)
                VStack(alignment: .leading, spacing: 4) {
                    Text(formatted)
                        .font(.caption)
                        .lineLimit(showsFullNotes ? nil : PopoverMetrics.notesPreviewLines)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if ReleaseNotesFormatter.isLong(notes, previewLines: PopoverMetrics.notesPreviewLines) {
                        Button(showsFullNotes ? "Show less" : "Show more") { showsFullNotes.toggle() }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
            } else {
                Text("No release notes from \(row.update.source.label).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !row.alsoReportedBy.isEmpty {
                Text("Also listed on \(row.alsoReportedBy.map(\.label).joined(separator: ", ")).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if offersUpdateOnQuit {
                Button(automatic.updatesOnQuit ? "Don’t update when I quit it" : "Update when I quit it") {
                    setUpdateOnQuit(!automatic.updatesOnQuit)
                }
                .buttonStyle(.link)
                .font(.caption)
                .disabled(isBusy)
            }
            if automatic.isOn {
                Button(automatic.isExcluded ? "Update automatically" : "Don’t update automatically") {
                    setAutomatic(automatic.isExcluded)
                }
                .buttonStyle(.link)
                .font(.caption)
                .disabled(isBusy)
            }
            HStack(spacing: 12) {
                Button("Skip this version", action: skip)
                Button("Remind me in a week", action: snooze)
                Button("Ignore app", action: ignore)
            }
            .buttonStyle(.link)
            .font(.caption)
            .disabled(isBusy)
            if let url = row.update.releaseNotesURL {
                Button("Release page") { NSWorkspace.shared.open(url) }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
    }

    private var detailExplanation: String? {
        switch row.update.action {
        case .pkgInstall:
            "Downloads and verifies the package, then opens Apple’s Installer. Refresh checks again when Installer closes."
        case .launchApp:
            handoffExplanation
        case .brewUpgrade, .sparkleInstall, .dmgInstall, .archiveInstall:
            willReopen ? "\(row.app.name) is open. Updating quits it and opens it again." : nil
        case .openAppStore, .openURL:
            nil
        }
    }

    private var metaLine: String? {
        var parts: [String] = []
        if let date = row.update.releaseDate {
            parts.append("Released \(date.formatted(date: .abbreviated, time: .omitted))")
        }
        if let size = row.update.downloadSize {
            parts.append(size.formatted(.byteCount(style: .file)))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Release notes arrive as Markdown (GitHub) or plain text (Sparkle, App Store).
/// Headings and list markers become plain lines; inline emphasis and links render.
enum ReleaseNotesFormatter {
    static func cleaned(_ notes: String) -> String {
        notes.components(separatedBy: .newlines).map { line in
            var text = Substring(line)
            let trimmed = text.drop(while: { $0 == " " })
            if trimmed.hasPrefix("#") {
                text = trimmed.drop(while: { $0 == "#" }).drop(while: { $0 == " " })
                return "**\(text)**".replacingOccurrences(of: "****", with: "")
            }
            for marker in ["- ", "* ", "+ "] where trimmed.hasPrefix(marker) {
                let indent = String(repeating: " ", count: text.count - trimmed.count)
                return indent + "• " + trimmed.dropFirst(marker.count)
            }
            return String(text)
        }
        .joined(separator: "\n")
    }

    static func attributed(_ notes: String) -> AttributedString {
        let text = cleaned(notes)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    static func isLong(_ notes: String, previewLines: Int) -> Bool {
        notes.components(separatedBy: .newlines).count > previewLines || notes.count > previewLines * 60
    }
}

/// A package's place in a running brew upgrade: waiting, a live spinner with the
/// current step, or a check mark.
private struct StageBadge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let stage: BrewStage
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            switch stage {
            case .queued:
                Image(systemName: "clock").foregroundStyle(.secondary)
            case .downloading, .installing:
                ProgressView().controlSize(.mini)
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            if !compact || stage.isActive {
                Text(stage.label)
                    .foregroundStyle(stage == .queued ? .secondary : .primary)
            }
        }
        .font(.caption)
        .frame(minWidth: compact ? nil : PopoverMetrics.stageMinWidth, alignment: .trailing)
        .animation(reduceMotion ? nil : PopoverMetrics.motion, value: stage)
    }
}

private struct ToolRow: View {
    let tool: ToolUpdate
    let stage: BrewStage?
    let blockedReason: String?
    let message: String?
    let messageIsError: Bool
    let upgrade: () -> Void

    private var toolDetail: String {
        var parts = ["\(tool.installedVersion) → \(tool.latestVersion)"]
        if tool.isRebuild { parts.append("rebuild") }
        if let summary = tool.summary { parts.append(summary) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: PopoverMetrics.iconSpacing) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tool.name)
                        .font(.body.weight(.medium).monospaced())
                        .lineLimit(1)
                        .help(tool.isRebuild ? "Same release, rebuilt by Homebrew against newer libraries." : tool.name)
                    Text(toolDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(toolDetail)
                }
                Spacer(minLength: 4)
                if let stage {
                    StageBadge(stage: stage)
                } else {
                    Button("Upgrade", action: upgrade)
                        .controlSize(.small)
                        .disabled(blockedReason != nil)
                        .help(blockedReason ?? "Upgrade \(tool.name) with Homebrew")
                }
            }
            .contextMenu {
                if let homepage = tool.homepage {
                    Button("Open Homepage") { NSWorkspace.shared.open(homepage) }
                }
                if let message, messageIsError {
                    Button("Copy Error") { Clipboard.copy("\(tool.name): \(message)") }
                }
            }
            if let message {
                RowMessage(text: message, isError: messageIsError)
            }
        }
        .padding(.horizontal, PopoverMetrics.gutter)
        .padding(.vertical, 12)
    }
}

/// Load an icon once per app/version, outside SwiftUI body evaluation. Progress
/// messages can redraw a row frequently without repeating Launch Services I/O.
@MainActor
private struct AppIcon: View {
    let app: InstalledApp
    @State private var icon: NSImage?
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()

    var body: some View {
        Group {
            if let icon { Image(nsImage: icon).resizable() }
            else { Image(systemName: "app").resizable().foregroundStyle(.secondary) }
        }
        .frame(width: PopoverMetrics.iconSize, height: PopoverMetrics.iconSize)
        .accessibilityHidden(true)
        .task(id: app) {
            let key = "\(app.url.path)|\(app.displayVersion)|\(app.buildVersion ?? "")" as NSString
            if let cached = Self.cache.object(forKey: key) { icon = cached }
            else {
                let source = NSWorkspace.shared.icon(forFile: app.url.path)
                let loaded = IconThumbnail.fitted(from: source)
                Self.cache.setObject(loaded, forKey: key, cost: 64 * 64 * 4)
                icon = loaded
            }
        }
    }
}

/// A 32-point bitmap. `icon(forFile:)` keeps every size in the .icns, which is
/// far more memory than a menu row needs.
@MainActor
enum IconThumbnail {
    static func fitted(from source: NSImage, points: CGFloat = 32) -> NSImage {
        let pixels = max(1, Int((points * 2).rounded()))
        let empty = NSImage(size: NSSize(width: points, height: points))
        guard let context = CGContext(
            data: nil,
            width: pixels,
            height: pixels,
            bitsPerComponent: 8,
            bytesPerRow: pixels * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return empty }
        let previous = NSGraphicsContext.current
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        graphics.imageInterpolation = .high
        NSGraphicsContext.current = graphics
        // The context is pixel-sized. Drawing in points would leave the icon in
        // one corner of a mostly empty bitmap.
        source.draw(in: NSRect(x: 0, y: 0, width: CGFloat(pixels), height: CGFloat(pixels)))
        NSGraphicsContext.current = previous
        guard let cgImage = context.makeImage() else { return empty }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: points, height: points))
        return image
    }
}
