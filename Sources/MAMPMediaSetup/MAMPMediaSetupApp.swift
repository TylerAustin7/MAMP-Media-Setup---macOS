import SwiftUI

#if !arch(arm64)
#error("MAMP Media Setup requires a Mac with Apple silicon.")
#endif

@main
struct MAMPMediaSetupApp: App {
    @NSApplicationDelegateAdaptor(AppTerminationDelegate.self) private var termination
    @State private var updater = AppUpdater()
    @AppStorage("appearance") private var appearance = AppAppearance.system
    @AppStorage("startupEdition") private var startupEdition = Edition.both
    @State private var model = SetupModel()
    @State private var database = DatabaseModel()
    @State private var homebrew = HomebrewModel()
    @State private var sslManager = SSLManagerModel()
    @State private var backup = BackupModel()
    @State private var friendlyURLs = FriendlyURLModel()
    @State private var sheet: SetupSheet?
    @State private var helpTopic = HelpTopic.overview
    @State private var showingDatabaseHelp = false

    var body: some Scene {
        Window("MAMP Media Setup", id: "setup") {
            SetupView(model: model, homebrew: homebrew,
                      showRequirements: { openHelp(.requirements) }, showHomebrew: openHomebrew,
                      startUpdater: startUpdater)
                .task { await homebrew.detectInstallation() }
                .task {
                    termination.operationInProgress = activityCheck
                    database.otherOperationInProgress = { [backup, model, sslManager, friendlyURLs, homebrew] in
                        backup.busy || model.isBusy || sslManager.working || friendlyURLs.working || homebrew.phase.working
                    }
                    backup.databaseOperationInProgress = { [weak activeDatabase = database] in activeDatabase?.busy == true }
                    if !model.didScanInstallations { model.edition = startupEdition }
                    await model.discoverIfNeeded()
                }
                .onChange(of: appearance, initial: true) { _, value in
                    NSApp.appearance = value.nativeAppearance
                }
                .frame(minWidth: 720, minHeight: 600)
                .focusedSceneValue(\.setupWindowFocused, true)
                .toolbar {
                    ToolbarItem {
                        Button { sheet = .settings } label: {
                            Label("Settings", systemImage: "gearshape")
                        }
                        .help("Settings (⌘,)")
                        .disabled(sheet != nil)
                    }
                    ToolbarItem {
                        Button(action: openBackup) { Label("Backup & Restore", systemImage: "externaldrive.badge.timemachine") }
                            .disabled(!canOpenBackup)
                    }
                    ToolbarItem {
                        Button(action: openSSLManager) { Label("SSL Manager", systemImage: "lock.shield") }
                            .disabled(!canOpenSSLManager)
                    }
                    ToolbarItem {
                        Menu {
                            DatabaseMenuActions(open: openDatabase)
                        } label: {
                            Label("Database", systemImage: "cylinder")
                        }
                        .disabled(!canOpenDatabase)
                    }
                }
                .sheet(item: $sheet, onDismiss: { showingDatabaseHelp = false }) { route in
                    switch route {
                    case .settings:
                        SettingsSheet(updater: updater, operationInProgress: operationInProgress)
                            .onAppear { startUpdater() }
                    case .help:
                        helpSheet
                    case .homebrew:
                        HomebrewSheet(model: homebrew)
                    case .ssl:
                        SSLManagerSheet(manager: sslManager, installed: model.installedEditions)
                    case .friendlyURLs:
                        FriendlyURLSheet(model: friendlyURLs, editions: model.installedEditions)
                    case .backup:
                        BackupSheet(model: backup, editions: model.installedEditions,
                                    phpVersions: model.versions, defaultsByEdition: model.defaultsByEdition)
                    case let .database(mode):
                        DatabaseDialog(model: database, mode: mode)
                            .sheet(isPresented: $showingDatabaseHelp) { helpSheet }
                    }
                }
        }
        .defaultSize(width: 850, height: 700)
        .commands {
            SetupMenuCommands(
                canOpenSettings: sheet == nil,
                openSettings: { sheet = .settings },
                canOpenDatabase: canOpenDatabase,
                canCheckForUpdates: updater.canCheck && !operationInProgress,
                checkForUpdates: updater.checkForUpdates,
                openDatabase: openDatabase,
                canOpenHomebrew: sheet == nil && !model.isBusy,
                openHomebrew: openHomebrew,
                canOpenSSLManager: canOpenSSLManager,
                openSSLManager: openSSLManager,
                canOpenBackup: canOpenBackup,
                openBackup: openBackup,
                canOpenFriendlyURLs: canOpenFriendlyURLs,
                openFriendlyURLs: openFriendlyURLs,
                openHelp: openHelp
            )
        }
    }

