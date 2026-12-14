import AppKit
import SwiftUI

struct BackupSheet: View {
    private enum Page: String, CaseIterable, Identifiable {
        case backup = "Create Backup"
        case restore = "Restore"
        var id: Self { self }
    }

    private enum Location: String, CaseIterable, Identifiable {
        case local = "Mac Folder"
        case cloud = "iCloud Drive"
        case usb = "USB or External Drive"

        var id: Self { self }
        var start: URL? {
            switch self {
            case .local: FileManager.default.homeDirectoryForCurrentUser
            case .cloud: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
            case .usb: URL(fileURLWithPath: "/Volumes", isDirectory: true)
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    let model: BackupModel
    let editions: [Edition]
    let phpVersions: [String]
    let activePHP: String

    @State private var page = Page.backup
    @State private var location = Location.local
    @State private var files: [BackupInput] = []
    @State private var selectedSchemas: Set<String> = []
    @State private var backupParent: URL?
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
            }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                if let item = model.revealedItem, !model.busy {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item]) }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                if page == .backup {
                    Button("Create Backup", action: startBackup)
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(backupParent == nil || (files.isEmpty && selectedSchemas.isEmpty))
                } else {
                    Button("Restore Selected Item") { confirmRestore = true }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canRestore)
                }
            }
            .disabled(model.busy)
        }
        .frame(width: 735, height: 645)
        .padding(22)
        .interactiveDismissDisabled(model.busy)
        .onAppear {
            model.database.configureInstallations(editions)
            phpEdition = editions.first ?? .mamp
            phpVersion = activePHP.isEmpty ? (phpVersions.first ?? "") : activePHP
            selectRestoreItem(model.manifest?.items.first?.id)
        }
        .onChange(of: page) { _, _ in resetFeedback() }
        .onChange(of: location) { _, _ in backupParent = nil; pickerError = nil }
        .confirmationDialog("Restore \(currentItem?.name ?? "selected item")?",
                            isPresented: $confirmRestore, titleVisibility: .visible) {
            Button(replace ? "Restore and Replace" : "Restore", role: replace ? .destructive : nil) { startRestore() }
        } message: {
            Text(confirmationDetails)
        }
    }

    private var backupPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            section("Backup Destination", symbol: "externaldrive") {
                storagePicker
                HStack {
                    Button("Choose Folder…") {
                        pick(at: location.start) { backupParent = $0.first }
                    }
                    directoryLabel(backupParent)
                }
                Text("Backups can contain application secrets and database data. Choose storage you control.")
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
                            Button("Select All User Databases") { selectedSchemas = Set(userSchemas.map(\.name)) }
                                .disabled(userSchemas.isEmpty)
                            Button("Clear Selection") { selectedSchemas = [] }
                                .disabled(selectedSchemas.isEmpty)
                        }
                        ForEach(userSchemas) { schema in
                            Toggle(schema.name, isOn: Binding(get: {
                                selectedSchemas.contains(schema.name)
                            }, set: { isOn in
                                if isOn { selectedSchemas.insert(schema.name) } else { selectedSchemas.remove(schema.name) }
                            }))
                            .toggleStyle(.checkbox)
                        }
                    }
                }
            }
        }
    }

    private var restorePage: some View {
        VStack(alignment: .leading, spacing: 18) {
            section("Open Backup", symbol: "externaldrive") {
                storagePicker
                HStack {
                    Button("Choose Backup Folder…") {
                        pick(at: location.start) { choices in
                            guard let folder = choices.first else { return }
                            Task {
                                if await model.open(folder) {
                                    restoreParent = nil
                                    selectRestoreItem(model.manifest?.items.first?.id)
                                }
                            }
                        }
                    }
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
                    Task { await db.connect() }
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
        .onChange(of: db.connectionArguments) { _, _ in db.clearConnection(); selectedSchemas = [] }
        .onChange(of: db.password) { _, _ in db.clearConnection(); selectedSchemas = [] }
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

    private var storagePicker: some View {
        Picker("Location", selection: $location) {
            ForEach(Location.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("Storage location")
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
            guard !files.contains(where: { $0.kind == .php && $0.source == paths.source }) else { return }
            files.append(BackupInput(kind: .php, name: "\(phpEdition.title) PHP \(phpVersion)", source: paths.source))
            pickerError = nil
        } catch { pickerError = error.localizedDescription }
    }

    private func selectRestoreItem(_ itemID: UUID?) {
        selectedItem = itemID
        destinationName = model.manifest?.items.first { $0.id == itemID }?.name ?? ""
        replace = false
        useDefaults = false
        siteHost = ""
    }

    private func startBackup() {
        guard let parent = backupParent else { return }
        pickerError = nil
        let schemas = userSchemas.filter { selectedSchemas.contains($0.name) }
        Task { await model.backup(to: parent, files: files, databases: schemas) }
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
            return "Restore the verified files into \(destinationName). If replacement is enabled, the current folder is saved beside it."
        case .database:
            return "Restore into the connected server’s \(destinationName) database. An existing destination is backed up before replacement."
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
            Task { await model.restoreFiles(item, to: parent, name: name, replace: replace) }
        case .database:
            Task { await model.restoreDatabase(item, name: name, replace: replace, useDefaults: useDefaults) }
        case .php:
            Task { await model.restorePHP(item, edition: phpEdition, version: phpVersion) }
        }
    }

    private func resetFeedback() {
        model.clearFeedback()
        pickerError = nil
    }
}
