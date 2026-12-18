import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BackupSheet: View {
    private enum Page: String, CaseIterable, Identifiable {
        case backup = "Create Backup"
        case restore = "Restore"
        var id: Self { self }
    }

    @Environment(\.dismiss) private var dismiss
    let model: BackupModel
    let editions: [Edition]
    let phpVersions: [String]
    let defaultsByEdition: [Edition: String]

    @State private var page = Page.backup
    @State private var location = BackupLocation(
        rawValue: UserDefaults.standard.string(forKey: "backupLocation") ?? ""
    ) ?? .local
    @State private var files: [BackupInput] = []
    @State private var selectedSchemas: Set<DatabaseSchema.ID> = []
    @State private var cloudFolder: URL?
    @State private var restoreParent: URL?
    @State private var selectedItem: UUID?
    @State private var destinationName = ""
    @State private var phpEdition = Edition.mamp
    @State private var phpVersion = ""
    @State private var siteHost = ""
    @State private var replace = false
    @State private var useDefaults = false
    @State private var confirmRestore = false
    @State private var pickerError: String?
    @State private var includeLogin = false
    @State private var loginPassphrase = ""
    @State private var confirmation = ""
    @State private var unlockPassphrase = ""

    private var savingLogin: Bool { includeLogin && !selectedSchemas.isEmpty }
    private var validLoginPassword: Bool {
        loginPassphrase.count >= 12 && loginPassphrase == confirmation && loginPassphrase != model.database.password
    }

    private var currentItem: BackupItem? { model.manifest?.items.first { $0.id == selectedItem } }
    private var userSchemas: [DatabaseSchema] { model.database.schemas.filter(\.canRestore) }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label("Backup & Restore", systemImage: "externaldrive.badge.timemachine")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Picker("Operation", selection: $page) {
                ForEach(Page.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(model.busy)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if page == .backup { backupPage } else { restorePage }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 3)
            }
            .disabled(model.busy)
            Divider()
            if let message = pickerError ?? (model.message.isEmpty ? nil : model.message) {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(pickerError != nil || model.didFail ? .red : .secondary)
                    .textSelection(.enabled)
                    .lineLimit(4)
                    .truncationMode(.head)
                    .help(message)
            }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                if let item = model.revealedItem, !model.busy {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item]) }
                }
                Spacer()
                if model.canCancel {
                    Button("Cancel Operation") { model.cancelTransfer() }.keyboardShortcut(.cancelAction)
                } else if !model.busy {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                if !model.busy && page == .backup {
                    Button("Save ZIP…", action: startBackup)
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled((files.isEmpty && selectedSchemas.isEmpty) || (savingLogin && !validLoginPassword))
                } else if !model.busy {
                    Button("Restore Selected Item") { confirmRestore = true }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canRestore)
                }
            }
        }
        .frame(width: 735, height: 645)
        .padding(22)
        .interactiveDismissDisabled(model.busy)
        .onAppear {
            model.database.configureInstallations(editions)
            phpEdition = editions.first ?? .mamp
            phpVersion = defaultsByEdition[phpEdition] ?? phpVersions.first ?? ""
            selectRestoreItem(model.manifest?.items.first?.id)
        }
        .onDisappear {
            model.undoLogin()
            model.database.password = ""
            model.database.clearConnection()
        }
        .onChange(of: selectedSchemas) { _, names in
            if names.isEmpty { includeLogin = false }
        }
        .onChange(of: Data(destinationName.utf8)) { _, _ in replace = false }
        .onChange(of: restoreParent) { _, _ in replace = false }
        .onChange(of: includeLogin) { _, enabled in
            if !enabled { loginPassphrase = ""; confirmation = "" }
        }
        .onChange(of: phpEdition) { _, edition in
            phpVersion = defaultsByEdition[edition] ?? phpVersions.first ?? ""
        }
        .onChange(of: page) { _, _ in
            model.undoLogin()
            unlockPassphrase = ""
            includeLogin = false
            resetFeedback()
        }
        .onChange(of: location) { _, _ in
            cloudFolder = nil
            restoreParent = nil
            selectRestoreItem(nil)
            model.closeBackup()
            pickerError = nil
        }
        .task(id: location) {
            guard location == .cloud else { return }
            do {
                let folder = try await Task.detached(priority: .userInitiated) {
                    try CloudBackupFolder.prepare(in: CloudBackupFolder.drive)
                }.value
                guard !Task.isCancelled, location == .cloud else { return }
                cloudFolder = folder
                let installed = await CloudBackupFolder.installIcon(on: folder, badge: NSApp.applicationIconImage)
                if !installed, !Task.isCancelled, location == .cloud {
                    pickerError = "The iCloud folder is available, but Finder could not save its custom icon."
                }
            } catch {
                if !Task.isCancelled { pickerError = error.localizedDescription }
            }
        }
        .confirmationDialog("Restore \(currentItem?.name ?? "selected item")?",
                            isPresented: $confirmRestore, titleVisibility: .visible) {
            Button(replace ? "Restore and Replace" : "Restore", role: replace ? .destructive : nil) { startRestore() }
            Button("Cancel", role: .cancel) { model.undoLogin() }
        } message: {
            Text(confirmationDetails)
        }
    }

    private var backupPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            section("Backup Destination", symbol: "externaldrive") {
                storagePicker
                Text("Save one ZIP file containing your selected items. Archives are not encrypted and may contain passwords or other private data.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            section("Sites and Configuration", symbol: "folder") {
                HStack {
                    Button("Add Site Folders…") {
                        pick(at: URL(fileURLWithPath: "/Applications/MAMP/htdocs"), multiple: true) {
                            add($0, kind: .site)
                        }
                    }
                    Button("Add Other Files or Folders…") {
                        pick(multiple: true, files: true) { add($0, kind: .extra) }
                    }
                }
                if !phpVersions.isEmpty && !editions.isEmpty {
                    HStack {
                        phpPickers
                        Button("Add PHP Settings") { addPHP() }
                    }
                }
                ForEach(files) { file in
                    HStack {
                        Label(file.name, systemImage: file.kind.icon)
                            .help(file.source.path)
                        Spacer()
                        Button {
                            files.removeAll { $0.id == file.id }
                        } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove \(file.name)")
                    }
                }
            }
            if !model.database.availableEditions.isEmpty {
                section("Databases", symbol: "cylinder") {
                    connection
                    if model.database.connected {
                        HStack {
                            Button("Select All User Databases") { selectedSchemas = Set(userSchemas.map(\.id)) }
                                .disabled(userSchemas.isEmpty)
                            Button("Clear Selection") { selectedSchemas = [] }
                                .disabled(selectedSchemas.isEmpty)
                        }
                        if !selectedSchemas.isEmpty { loginOptions }
                        ForEach(userSchemas) { schema in
                            Toggle(schema.name, isOn: Binding(get: {
                                selectedSchemas.contains(schema.id)
                            }, set: { isOn in
                                if isOn { selectedSchemas.insert(schema.id) } else { selectedSchemas.remove(schema.id) }
                            }))
                            .toggleStyle(.checkbox)
                        }
                    }
                }
            }
        }
    }

    private var loginOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Include encrypted MySQL username and password", isOn: $includeLogin)
            if includeLogin {
                Text("This saves the connected account (\(model.database.username)) for each selected database. It may have access to other databases. SQL dumps and files remain unencrypted.")
                    .font(.caption)
                HStack {
                    SecureField("Backup password", text: $loginPassphrase)
                    SecureField("Confirm backup password", text: $confirmation)
                }
                if !validLoginPassword {
                    Text("Enter the same password twice. Use at least 12 characters and a different password from MySQL.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var restorePage: some View {
        VStack(alignment: .leading, spacing: 18) {
            section("Open Backup", symbol: "externaldrive") {
                storagePicker
                HStack {
                    Button("Open ZIP…") { openBackup(legacy: false) }
                    Button("Open Legacy Folder…") { openBackup(legacy: true) }
                    directoryLabel(model.backupDirectory)
                }
                if let manifest = model.manifest {
                    Picker("Backup Item", selection: Binding(get: { selectedItem }, set: { itemID in
                        selectRestoreItem(itemID)
                        resetFeedback()
                    })) {
                        ForEach(manifest.items) { item in
                            Text("\(item.kind.rawValue) · \(item.name)").tag(Optional(item.id))
                        }
                    }
                }
            }
            if let item = currentItem {
                section("Restore Destination", symbol: "arrow.down.doc") {
                    switch item.kind {
                    case .site, .extra:
                        HStack {
                            Button("Choose Destination Parent…") {
                                pick(at: item.kind == .site ? URL(fileURLWithPath: "/Applications/MAMP") : nil) {
                                    restoreParent = $0.first
                                }
                            }
                            directoryLabel(restoreParent)
                        }
                        TextField("Restored Folder Name", text: $destinationName)
                        Toggle("Replace an existing folder with this name", isOn: $replace).toggleStyle(.checkbox)
                        if item.kind == .site {
                            Text("Assign the restored folder as the site’s document root in MAMP or MAMP PRO.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    case .database:
                        if item.login != nil {
                            HStack {
                                SecureField("Backup password", text: $unlockPassphrase)
                                Button("Unlock Login") {
                                    let passphrase = unlockPassphrase
                                    unlockPassphrase = ""
                                    pickerError = nil
                                    Task { await model.unlockLogin(item, passphrase: passphrase) }
                                }
                                .disabled(unlockPassphrase.isEmpty)
                            }
                            Text("Unlock the saved MySQL login or enter a different account below.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        connection
                        TextField("Destination Database", text: $destinationName)
                        Toggle("Replace an existing user database with this name", isOn: $replace)
                            .toggleStyle(.checkbox)
                        Toggle("Use destination server defaults for new databases", isOn: $useDefaults)
                            .toggleStyle(.checkbox)
                    case .php:
                        HStack { phpPickers }
                        Text("Applies portable values such as PHP memory, upload and execution limits. The original php.ini remains available in the backup for reference.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if model.restoredSite != nil, editions.contains(.pro) {
                section("Add Restored Site to MAMP PRO", symbol: "server.rack") {
                    TextField("New Site Name", text: $siteHost, prompt: Text("mysite.test"))
                    HStack {
                        Button("Open MAMP PRO") {
                            NSWorkspace.shared.open(URL(fileURLWithPath: Edition.pro.applicationPath))
                        }
                        Button("Add Site") { Task { await model.registerSite(host: siteHost) } }
                            .disabled(siteHost.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
    }

    private var connection: some View {
        @Bindable var db = model.database
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("MySQL Connection", selection: Binding(get: { db.edition }, set: { db.chooseEdition($0) })) {
                    ForEach(db.availableEditions) { Text($0.name).tag($0) }
                }
                Picker("Client", selection: $db.client) {
                    ForEach(DatabaseClient.allCases) { Text($0.title).tag($0) }
                }
            }
            HStack {
                Picker("Protocol", selection: $db.transport) {
                    ForEach(DatabaseTransport.allCases) { Text($0.title).tag($0) }
                }
                if db.transport == .socket {
                    TextField("Socket Path", text: $db.socket)
                } else {
                    TextField("TCP Port", text: $db.tcpPort)
                }
            }
            HStack {
                TextField("Username", text: $db.username)
                SecureField("Password", text: $db.password)
                Button(db.connected ? "Refresh Databases" : "Connect") {
                    selectedSchemas = []
                    Task {
                        await db.connect()
                        if db.didFail { model.undoLogin() }
                    }
                }
                .disabled(db.username.isEmpty)
            }
            if !db.status.isEmpty {
                Text(db.didFail ? db.output : db.status)
                    .font(.caption)
                    .foregroundStyle(db.didFail ? .red : .secondary)
                    .textSelection(.enabled)
                    .lineLimit(4)
            }
        }
        .onChange(of: db.connectionArguments.map { Data($0.utf8) }) { _, _ in db.clearConnection(); selectedSchemas = [] }
        .onChange(of: db.connected) { _, connected in
            if !connected {
                selectedSchemas = []
                replace = false
            }
        }
    }

    private var phpPickers: some View {
        Group {
            Picker("Edition", selection: $phpEdition) {
                ForEach(editions) { Text($0.title).tag($0) }
            }
            Picker("PHP", selection: $phpVersion) {
                ForEach(phpVersions, id: \.self) { Text($0).tag($0) }
            }
        }
    }

    @ViewBuilder
    private var storagePicker: some View {
        Picker("Location", selection: $location) {
            ForEach(BackupLocation.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("Storage location")
        if let cloudFolder {
            Button {
                NSWorkspace.shared.open(cloudFolder)
            } label: {
                Label("Open MAMP Media Setup in iCloud Drive", systemImage: "icloud")
            }
            .buttonStyle(.link)
        }
    }

    private func directoryLabel(_ folder: URL?) -> some View {
        Text(folder?.path ?? "No folder selected")
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(folder?.path ?? "")
    }

    private func section<Content: View>(_ title: String, symbol: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(title, systemImage: symbol).font(.headline).accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 9))
    }

    private func pick(at start: URL? = nil, multiple: Bool = false, files: Bool = false,
                      completion: @escaping ([URL]) -> Void) {
        pickerError = nil
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = files
        panel.allowsMultipleSelection = multiple
        panel.canCreateDirectories = !multiple
        panel.treatsFilePackagesAsDirectories = true
        if let start, FileManager.default.fileExists(atPath: start.path) { panel.directoryURL = start }
        panel.begin { result in
            if result == .OK { completion(panel.urls) }
        }
    }

    private func add(_ urls: [URL], kind: BackupKind) {
        for url in urls where !files.contains(where: { $0.kind == kind && $0.source == url }) {
            files.append(BackupInput(kind: kind, name: url.lastPathComponent, source: url))
        }
    }

    private func addPHP() {
        do {
            let paths = try PHPRestoreSettings.paths(edition: phpEdition, version: phpVersion)
            guard !files.contains(where: { $0.kind == .php && ($0.proTemplate ?? $0.source) == paths.target }) else { return }
            files.append(BackupInput(kind: .php, name: "\(phpEdition.title) PHP \(phpVersion)", source: paths.source,
                                     proTemplate: phpEdition == .pro ? paths.target : nil))
            pickerError = nil
        } catch { pickerError = error.localizedDescription }
    }

    private func selectRestoreItem(_ itemID: UUID?) {
        if currentItem?.login != nil, selectedItem != itemID {
            model.undoLogin()
        }
        unlockPassphrase = ""
        selectedItem = itemID
        destinationName = model.manifest?.items.first { $0.id == itemID }?.name ?? ""
        replace = false
        useDefaults = false
        siteHost = ""
    }

    private func openBackup(legacy: Bool) {
        pickerError = nil
        let panel = NSOpenPanel()
        panel.directoryURL = cloudFolder ?? location.start
        panel.canChooseFiles = !legacy
        panel.canChooseDirectories = legacy
        if !legacy { panel.allowedContentTypes = [.zip] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        restoreParent = nil
        selectRestoreItem(nil)
        Task {
            if await model.open(url) { selectRestoreItem(model.manifest?.items.first?.id) }
        }
    }

    private func startBackup() {
        pickerError = nil
        let panel = NSSavePanel()
        panel.directoryURL = cloudFolder ?? location.start
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        let stamp = Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash))
        panel.nameFieldStringValue = "MAMP Backup \(stamp)-\(UUID().uuidString.prefix(6)).zip"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard !FileManager.default.fileExists(atPath: url.path) else {
            pickerError = "Choose a new filename to preserve your existing backup."
            return
        }
        let schemas = userSchemas.filter { selectedSchemas.contains($0.id) }
        guard schemas.count == selectedSchemas.count, schemas.isEmpty || model.database.connected else {
            pickerError = "Reconnect to MySQL and review the selected databases before backing up."
            return
        }
        let passphrase = savingLogin ? loginPassphrase : nil
        Task {
            await model.backup(to: url, files: files, databases: schemas, loginPassphrase: passphrase)
            includeLogin = false
        }
    }

    private var canRestore: Bool {
        guard let item = currentItem else { return false }
        switch item.kind {
        case .site, .extra: return restoreParent != nil && !destinationName.isEmpty
        case .database: return model.database.connected && !destinationName.isEmpty
        case .php: return !phpVersion.isEmpty && editions.contains(phpEdition)
        }
    }

    private var confirmationDetails: String {
        switch currentItem?.kind {
        case .site, .extra:
            let path = restoreParent?.appendingPathComponent(destinationName).path ?? destinationName
            return "Restore the verified files into \(path). If replacement is enabled, the current folder is saved beside it."
        case .database:
            let db = model.database
            let endpoint = db.transport == .socket ? db.socket : "127.0.0.1:\(db.tcpPort)"
            return "Restore \(destinationName) on \(db.edition.name) at \(endpoint) as \(db.username). An existing destination is backed up before replacement."
        case .php:
            return "Apply portable values to \(phpEdition.title) PHP \(phpVersion). A copy of the current settings is saved first."
        case nil:
            return ""
        }
    }

    private func startRestore() {
        guard let item = currentItem, canRestore else { return }
        pickerError = nil
        let name = destinationName
        switch item.kind {
        case .site, .extra:
            guard let parent = restoreParent else { return }
            Task { [replace] in await model.restoreFiles(item, to: parent, name: name, replace: replace) }
        case .database:
            guard let connection = model.database.transferConnection else { return }
            Task { [replace, useDefaults] in
                await model.restoreDatabase(item, name: name, replace: replace, useDefaults: useDefaults,
                                            connection: connection)
            }
        case .php:
            Task { [phpEdition, phpVersion] in await model.restorePHP(item, edition: phpEdition, version: phpVersion) }
        }
    }

    private func resetFeedback() {
        model.clearFeedback()
        pickerError = nil
    }
}
