import AppUpdater
import SwiftUI

struct RefreshSettingsView: View {
    static func hourLabel(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }

    @AppStorage(SelfUpdate.autoUpdateKey) private var autoUpdate = true
    @AppStorage(SelfUpdate.installOnQuitKey) private var installOnQuit = false
    @Bindable var store: UpdateStore
    @Bindable var launchAtLogin: LaunchAtLoginController
    @State private var recoveryTarget: InstalledApp?
    @State private var recoveryMessage: String?

    var body: some View {
        Form {
            Section {
                FamilyHeader(title: "Refresh", subtitle: "Version \(Self.appVersion) · App and tool updates")
            }
            Section("General") {
                Toggle("Open at login", isOn: Binding(
                    get: { launchAtLogin.isEnabled },
                    set: { launchAtLogin.setEnabled($0) }
                ))
                if let error = launchAtLogin.errorMessage {
                    Label {
                        Text(error)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                if launchAtLogin.requiresApproval {
                    Button("Open Login Items Settings…") {
                        launchAtLogin.openSettings()
                    }
                    .controlSize(.small)
                }
                Toggle("Notify me about new updates", isOn: $store.notificationsEnabled)
                Picker("Check every", selection: $store.checkIntervalHours) {
                    Text("Hour").tag(1)
                    Text("3 hours").tag(3)
                    Text("6 hours").tag(6)
                    Text("12 hours").tag(12)
                    Text("Day").tag(24)
                }
                Picker("Install updates automatically", selection: $store.autoInstallHour) {
                    Text("Never").tag(Int?.none)
                    ForEach([0, 1, 2, 3, 4, 5, 6, 12, 18, 22, 23], id: \.self) { hour in
                        Text("Daily at \(Self.hourLabel(hour))").tag(Int?.some(hour))
                    }
                }
                if store.autoInstallHour != nil {
                    Text("Installs updates Refresh can finish on its own (Homebrew, Sparkle and verified downloads) for apps that aren’t open. Open apps and installer packages wait for you. If your Mac is asleep, it waits for the next day.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let last = store.lastAutoInstall {
                        Text("Last ran \(last.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                LabeledContent {
                    Button(store.isChecking ? "Checking…" : "Check Now") {
                        Task { await store.checkNow() }
                    }
                    .disabled(store.isChecking)
                } label: {
                    if let lastChecked = store.lastChecked {
                        TimelineView(.periodic(from: .now, by: 60)) { _ in
                            Text("Last checked \(lastChecked.formatted(.relative(presentation: .named)))")
                        }
                    } else {
                        Text("Not checked yet")
                    }
                }
            }

            Section {
                Toggle("Show Homebrew command-line tools", isOn: $store.showsTools)
            }

            Section {
                if store.betaCapableApps.isEmpty {
                    Text("None of your apps publish betas through their update feed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.betaCapableApps) { app in
                        Toggle(app.name, isOn: Binding(
                            get: { store.isBetaEnabled(app.bundleIdentifier) },
                            set: { store.setBeta($0, for: app.bundleIdentifier) }
                        ))
                    }
                }
            } header: {
                Text("Beta updates")
            } footer: {
                Text("Apps listed here publish betas through their own update feed. Turn one on to be offered its betas as well as stable releases.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Refresh updates") {
                Toggle("Download Refresh updates automatically", isOn: $autoUpdate)
                Toggle("Install Refresh updates on quit", isOn: $installOnQuit)
                Button(SelfUpdate.menuState.title) { SelfUpdate.updater.performMenuAction() }
            }

            if !managedApps.isEmpty {
                Section("App update status") {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        ForEach(managedApps) { app in
                            statusRow(app, now: context.date)
                        }
                    }
                    if let recoveryMessage {
                        Text(recoveryMessage).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            PreviousVersionsSection(store: store)

            Section("Ignored apps") {
                if store.ignoredApps.isEmpty {
                    Text("None. Right-click an update to ignore its app.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.ignoredApps.sorted(), id: \.self) { id in
                        HStack {
                            Text(store.ignoredAppNames[id] ?? id)
                            Spacer()
                            Button("Stop ignoring") { store.unignore(id) }
                                .buttonStyle(.link)
                        }
                    }
                }
                if !store.snoozedUntil.isEmpty {
                    Button("Show \(store.snoozedUntil.count) snoozed app\(store.snoozedUntil.count == 1 ? "" : "s") again") {
                        store.clearSnoozes()
                    }
                    .buttonStyle(.link)
                }
                if !store.skippedVersions.isEmpty {
                    Button("Show \(store.skippedVersions.count) skipped versions again") {
                        store.clearSkippedVersions()
                    }
                    .buttonStyle(.link)
                }
            }
        }
        .confirmationDialog("Restore the previous app version?", isPresented: Binding(
            get: { recoveryTarget != nil }, set: { if !$0 { recoveryTarget = nil } }
        ), presenting: recoveryTarget) { app in
            Button("Restore Previous Version", role: .destructive) { restore(app) }
        } message: { app in
            Text("Quit \(app.name) first. This restores the verified app bundle. Your app data stays in place.")
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 540)
        .onAppear { launchAtLogin.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin.refresh()
        }
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        guard let build = info?["CFBundleVersion"] as? String, build != short else { return short }
        return "\(short) (\(build))"
    }

    private var managedApps: [InstalledApp] {
        store.installedApps.filter { GitHubChecker.selfUpdatingApps.contains($0.bundleIdentifier) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func statusRow(_ app: InstalledApp, now: Date) -> some View {
        let snapshot = AppUpdater.Status.read(bundleIdentifier: app.bundleIdentifier)
        let fresh = snapshot?.installedVersion == app.displayVersion
        return LabeledContent(app.name) {
            VStack(alignment: .trailing, spacing: 3) {
                Text("Installed \(app.displayVersion)")
                if let snapshot, fresh {
                    Text("Latest checked \(snapshot.latestVersion)")
                    Text("Checked \(snapshot.lastSuccessfulCheck.formatted(.relative(presentation: .named)))")
                    if snapshot.restartRequired, now.timeIntervalSince(snapshot.lastSuccessfulCheck) < 24 * 3600 {
                        Text("Restart to update")
                    }
                } else {
                    Text("Waiting for a check from this version")
                }
                if AppUpdater.hasUnconfirmedUpdate(at: app.url) {
                    Button("Restore Previous Version…") { recoveryTarget = app }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func restore(_ app: InstalledApp) {
        recoveryMessage = nil
        Task {
            do {
                try await AppUpdater.restoreUnconfirmedUpdate(at: app.url, bundleIdentifier: app.bundleIdentifier)
                recoveryMessage = "Restored the previous version of \(app.name)."
                await store.checkNow(refreshAfterCurrent: true)
            } catch {
                recoveryMessage = error.localizedDescription
            }
        }
    }
}

/// Apps replaced by an in-place update in the last two weeks, each with a Restore button.
private struct PreviousVersionsSection: View {
    let store: UpdateStore
    @State private var entries: [PreviousVersions.Entry] = []
    @State private var message: String?
    @State private var cleanup: PreviousVersions.Entry?
    @State private var confirming: PreviousVersions.Entry?

    var body: some View {
        Section {
            if entries.isEmpty {
                Text("None. When Refresh replaces an app it downloaded itself, the old copy is kept here. After two weeks you can delete it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(entries) { entry in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(entry.name) \(entry.version)")
                        Text("Replaced \(entry.savedAt.formatted(.relative(presentation: .named)))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if entry.isExpired() {
                        Text("Expired")
                        Button("Delete…") { cleanup = entry }
                    }
                    Button("Restore…") { confirming = entry }
                        .buttonStyle(.link)
                }
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Previous versions")
        }
        .confirmationDialog("Delete this expired backup?", isPresented: Binding(get: { cleanup != nil }, set: { if !$0 { cleanup = nil } }), presenting: cleanup) { entry in
            Button("Delete", role: .destructive) {
                do { try PreviousVersions.standard.deleteExpired(entry) }
                catch { message = error.localizedDescription }
                entries = PreviousVersions.standard.entries()
            }
        } message: { entry in Text("\(entry.name) \(entry.version)") }
        .onAppear { entries = PreviousVersions.standard.entries() }
        .confirmationDialog(
            "Restore \(confirming?.name ?? "") \(confirming?.version ?? "")?",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            presenting: confirming
        ) { entry in
            Button("Restore") { restore(entry) }
        } message: { _ in
            Text("The current copy is kept here instead, so you can switch back. Some apps can't read settings or documents saved by a newer version.")
        }
    }

    private func restore(_ entry: PreviousVersions.Entry) {
        do {
            if let replaced = try PreviousVersions.standard.restore(entry) {
                store.skip(version: replaced, of: entry.bundleIdentifier)
                message = "Restored \(entry.name) \(entry.version). Version \(replaced) is skipped so it isn't reinstalled; Show skipped versions again undoes that."
            } else {
                message = "Restored \(entry.name) \(entry.version)."
            }
        } catch let failure as PreviousVersions.Failure {
            message = failure.message
        } catch {
            message = error.localizedDescription
        }
        entries = PreviousVersions.standard.entries()
    }
}
