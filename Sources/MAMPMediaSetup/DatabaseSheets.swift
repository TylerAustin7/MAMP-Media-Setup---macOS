import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DatabaseDialog: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: DatabaseModel
    @State private var mode: DatabaseSheet
    @State private var connectionSearch = ""
    @State private var destinationSearch = ""
    @State private var sourceSearch = ""
    @State private var destination: DatabaseDestination?
    @State private var sourceFile: URL?
    @State private var sourceDatabase: String?
    @State private var snapshotID: String?
    @State private var sourceMode = SourceMode.none
    @State private var targetMode = TargetMode.none
    @State private var sourceModel = DatabaseModel()
    @State private var sourceFolder: URL?
    @State private var sourceFolderFiles: [URL] = []
    @State private var outputFolder: URL?
    @State private var outputFile: URL?
    @State private var importOptions = DatabaseImportOptions()
    @State private var visibleOptions: Set<RestoreOption> = []
    @State private var showingSchedule = false
    @State private var scheduleDate = Date().addingTimeInterval(300)
    @State private var filePicker = false
    @State private var newDatabase = false
    @State private var fileError: String?
    @State private var confirmation: DatabaseReview?

    private enum SourceMode { case none, database, file, folder }
    private enum TargetMode { case none, database, file, folder }
    private enum RestoreOption: String, CaseIterable, Identifiable {
        case encoding = "SQL Input Encoding"
        case packet = "Maximum Client Packet"
        case foreignKeys = "Skip Foreign Key Checks"
        var id: Self { self }
    }
    private let accent = Color(red: 0.13, green: 0.61, blue: 0.58)

    init(model: DatabaseModel, mode: DatabaseSheet) {
        self.model = model
        _mode = State(initialValue: mode)
    }

    private var title: String {
        switch mode {
        case .sync: "Sync Database"
        case .revert: "Revert Restore"
        default: "Restore Database"
        }
    }

    private var syncSource: DatabaseSource? {
        switch sourceMode {
        case .file, .folder: sourceFile.map(DatabaseSource.file)
        case .database:
            if let sourceDatabase, let connection = sourceModel.transferConnection {
                DatabaseSource.schema(sourceDatabase, connection)
            } else { nil }
        case .none: nil
        }
    }

    private var pendingAction: DatabaseAction? {
        guard !model.busy, !sourceModel.busy else { return nil }
        if mode == .revert {
            guard model.connected, let snapshot = model.restorePoints.first(where: { $0.id == snapshotID }) else { return nil }
            return .revert(snapshot)
        }
        if mode == .restore {
            guard model.connected, let destination, let sourceFile else { return nil }
            return .restore(destination, .file(sourceFile), sync: false, options: importOptions)
        }
        guard let source = syncSource else { return nil }
        switch targetMode {
        case .database:
            guard model.connected, let destination else { return nil }
            if case let .schema(sourceName, sourceConnection) = source,
               sourceConnection.identifier == model.server?.identifier,
               model.schemaNamesMatch(sourceName, destination.name) { return nil }
            return .restore(destination, source, sync: true)
        case .folder:
            guard let outputFolder else { return nil }
            return .export(source, outputFolder.appendingPathComponent(source.defaultFilename))
        case .file:
            guard let outputFile, source.acceptsOutput(outputFile) else { return nil }
            return .export(source, outputFile)
        case .none:
            return nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            heading
            Divider()
            Group {
                switch mode {
                case .sync: syncBody
                case .revert: revertBody
                default: restoreBody
                }
            }
            .padding(20)
            footer
        }
        .frame(width: mode == .sync ? 890 : 850, height: mode == .sync ? 620 : 570)
        .tint(accent)
        .interactiveDismissDisabled(model.busy || sourceModel.busy)
        .task {
            sourceModel.configureInstallations(model.availableEditions.compactMap { Edition(rawValue: $0.rawValue) })
        }
        .onChange(of: sourceModel.connected) { _, connected in
            if !connected { sourceDatabase = nil }
        }
        .onChange(of: syncSource?.isCompressed) { _, _ in
            if let syncSource, let outputFile, !syncSource.acceptsOutput(outputFile) {
                self.outputFile = nil
                if targetMode == .file { targetMode = .none }
            }
        }
        .onChange(of: model.connected) { _, value in
            if !value {
                destination = nil
                snapshotID = nil
            }
        }
        .onChange(of: model.schemas) { _, schemas in
            if let destination, destination.exists,
               !schemas.contains(where: { $0.name.utf8.elementsEqual(destination.name.utf8) }) {
                self.destination = nil
            }
        }
        .fileImporter(
            isPresented: $filePicker,
            allowedContentTypes: [UTType(filenameExtension: "sql") ?? .plainText, .gzip]
        ) { result in
            do {
                let url = try result.get()
                let name = url.lastPathComponent.lowercased()
                guard name.hasSuffix(".sql") || name.hasSuffix(".sql.gz") else {
                    fileError = "Choose a .sql or .sql.gz file."
                    return
                }
                sourceFile = url
                if mode == .sync { sourceMode = .file }
            } catch {
                fileError = error.localizedDescription
            }
        }
        .sheet(isPresented: $newDatabase) {
            NewDatabaseSheet(collations: model.collations, nameExists: { model.schema(named: $0) != nil }) { value in
                destination = value
            }
            .tint(accent)
        }
        .sheet(isPresented: $showingSchedule) { scheduleSheet }
        .alert("Could Not Open Location", isPresented: Binding(
            get: { fileError != nil }, set: { if !$0 { fileError = nil } }
        )) {
            Button("OK", role: .cancel) { fileError = nil }
        } message: {
            Text(fileError ?? "")
        }
        .confirmationDialog(
            confirmation?.action.verb ?? title,
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            titleVisibility: .visible,
            presenting: confirmation
        ) { review in
            Button(review.action.verb, role: .destructive) {
                let oldDestination = destination
                Task {
                    let completed = await model.perform(review)
                    if completed, let oldDestination,
                       let schema = model.schema(named: oldDestination.name) {
                        destination = DatabaseDestination(schema: schema)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { review in
            Text(review.details)
        }
    }

    private var heading: some View {
        ZStack(alignment: .trailing) {
            Text(title)
                .font(.title2.weight(.semibold))
                .frame(maxWidth: .infinity)
            if model.connected, let server = model.server {
                Label("MySQL \(server.version)", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .help(server.directory)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 17)
    }

    private var restoreBody: some View {
        HStack(alignment: .top, spacing: 13) {
            VStack(spacing: 8) {
                Picker("MySQL client", selection: $model.client) {
                    ForEach(DatabaseClient.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)
                .onChange(of: model.client) { _, _ in model.clearConnection() }
                Menu {
                    ForEach(RestoreOption.allCases.filter { !visibleOptions.contains($0) }) { option in
                        Button(option.rawValue) { visibleOptions.insert(option) }
                    }
                } label: {
                    Text("Add Option…").frame(maxWidth: .infinity)
                }
                .disabled(visibleOptions.count == RestoreOption.allCases.count)
                DatabasePane(title: "Options") {
                    fileSelection
                    ForEach(RestoreOption.allCases.filter(visibleOptions.contains)) { option in
                        restoreOption(option)
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            DatabasePane(title: "") {
                connectionSelection
                if model.connected {
                    Button("Connection Details…") { showConnectionDetails.toggle() }
                }
                if !model.connected || showConnectionDetails {
                    Divider()
                    connectionFields(for: model)
                }
                Spacer(minLength: 0)
            }
            destinationPane(title: "")
        }
        .disabled(model.busy)
    }

    private func restoreOption(_ option: RestoreOption) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(option.rawValue).font(.caption.weight(.semibold))
                Spacer()
                Button {
                    visibleOptions.remove(option)
                    switch option {
                    case .encoding: importOptions.encoding = "utf8mb4"
                    case .packet: importOptions.packet = "default"
                    case .foreignKeys: importOptions.skipForeignKeyChecks = false
                    }
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove " + option.rawValue)
            }
            switch option {
            case .encoding:
                Picker("SQL input encoding", selection: $importOptions.encoding) {
                    Text("UTF-8 (utf8mb4)").tag("utf8mb4")
                    Text("MySQL utf8 (utf8mb3)").tag("utf8")
                    Text("Latin-1").tag("latin1")
                }
                .labelsHidden()
            case .packet:
                Picker("Maximum client packet", selection: $importOptions.packet) {
                    Text("Client Default").tag("default")
                    ForEach(["64", "128", "256", "512"], id: \.self) { Text($0 + " MiB").tag($0) }
                }
                .labelsHidden()
            case .foreignKeys:
                Toggle("Skip for this import", isOn: $importOptions.skipForeignKeyChecks)
                    .toggleStyle(.checkbox)
            }
        }
        .padding(.top, 4)
    }

    private var syncBody: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("From").font(.headline)
                Menu {
                    Section("MySQL connections") {
                        ForEach(sourceModel.availableEditions) { edition in
                            Button(edition.name) {
                                sourceMode = .database
                                sourceModel.chooseEdition(edition)
                            }
                        }
                    }
                    Divider()
                    Button("Choose SQL File…") { filePicker = true }
                    Button("Choose SQL Folder…") { chooseFolder(source: true) }
                } label: { endpointLabel(sourceEndpointTitle) }
                DatabasePane(title: "") {
                    DatabaseSearch(text: $sourceSearch, placeholder: sourceMode == .folder ? "Search dumps" : "Search databases")
                    switch sourceMode {
                    case .database:
                        if sourceModel.connected {
                            schemasList(items: sourceModel.schemas.filter(\.canRestore), search: sourceSearch,
                                        selected: sourceDatabase, connected: sourceModel.connected) { sourceDatabase = $0.name }
                        } else {
                            connectionFields(for: sourceModel)
                            if sourceModel.didFail { Text(sourceModel.output).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                            Spacer(minLength: 0)
                        }
                    case .file:
                        if let sourceFile {
                            Label(sourceFile.lastPathComponent, systemImage: "doc.text").lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    case .folder:
                        sourceFilesList
                    case .none:
                        empty("Choose a source connection, a SQL file, or a folder.")
                    }
                }
            }
            .frame(maxWidth: .infinity)
            Image(systemName: "arrow.right").foregroundStyle(.secondary).font(.title3)
                .padding(.top, 38)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text("To").font(.headline)
                Menu {
                    Section("MySQL connections") {
                        ForEach(model.availableEditions) { edition in
                            Button(edition.name) {
                                targetMode = .database
                                model.chooseEdition(edition)
                            }
                        }
                    }
                    Divider()
                    Button("Choose Output Folder…") { chooseFolder(source: false) }
                    Button("Choose Output File…") { chooseOutputFile() }
                        .disabled(syncSource == nil)
                } label: { endpointLabel(targetEndpointTitle) }
                switch targetMode {
                case .database:
                    if model.connected {
                        destinationPane(title: "")
                    } else {
                        DatabasePane(title: "") {
                            DatabaseSearch(text: $destinationSearch, placeholder: "Search databases")
                            connectionFields(for: model)
                            Spacer(minLength: 0)
                        }
                    }
                case .folder, .file:
                    DatabasePane(title: "") {
                        if let output = targetMode == .folder ? outputFolder : outputFile {
                            Label(output.path, systemImage: targetMode == .folder ? "folder" : "doc.text")
                                .font(.callout)
                                .lineLimit(3)
                                .textSelection(.enabled)
                        }
                        Spacer(minLength: 0)
                    }
                case .none:
                    DatabasePane(title: "") {
                        DatabaseSearch(text: $destinationSearch, placeholder: "Search databases")
                        empty("Choose a destination connection or an export location.")
                        Button("New Database…") { newDatabase = true }.disabled(!model.connected || targetMode != .database)
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .disabled(model.busy || sourceModel.busy)
    }

    private func endpointLabel(_ title: String) -> some View {
        HStack {
            Text(title).lineLimit(1)
            Spacer(minLength: 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    private var sourceEndpointTitle: String {
        switch sourceMode {
        case .none: "Choose a connection, folder, or file…"
        case .database: sourceModel.edition.name
        case .file: sourceFile?.lastPathComponent ?? "SQL file"
        case .folder: sourceFolder?.lastPathComponent ?? "SQL folder"
        }
    }

    private var targetEndpointTitle: String {
        switch targetMode {
        case .none: "Choose a connection, folder, or file…"
        case .database: model.edition.name
        case .folder: outputFolder?.lastPathComponent ?? "Output folder"
        case .file: outputFile?.lastPathComponent ?? "Output file"
        }
    }

    private var sourceFilesList: some View {
        let files = sourceFolderFiles.filter {
            sourceSearch.isEmpty || $0.lastPathComponent.localizedCaseInsensitiveContains(sourceSearch)
        }
        return Group {
            if files.isEmpty {
                empty("No SQL dumps match.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(files, id: \.self) { file in
                            DatabaseRow(title: file.lastPathComponent, detail: nil, icon: "doc.text", selected: sourceFile == file) {
                                sourceFile = file
                            }
                        }
                    }
                }
            }
        }
    }

    private func chooseFolder(source: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = !source
        panel.prompt = source ? "Choose Source Folder" : "Choose Output Folder"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            if source {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                do {
                    sourceFolderFiles = try FileManager.default.contentsOfDirectory(
                        at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
                    ).filter { file in
                        let name = file.lastPathComponent.lowercased()
                        return (name.hasSuffix(".sql") || name.hasSuffix(".sql.gz"))
                            && (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                    }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                    sourceFolder = url
                    sourceFile = nil
                    sourceMode = .folder
                } catch {
                    fileError = error.localizedDescription
                }
            } else {
                outputFolder = url
                targetMode = .folder
            }
        }
    }

    private func chooseOutputFile() {
        guard let source = syncSource else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = source.defaultFilename
        panel.allowedContentTypes = source.isCompressed
            ? [.gzip] : [UTType(filenameExtension: "sql") ?? .plainText]
        panel.canCreateDirectories = true
        panel.prompt = "Choose Output File"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            guard source.acceptsOutput(url) else {
                fileError = source.isCompressed ? "Choose a .sql.gz filename." : "Choose a .sql filename."
                return
            }
            outputFile = url
            targetMode = .file
        }
    }

    private var scheduleSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Schedule Sync").font(.title2.weight(.semibold))
            if let time = model.scheduledTime {
                Text(time, format: .dateTime.month().day().hour().minute())
                Text("The sync will run once while MAMP Media Setup stays open.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Cancel Scheduled Sync", role: .destructive) { model.cancelSchedule(); showingSchedule = false }
                    Spacer()
                    Button("Done") { showingSchedule = false }.keyboardShortcut(.defaultAction)
                }
            } else {
                DatePicker("Run sync at", selection: $scheduleDate, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                if let action = pendingAction {
                    Text(DatabaseReview(action: action, destination: model.transferConnection).details)
                        .foregroundStyle(.secondary)
                }
                Text("Keep MAMP Media Setup and MySQL open. The schedule and connection credentials stay in memory.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { showingSchedule = false }
                    Button("Schedule Sync") {
                        if let action = pendingAction { model.schedule(action, at: scheduleDate) }
                        showingSchedule = false
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(pendingAction == nil || scheduleDate <= Date())
                }
            }
        }
        .padding(22)
        .frame(width: 475)
    }

    private var revertBody: some View {
        VStack(spacing: 12) {
            connectionStrip
            DatabasePane(title: "Saved Restore Points") {
                if model.restorePoints.isEmpty {
                    empty(model.connected ? "No restore points for this server." : "Connect to the server to see its restore points.")
                } else {
                    ScrollView {
                        VStack(spacing: 5) {
                            ForEach(model.restorePoints) { snapshot in
                                DatabaseRow(
                                    title: snapshot.name,
                                    detail: snapshot.wasPresent ? "Saved database contents" : "Database did not exist",
                                    icon: "clock.arrow.circlepath", selected: snapshot.id == snapshotID
                                ) { snapshotID = snapshot.id }
                                .overlay(alignment: .trailing) {
                                    Text(snapshot.date, format: .dateTime.month().day().hour().minute())
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .padding(.trailing, 9)
                                        .allowsHitTesting(false)
                                }
                            }
                        }
                    }
                }
            }
        }
        .disabled(model.busy)
    }

    private var connectionStrip: some View {
        DisclosureGroup(isExpanded: Binding(
            get: { !model.connected || showConnectionDetails },
            set: { showConnectionDetails = $0 }
        )) {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 7) {
                    Picker("Connection", selection: Binding(get: { model.edition }, set: model.chooseEdition)) {
                        ForEach(model.availableEditions) { Text($0.name).tag($0) }
                    }
                    Picker("MySQL client", selection: $model.client) {
                        ForEach(DatabaseClient.allCases) { Text($0.title).tag($0) }
                    }
                    .onChange(of: model.client) { _, _ in model.clearConnection() }
                }
                .frame(maxWidth: .infinity)
                connectionFields(for: model).frame(maxWidth: .infinity)
            }
            .padding(.top, 10)
        } label: {
            Label(model.connected ? model.edition.name : "Connect to Local MySQL", systemImage: "server.rack")
                .font(.subheadline.weight(.semibold))
        }
        .padding(12)
        .background(.quaternary.opacity(0.52), in: RoundedRectangle(cornerRadius: 12))
    }

    @State private var showConnectionDetails = false

    private var connectionSelection: some View {
        VStack(alignment: .leading, spacing: 6) {
            DatabaseSearch(text: $connectionSearch, placeholder: "Search connections")
            ForEach(model.availableEditions.filter {
                connectionSearch.isEmpty || $0.name.localizedCaseInsensitiveContains(connectionSearch)
            }) { edition in
                DatabaseRow(title: edition.name, detail: nil,
                            icon: "server.rack", selected: model.edition == edition) {
                    model.chooseEdition(edition)
                }
            }
        }
    }

    private func connectionFields(for target: DatabaseModel) -> some View {
        @Bindable var connection = target
        return VStack(alignment: .leading, spacing: 7) {
            Picker("Protocol", selection: $connection.transport) {
                ForEach(DatabaseTransport.allCases) { Text($0.title).tag($0) }
            }
            .onChange(of: connection.transport) { _, _ in connection.clearConnection() }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 7) {
                GridRow {
                    Text("Socket Path")
                    TextField("Unix socket", text: $connection.socket)
                        .accessibilityLabel("Socket Path")
                        .disabled(connection.transport != .socket)
                        .onChange(of: connection.socket) { _, _ in connection.clearConnection() }
                }
                GridRow {
                    Text("TCP Port")
                    TextField("Port", text: $connection.tcpPort)
                        .accessibilityLabel("TCP Port")
                        .disabled(connection.transport != .tcp)
                        .onChange(of: connection.tcpPort) { _, _ in connection.clearConnection() }
                }
            }
            .font(.caption)
            TextField("Username", text: $connection.username)
                .onChange(of: connection.username) { _, _ in connection.clearConnection() }
            SecureField("Password", text: $connection.password)
                .onChange(of: connection.password) { _, _ in connection.clearConnection() }
            Button(connection.connected ? "Refresh Databases" : "Connect") {
                Task { await connection.connect(); showConnectionDetails = false }
            }
            .disabled(connection.username.isEmpty)
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.small)
    }

    private var fileSelection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("SQL Dump").font(.subheadline.weight(.semibold))
            if let sourceFile {
                Label(sourceFile.lastPathComponent, systemImage: "doc.text")
                    .lineLimit(2)
                    .help(sourceFile.path)
            } else {
                Text("Select a .sql or .sql.gz file.").font(.caption).foregroundStyle(.secondary)
            }
            Button(sourceFile == nil ? "Choose SQL File…" : "Change SQL File…") { filePicker = true }
        }
    }

    private func destinationPane(title: String) -> some View {
        DatabasePane(title: title) {
            DatabaseSearch(text: $destinationSearch, placeholder: "Search databases")
            if let destination, !destination.exists {
                HStack {
                    Label(destination.name, systemImage: "plus.circle")
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    Button { self.destination = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear new database")
                }
                .padding(7)
                .background(accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            }
            schemasList(items: model.schemas, search: destinationSearch,
                        selected: destination?.exists == true ? destination?.name : nil) {
                destination = DatabaseDestination(schema: $0)
            }
            Button("New Database…") { newDatabase = true }
                .disabled(!model.connected)
        }
    }

    private func schemasList(
        items: [DatabaseSchema], search: String, selected: String?, connected: Bool? = nil,
        select: @escaping (DatabaseSchema) -> Void
    ) -> some View {
        let displayed = items.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        return Group {
            if displayed.isEmpty {
                empty((connected ?? model.connected) ? "No databases match." : "Connect to list databases.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(displayed) { schema in
                            DatabaseRow(title: schema.name, detail: nil,
                                        icon: "cylinder", selected: selected?.utf8.elementsEqual(schema.name.utf8) == true) { select(schema) }
                                .disabled(!schema.canRestore)
                                .opacity(schema.canRestore ? 1 : 0.53)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func empty(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .multilineTextAlignment(.center)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()
            if !model.status.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    if model.busy { ProgressView().controlSize(.small) }
                    else {
                        Image(systemName: model.didFail ? "exclamationmark.circle" : "info.circle")
                            .foregroundStyle(model.didFail ? .orange : accent)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(model.status).font(.caption.weight(.semibold))
                        if !model.output.isEmpty {
                            ScrollView {
                                Text(model.output.trimmingCharacters(in: .newlines))
                                    .font(.system(.caption2, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(minHeight: 28, idealHeight: 42, maxHeight: 65)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
            }
            HStack {
                Button(model.canCancel ? "Cancel Operation" : model.busy ? "Working…" : "Cancel") {
                    if model.canCancel { model.cancelTransfer() } else { dismiss() }
                }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.busy && !model.canCancel)
                Spacer()
                if mode == .restore {
                    Button("Open Sync Database…") { mode = .sync }
                        .disabled(model.busy)
                }
                if mode == .sync {
                    Button(model.scheduledTime == nil ? "Schedule…" : "Scheduled Sync…") {
                        scheduleDate = Date().addingTimeInterval(300)
                        showingSchedule = true
                    }
                    .disabled(model.busy || (pendingAction == nil && model.scheduledTime == nil))
                }
                Button(mode == .sync ? "Sync Now" : mode == .revert ? "Review Revert…" : "Start Restore…") {
                    confirmation = pendingAction.map { DatabaseReview(action: $0, destination: model.transferConnection) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(pendingAction == nil)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 13)
        }
    }
}

private struct DatabasePane<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !title.isEmpty {
                Text(title).font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.secondary.opacity(0.27)).allowsHitTesting(false) }
    }
}

private struct DatabaseSearch: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
            }
        }
        .font(.callout)
        .padding(7)
        .background(.quaternary.opacity(0.55), in: Capsule())
    }
}

private struct DatabaseRow: View {
    let title: String
    let detail: String?
    let icon: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).lineLimit(1)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(selected ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct NewDatabaseSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var encoding = "-"
    @State private var collation = "-"
    @FocusState private var nameFocused: Bool
    let collations: [String: [String]]
    let nameExists: (String) -> Bool
    let select: (DatabaseDestination) -> Void

    private var collationsForEncoding: [String] {
        if encoding == "-" { return collations.values.flatMap { $0 }.sorted() }
        return collations[encoding] ?? []
    }

    private var valid: Bool {
        !name.isEmpty && name.count <= 64 && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
            && !name.contains(where: { "./\\".contains($0) || $0.isNewline })
            && DatabaseSchema(name: name, encoding: "", collation: "").canRestore
            && !nameExists(name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("New Database")
                .font(.title2.weight(.semibold))
                .frame(maxWidth: .infinity)
            Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Name")
                    TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                        .labelsHidden().focused($nameFocused)
                }
                GridRow {
                    Text("Encoding")
                    Picker("Encoding", selection: $encoding) {
                        Text("Server Default").tag("-")
                        ForEach(collations.keys.sorted(), id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onChange(of: encoding) { _, _ in collation = "-" }
                }
                GridRow {
                    Text("Collation")
                    Picker("Collation", selection: $collation) {
                        Text("Default for Encoding").tag("-")
                        ForEach(collationsForEncoding, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text("The database is created when you confirm the restore or sync.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("OK") {
                    select(DatabaseDestination(name: name, encoding: encoding, collation: collation))
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!valid)
            }
        }
        .padding(23)
        .frame(width: 445)
        .onAppear { nameFocused = true }
    }
}
