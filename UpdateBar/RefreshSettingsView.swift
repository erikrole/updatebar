import AppUpdater
import SwiftUI

struct RefreshSettingsView: View {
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
                LabeledContent {
                    Button(store.isChecking ? "Checking…" : "Check Now") {
                        store.checkNowByHand()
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
                HStack {
                    Button("Check Coverage…") { store.settingsSheet = .coverage }
                    Button("Update History…") { store.settingsSheet = .history }
                }
            }

            Section {
                Toggle("Update apps automatically", isOn: Binding(
                    get: { store.updatesAutomatically },
                    set: { enabled in
                        if enabled { store.settingsSheet = .automaticPreview }
                        else { store.updatesAutomatically = false }
                    }
                ))
                if let until = store.automaticPauseUntil {
                    LabeledContent {
                        Button("Resume") { store.resumeAutomaticUpdates() }
                    } label: {
                        Text(until == .distantFuture ? "Paused until you resume" :
                                "Paused until \(until.formatted(date: .abbreviated, time: .shortened))")
                    }
                } else if store.updatesAutomatically || !store.updatesOnQuit.isEmpty {
                    LabeledContent("Automatic and on-quit updates") {
                        Menu("Pause") {
                            ForEach(AutomaticPause.allCases, id: \.self) { choice in
                                Button(choice.title) { store.pauseAutomaticUpdates(until: choice.deadline()) }
                            }
                        }.fixedSize()
                    }
                }
                if store.updatesAutomatically {
                    LabeledContent(store.automaticExclusions.isEmpty ? "All eligible apps" :
                                    "\(store.automaticExclusions.count) excluded") {
                        Button("Choose Apps…") { store.settingsSheet = .automaticPreview }
                    }
                }
            } header: {
                Text("Automatic updates")
            } footer: {
                Text("Review which apps to include before turning this on. Refresh never quits apps automatically. Betas, major versions, apps installed by another account, tools and updates that require a password wait for you. Pausing lets the current install finish.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                Toggle("Show Refresh updates automatically", isOn: $autoUpdate)
                Toggle("Install Refresh updates on quit", isOn: $installOnQuit)
                Button("Check for Refresh Updates…") { SelfUpdate.checkNow() }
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
        .sheet(item: $store.settingsSheet) { sheet in
            switch sheet {
            case .automaticPreview: AutomaticPreviewView(store: store)
            case .coverage: CoverageView(store: store)
            case .history: UpdateHistoryView(store: store)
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