    private var activityCheck: () -> Bool {
        { [model, database, backup, sslManager, friendlyURLs, homebrew] in
            model.isBusy || database.busy || backup.busy || sslManager.working
                || friendlyURLs.working || homebrew.phase.working
        }
    }

    private var operationInProgress: Bool { activityCheck() }

    private func startUpdater() {
        updater.operationInProgress = activityCheck
        updater.start()
    }

    private var canOpenFriendlyURLs: Bool { sheet == nil && !model.isBusy && !model.installedEditions.isEmpty }

    private var canOpenBackup: Bool { sheet == nil && !model.isBusy && !database.busy }

    private var canOpenSSLManager: Bool { sheet == nil && !model.isBusy }

    private var canOpenDatabase: Bool { sheet == nil && !model.isBusy && !model.installedEditions.isEmpty }

    private var helpSheet: some View {
        DatabaseHelpSheet(topic: $helpTopic, installedVersions: model.installationVersions,
                          didScan: model.didScanInstallations,
                          homebrewStatus: homebrew.installedVersion ?? (homebrew.didScan ? "Not installed" : "Checking…"))
    }

    private func openDatabase(_ mode: DatabaseSheet) {
        guard canOpenDatabase else { return }
        database.configureInstallations(model.installedEditions)
        sheet = .database(mode)
    }

    private func openBackup() {
        guard canOpenBackup else { return }
        backup.clearFeedback()
        sheet = .backup
    }

    private func openFriendlyURLs() {
        guard canOpenFriendlyURLs else { return }
        friendlyURLs.reset()
        sheet = .friendlyURLs
    }

    private func openSSLManager() {
        guard canOpenSSLManager else { return }
        sslManager.resetFeedback()
        sheet = .ssl
    }

    private func openHomebrew() {
        guard sheet == nil, !model.isBusy else { return }
        sheet = .homebrew
    }

    private func openHelp(_ topic: HelpTopic) {
        helpTopic = topic
        if case .database? = sheet {
            showingDatabaseHelp = true
        } else if sheet == nil {
            sheet = .help
        }
    }
}

private enum SetupSheet: Identifiable {
    case settings
    case database(DatabaseSheet)
    case help
    case homebrew
    case ssl
    case backup
    case friendlyURLs

    var id: String {
        switch self {
        case .settings: "settings"
        case let .database(mode): "database-" + mode.rawValue
        case .help: "help"
        case .homebrew: "homebrew"
        case .ssl: "ssl"
        case .backup: "backup"
        case .friendlyURLs: "friendlyURLs"
        }
    }
}

private struct DatabaseMenuActions: View {
    let open: (DatabaseSheet) -> Void

    var body: some View {
        Button("Restore Database…") { open(.restore) }
        Button("Sync Database…") { open(.sync) }
        Divider()
        Button("Revert Restore…") { open(.revert) }
    }
}

private extension FocusedValues {
    @Entry var setupWindowFocused: Bool?
}

private struct SetupMenuCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.setupWindowFocused) private var setupWindowFocused
    @Environment(\.openURL) private var openURL
    let canOpenSettings: Bool
    let openSettings: () -> Void
    let canOpenDatabase: Bool
    let canCheckForUpdates: Bool
    let checkForUpdates: () -> Void
    let openDatabase: (DatabaseSheet) -> Void
    let canOpenHomebrew: Bool
    let openHomebrew: () -> Void
    let canOpenSSLManager: Bool
    let openSSLManager: () -> Void
    let canOpenBackup: Bool
    let openBackup: () -> Void
    let canOpenFriendlyURLs: Bool
    let openFriendlyURLs: () -> Void
    let openHelp: (HelpTopic) -> Void

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                showSetupWindowIfNeeded()
                openSettings()
            }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(!canOpenSettings)
        }
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…", action: checkForUpdates)
                .disabled(!canCheckForUpdates)
        }
        CommandMenu("Homebrew") {
            Button("Check for Homebrew Updates…") {
                showSetupWindowIfNeeded()
                openHomebrew()
            }
            .disabled(!canOpenHomebrew)
        }
        CommandMenu("Backup") {
            Button("Backup & Restore…") {
                showSetupWindowIfNeeded()
                openBackup()
            }
            .disabled(!canOpenBackup)
        }
        CommandMenu("Web Server") {
            Button("XenForo Friendly URLs…") {
                showSetupWindowIfNeeded()
                openFriendlyURLs()
            }
            .disabled(!canOpenFriendlyURLs)
        }
        CommandMenu("SSL") {
            Button("SSL Manager…") {
                showSetupWindowIfNeeded()
                openSSLManager()
            }
            .disabled(!canOpenSSLManager)
        }
        CommandMenu("Database") {
            DatabaseMenuActions { mode in
                showSetupWindowIfNeeded()
                openDatabase(mode)
            }
            .disabled(!canOpenDatabase)
        }
        CommandGroup(replacing: .help) {
            Button("MAMP Media Setup Help…") { presentHelp(.overview) }
                .keyboardShortcut("?", modifiers: .command)
            Button("How To…") { presentHelp(.howTo) }
            Divider()
            Button("System Requirements…") { presentHelp(.requirements) }
            if let site = SetupBundleMetadata.website {
                Button("Developer Website") { openURL(site) }
            }
            if let source = SetupBundleMetadata.sourceRepository {
                Button("GitHub Source") { openURL(source) }
            }
        }
    }

    private func showSetupWindowIfNeeded() {
        if setupWindowFocused != true { openWindow(id: "setup") }
    }

    private func presentHelp(_ topic: HelpTopic) {
        showSetupWindowIfNeeded()
        openHelp(topic)
    }
}

struct SetupView: View {
    @Environment(\.appearsActive) private var appearsActive
    @Bindable var model: SetupModel
    let homebrew: HomebrewModel
    let showRequirements: () -> Void
    let showHomebrew: () -> Void
    let startUpdater: () -> Void
    #if SWIFT_PACKAGE
    private let accent = Color(red: 0.13, green: 0.61, blue: 0.58)
    #else
    private let accent = Color(.mediaAccent)
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 23) {
                header
                if model.didScanInstallations && model.installedEditions.isEmpty {
                    compatibilityPanel
                } else {
                    if homebrew.didScan && homebrew.installedVersion == nil {
                        homebrewPanel
                    }
                    HStack(alignment: .top, spacing: 18) {
                        targetPanel.frame(maxWidth: .infinity, alignment: .leading)
                        changesPanel.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    controls
                    details
                }
            }
            .padding(28)
            .frame(maxWidth: 1010)
            .frame(maxWidth: .infinity)
        }
        .background(.background)
        .tint(accent)
        .onChange(of: appearsActive, initial: true) { _, active in
            if active { startUpdater() }
        }
    }

    private var header: some View {
        HStack(spacing: 17) {
            Image(systemName: "server.rack")
                .font(.system(size: 27, weight: .medium))
                .foregroundStyle(accent)
                .frame(width: 61, height: 61)
                .background(accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 16))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("MAMP Media Setup")
                    .font(.system(size: 32, weight: .semibold))
                Text("Configure PHP extensions, video tools, and large uploads after a MAMP update.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var compatibilityPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Compatible MAMP installation required", systemImage: "exclamationmark.circle")
                .font(.headline)
            Text("Install MAMP or MAMP PRO \(SetupBundleMetadata.minimumMAMPVersion) or later to use the setup and database tools.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Refresh Installations") { Task { await model.discover() } }
                    .disabled(model.isBusy)
                Button("System Requirements…", action: showRequirements)
            }
        }
        .panel()
    }

    private var homebrewPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Homebrew not detected", systemImage: "shippingbox")
                .font(.headline)
            Text("Homebrew can install missing FFmpeg tools and Autoconf for GMP builds.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Install Homebrew…", action: showHomebrew)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isBusy)
                Button("System Requirements…", action: showRequirements)
            }
        }
        .panel()
    }

    private var targetPanel: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Installation").font(.headline)
            Picker("Edition", selection: $model.edition) {
                ForEach(model.editionChoices) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("MAMP edition")
            Picker("PHP version", selection: $model.version) {
                if model.versions.isEmpty { Text("No versions found").tag("") }
                ForEach(model.versions, id: \.self) { version in
                    Text(model.versionLabel(version))
                        .tag(version)
                }
            }
            .pickerStyle(.menu)
            if model.edition == .both, Set(model.defaultsByEdition.values).count > 1 {
                Text("The defaults differ. Both applies only to PHP \(model.version). Run setup again for the other version if needed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !model.version.isEmpty {
                HStack(alignment: .center, spacing: 8) {
                    Text(model.phpPath)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button { model.copy(model.phpPath) } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .help("Copy PHP CLI path")
                    .accessibilityLabel("Copy PHP CLI path")
                }
            }
            Button {
                Task { await model.discover() }
            } label: {
                Label("Refresh installations", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.link)
        }
        .disabled(model.isBusy)
        .panel()
    }

    private var changesPanel: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Changes to apply").font(.headline)
            ForEach(Capability.allCases) { capability in
                Toggle(isOn: Binding(
                    get: { model.selected.contains(capability) },
                    set: { enabled in
                        if enabled { model.selected.insert(capability) }
                        else { model.selected.remove(capability) }
                    }
                )) {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: capability.icon)
                            .foregroundStyle(accent)
                            .frame(width: 18)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(capability.title).font(.subheadline.weight(.medium))
                            Text(capability.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .toggleStyle(.checkbox)
            }
        }
        .disabled(model.isBusy)
        .panel()
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Button("Inspect configuration") { Task { await model.inspect() } }
                .disabled(model.isBusy || model.version.isEmpty)
            Menu {
                ForEach(model.installedEditions) { edition in
                    Button(edition.title) { model.open(edition) }
                }
            } label: {
                Label("Open MAMP", systemImage: "arrow.up.right.square")
            }
            .fixedSize()
            .disabled(model.installedEditions.isEmpty || model.isBusy)
            Spacer()
            Button { Task { await model.apply() } } label: {
                Label("Apply selected changes", systemImage: "checkmark.circle")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.isBusy || model.version.isEmpty || model.selected.isEmpty)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if model.isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: statusIcon)
                        .foregroundStyle(statusColor)
                        .accessibilityHidden(true)
                }
                Text(model.status).font(.subheadline.weight(.medium))
            }
            if !model.output.isEmpty {
                ScrollView {
                    Text(model.output.trimmingCharacters(in: .newlines))
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(12)
                }
                .frame(minHeight: 108, idealHeight: 137, maxHeight: 190)
                .background(.background, in: RoundedRectangle(cornerRadius: 9))
            }
        }
        .panel()
    }

    private var statusIcon: String {
        switch model.outcome {
        case .neutral: "info.circle"
        case .success: "checkmark.circle"
        case .failure: "exclamationmark.circle"
        }
    }

    private var statusColor: Color {
        switch model.outcome {
        case .neutral: .secondary
        case .success: accent
        case .failure: .orange
        }
    }
}

private extension View {
    func panel() -> some View {
        padding(17)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(.quaternary.opacity(0.52), in: RoundedRectangle(cornerRadius: 13))
            .overlay {
                RoundedRectangle(cornerRadius: 13)
                    .strokeBorder(.quaternary.opacity(0.7))
                    .allowsHitTesting(false)
            }
    }
}
