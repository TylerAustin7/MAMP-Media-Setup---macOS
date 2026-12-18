import Foundation
import Observation

enum DatabaseSheet: String, Identifiable {
    case restore, sync, revert
    var id: Self { self }
}

enum DatabaseEdition: String, CaseIterable, Identifiable {
    case mamp, pro, local
    var id: Self { self }

    var name: String {
        switch self {
        case .mamp: "MAMP"
        case .pro: "MAMP PRO"
        case .local: "Local MySQL"
        }
    }

    var port: Int {
        let value: Int
        switch self {
        case .mamp:
            value = UserDefaults(suiteName: "de.appsolute.MAMP")?.integer(forKey: "mySqlPort") ?? 0
        case .pro:
            value = UserDefaults(suiteName: "de.appsolute.mamppro")?.integer(forKey: "portMySQL") ?? 0
        case .local:
            value = 0
        }
        return value > 0 ? value : 8889
    }
}

enum DatabaseTransport: String, CaseIterable, Identifiable {
    case socket, tcp
    var id: Self { self }
    var title: String { self == .socket ? "Unix socket" : "TCP · localhost" }
}

enum DatabaseClient: String, CaseIterable, Identifiable {
    case auto, mysql8 = "80", mysql57 = "57"
    var id: Self { self }
    var title: String {
        switch self {
        case .auto: "Automatic"
        case .mysql8: "MySQL 8.0"
        case .mysql57: "MySQL 5.7"
        }
    }
}

struct DatabaseSchema: Identifiable, Equatable {
    let name: String
    let encoding: String
    let collation: String
    // MySQL can store visually identical names with different UTF-8 bytes.
    var id: Data { Data(name.utf8) }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.encoding == rhs.encoding && lhs.collation == rhs.collation
    }

    var canRestore: Bool {
        let canonical = name.lowercased()
        return !["mysql", "sys", "information_schema", "performance_schema", "ndbinfo"].contains(canonical)
            && !canonical.hasPrefix("mamp_restore_internal_")
    }
}

struct DatabaseServer {
    let identifier: String
    let version: String
    let directory: String
    let lowerCaseTableNames: Int

    func schemaNamesMatch(_ first: String, _ second: String) -> Bool {
        if lowerCaseTableNames == 0 { return first.utf8.elementsEqual(second.utf8) }
        return first.lowercased().utf8.elementsEqual(second.lowercased().utf8)
    }
}

struct DatabaseSnapshot: Identifiable {
    let id: String
    let server: String
    let name: String
    let wasPresent: Bool
    let date: Date
    let cause: String
    let reviewedRecord: String
}

struct DatabaseDestination: Equatable {
    let name: String
    let encoding: String
    let collation: String
    let exists: Bool

    init(schema: DatabaseSchema) {
        self.init(name: schema.name, encoding: schema.encoding, collation: schema.collation, exists: true)
    }

    init(name: String, encoding: String, collation: String, exists: Bool = false) {
        self.name = name
        self.encoding = encoding
        self.collation = collation
        self.exists = exists
    }
}

struct DatabaseTransferConnection: Equatable {
    let arguments: [String]
    let identifier: String
    let passwordLine: String

    // MySQL credentials and socket paths are byte-sensitive. Swift String
    // equality alone can equate distinct Unicode encodings of a password.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.identifier == rhs.identifier &&
        lhs.arguments.elementsEqual(rhs.arguments) { $0.utf8.elementsEqual($1.utf8) } &&
        lhs.passwordLine.utf8.elementsEqual(rhs.passwordLine.utf8)
    }
}

struct DatabaseImportOptions: Equatable {
    var encoding = "utf8mb4"
    var packet = "default"
    var skipForeignKeyChecks = false

    var arguments: [String] { [encoding, packet, skipForeignKeyChecks ? "skip" : "preserve"] }
}

enum DatabaseSource: Equatable {
    case file(URL)
    case stagedSQL(URL)
    case schema(String, DatabaseTransferConnection)

    var label: String {
        switch self {
        case let .file(url), let .stagedSQL(url): url.lastPathComponent
        case let .schema(name, _): name
        }
    }

    var defaultFilename: String {
        switch self {
        case let .file(url), let .stagedSQL(url): url.lastPathComponent
        case let .schema(name, _): name + ".sql"
        }
    }

    var isCompressed: Bool { defaultFilename.lowercased().hasSuffix(".sql.gz") }

    func acceptsOutput(_ url: URL) -> Bool {
        url.lastPathComponent.lowercased().hasSuffix(isCompressed ? ".sql.gz" : ".sql")
    }
}

enum DatabaseAction: Identifiable {
    case restore(DatabaseDestination, DatabaseSource, sync: Bool, options: DatabaseImportOptions = .init())
    case export(DatabaseSource, URL)
    case revert(DatabaseSnapshot)

    var id: String {
        switch self {
        case let .restore(target, source, _ , _): target.name + "|" + source.label
        case let .export(_, url): url.path
        case let .revert(snapshot): snapshot.id
        }
    }

    var verb: String {
        switch self {
        case let .restore(target, _, sync, _): target.exists ? "Replace Database" : (sync ? "Sync Database" : "Restore Database")
        case .export: "Export SQL"
        case .revert: "Revert Database"
        }
    }

    var details: String {
        switch self {
        case let .restore(target, source, _, _):
            if target.exists {
                "Replace \(target.name) with \(source.label)? The current database will be backed up first. Pause anything writing to \(target.name) while this runs."
            } else {
                "Create \(target.name) from \(source.label)? A revert point will let you remove the new database later."
            }
        case let .export(source, url):
            "Export \(source.label) to \(url.lastPathComponent)? Choose a new filename if the destination already exists."
        case let .revert(snapshot):
            if snapshot.wasPresent {
                "Replace \(snapshot.name) with its saved state? The current database, if present, will be backed up first."
            } else {
                "Remove \(snapshot.name) to restore its previous absent state? Its current contents will be backed up first."
            }
        }
    }

    var needsDestinationConnection: Bool {
        if case .export = self { return false }
        return true
    }

    var notice: ActivityNotice { needsDestinationConnection ? .restores : .backups }
}

struct DatabaseReview {
    let action: DatabaseAction
    let destination: DatabaseTransferConnection?

    var details: String {
        guard action.needsDestinationConnection, let destination, destination.arguments.count == 5 else {
            return action.details
        }
        let args = destination.arguments
        let endpoint = args[1] == "tcp" ? "127.0.0.1:\(args[2])" : args[2]
        let edition = DatabaseEdition(rawValue: args[0])?.name ?? args[0]
        return "\(action.details)\n\nDestination: \(edition) at \(endpoint) as \(args[3])."
    }

    func matches(_ connection: DatabaseTransferConnection?) -> Bool {
        !action.needsDestinationConnection || (destination != nil && destination == connection)
    }
}

@MainActor
@Observable
final class DatabaseModel {
    private let notifyOperations: Bool

    init(notifyOperations: Bool = true) {
        self.notifyOperations = notifyOperations
    }

    private(set) var availableEditions: [DatabaseEdition] = []
    var edition: DatabaseEdition = .mamp
    var transport: DatabaseTransport = .socket
    var socket = "/Applications/MAMP/tmp/mysql/mysql.sock"
    var tcpPort = String(DatabaseEdition.mamp.port)
    var username = "root"
    var password = "" {
        didSet {
            if !password.utf8.elementsEqual(oldValue.utf8) { clearConnection() }
        }
    }
    var client = DatabaseClient.auto

    private(set) var server: DatabaseServer?
    private(set) var schemas: [DatabaseSchema] = []
    private(set) var collations: [String: [String]] = [:]
    private(set) var snapshots: [DatabaseSnapshot] = []
    private(set) var status = ""
    private(set) var output = ""
    private(set) var busy = false
    private var transfer: TransferControl?
    private(set) var wasCanceled = false
    var canCancel: Bool { transfer != nil }

    func cancelTransfer() {
        if transfer?.cancel() == true {
            status = "Canceling after the current database step…"
        }
    }
    private(set) var didFail = false
    private var catalogConnection: [String]?
    private var connectionRevision = 0
    private(set) var scheduledTime: Date?
    @ObservationIgnored private var scheduledTask: Task<Void, Never>?
    @ObservationIgnored var otherOperationInProgress: () -> Bool = { false }

    var connectionArguments: [String] {
        [edition.rawValue, transport.rawValue,
         transport == .socket ? socket : tcpPort, username, client.rawValue]
    }

    private func matchesConnection(_ arguments: [String]) -> Bool {
        availableEditions.contains(edition) &&
        arguments.elementsEqual(connectionArguments) { $0.utf8.elementsEqual($1.utf8) }
    }

    var connected: Bool {
        guard server != nil, let catalogConnection else { return false }
        return matchesConnection(catalogConnection)
    }
    var transferConnection: DatabaseTransferConnection? {
        guard connected, let server, let passwordLine = try? credentialInput() else { return nil }
        return DatabaseTransferConnection(arguments: connectionArguments, identifier: server.identifier, passwordLine: passwordLine)
    }

    func schemaNamesMatch(_ first: String, _ second: String) -> Bool {
        server?.schemaNamesMatch(first, second) ?? first.utf8.elementsEqual(second.utf8)
    }

    func schema(named name: String) -> DatabaseSchema? {
        schemas.first { $0.name.utf8.elementsEqual(name.utf8) }
            ?? schemas.first { schemaNamesMatch($0.name, name) }
    }

    var restorePoints: [DatabaseSnapshot] {
        guard let server else { return [] }
        return snapshots.filter { $0.server == server.identifier }
    }

    func configureInstallations(_ supported: [Edition]) {
        availableEditions = supported.compactMap { DatabaseEdition(rawValue: $0.rawValue) }
        guard !availableEditions.isEmpty else {
            clearConnection()
            return
        }
        availableEditions.append(.local)
        if !availableEditions.contains(edition), let available = availableEditions.first {
            chooseEdition(available)
        }
    }

    func chooseEdition(_ value: DatabaseEdition) {
        guard value != edition, availableEditions.contains(value) else { return }
        edition = value
        tcpPort = String(value.port)
        if value != .local { socket = "/Applications/MAMP/tmp/mysql/mysql.sock" }
        clearConnection()
    }

    func clearConnection() {
        connectionRevision &+= 1
        server = nil
        catalogConnection = nil
        schemas = []
        collations = [:]
    }

    func connect() async {
        guard !busy, !username.isEmpty, availableEditions.contains(edition) else { return }
        busy = true
        didFail = false
        status = "Connecting to MySQL…"
        output = ""
        clearConnection()
        defer { busy = false }
        do {
            try await queryCatalog(with: connectionArguments)
            status = "Connected to MySQL \(server?.version ?? "")"
            await refreshHistory()
        } catch {
            clearConnection()
            didFail = true
            status = "Could not connect to MySQL."
            output = error.localizedDescription
        }
    }

    func schedule(_ action: DatabaseAction, at date: Date) {
        let interval = date.timeIntervalSinceNow
        guard interval > 0, scheduledTask == nil, !busy else { return }
        let destination = transferConnection
        guard !action.needsDestinationConnection || destination != nil else {
            didFail = true
            status = "Connect to MySQL before scheduling this operation."
            output = status
            return
        }
        didFail = false
        output = ""
        scheduledTime = date
        status = "Sync scheduled for \(date.formatted(date: .abbreviated, time: .shortened))."
        scheduledTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.scheduledTask = nil
            self.scheduledTime = nil
            guard !self.busy, !self.otherOperationInProgress(),
                  !action.needsDestinationConnection || self.transferConnection == destination else {
                let reason = "Scheduled sync skipped because the connection changed or another operation is running."
                // A skipped timer must not turn the active transfer into a failure.
                if self.busy {
                    self.append(reason)
                } else {
                    self.didFail = true
                    self.status = reason
                }
                if self.notifyOperations {
                    action.notice.post("Scheduled sync skipped", body: "Review the connection and schedule in MAMP Media Setup.")
                }
                return
            }
            await self.perform(DatabaseReview(action: action, destination: destination))
        }
    }

    func cancelSchedule() {
        scheduledTask?.cancel()
        scheduledTask = nil
        scheduledTime = nil
        status = "Scheduled sync canceled."
    }

    @discardableResult
    func perform(_ action: DatabaseAction) async -> Bool {
        await perform(DatabaseReview(action: action, destination: transferConnection))
    }

    @discardableResult
    func perform(_ review: DatabaseReview) async -> Bool {
        guard !busy else { return false }
        let nested = TransferControl.current != nil
        let control = TransferControl.current ?? TransferControl()
        transfer = control
        wasCanceled = false
        defer { transfer = nil }
        return await withTaskCancellationHandler {
            await TransferControl.$current.withValue(control) { await execute(review, nested: nested) }
        } onCancel: {
            control.cancel()
        }
    }

    private func execute(_ review: DatabaseReview, nested: Bool) async -> Bool {
        let action = review.action
        let destination = review.destination
        guard !busy else { return false }
        defer {
            if notifyOperations {
                let notice = action.notice
                if wasCanceled {
                    notice.post("Operation canceled", body: status)
                } else {
                    notice.finished(action.verb, failed: didFail)
                }
            }
        }
        guard review.matches(transferConnection) else {
            didFail = true
            status = "Reconnect to MySQL and review the destination before running this operation."
            output = status
            return false
        }
        busy = true
        status = "Running \(action.verb.lowercased())…"
        didFail = false
        output = ""
        defer { busy = false }
        do {
            try transfer?.check()
            switch action {
            case let .export(source, url):
                try await export(source, to: url, nested: nested)
            case let .restore(target, source, sync, options):
                guard let destination else { return false }
                try await restore(target, from: source, using: destination, sync: sync, options: options)
            case let .revert(snapshot):
                guard let destination else { return false }
                let command = ["revert"] + destination.arguments + [snapshot.id, snapshot.reviewedRecord]
                try await runDatabase(command, input: destination.passwordLine)
            }
            status = "Database operation complete."
        } catch is CancellationError {
            wasCanceled = true
            status = "Canceled. No destination changes were kept."
            append(status)
        } catch {
            didFail = true
            status = "Operation stopped. Review the details below."
            append(error.localizedDescription)
        }
        if let destination, action.needsDestinationConnection, transferConnection == destination {
            do {
                try await queryCatalog(with: destination.arguments, expectedServer: destination.identifier)
            } catch {
                clearConnection()
                append("Reconnect to refresh the database list. \(error.localizedDescription)")
            }
            await refreshHistory()
        }
        return !didFail && !wasCanceled
    }

    private func restore(_ target: DatabaseDestination, from source: DatabaseSource,
                         using connection: DatabaseTransferConnection, sync: Bool,
                         options: DatabaseImportOptions) async throws {
        let sourceArguments: [String]
        var scopedFile: URL?
        var workingDirectory: URL?
        defer {
            scopedFile?.stopAccessingSecurityScopedResource()
            if let workingDirectory { try? FileManager.default.removeItem(at: workingDirectory) }
        }
        switch source {
        case let .file(url):
            if url.startAccessingSecurityScopedResource() { scopedFile = url }
            sourceArguments = ["file", url.path]
        case let .stagedSQL(url):
            sourceArguments = ["staged-sql", url.path]
        case let .schema(name, sourceConnection):
            if sourceConnection.identifier == connection.identifier && schemaNamesMatch(name, target.name) {
                throw SetupProcess.Failure.command("Choose a different destination database.")
            }
            // Use the in-server shortcut only when both sides chose the same
            // login and endpoint. Otherwise export with the source credentials.
            if sourceConnection == connection {
                sourceArguments = ["schema", name]
            } else {
                let directory = try transferDirectory(in: FileManager.default.temporaryDirectory)
                workingDirectory = directory
                let dump = directory.appendingPathComponent("source.sql")
                try await createExport(of: source, at: dump)
                sourceArguments = ["staged-sql", dump.path]
            }
        }
        guard transferConnection == connection else {
            throw SetupProcess.Failure.command("The destination changed during preparation. Reconnect before restoring.")
        }
        let command = ["restore"] + connection.arguments + [target.name, target.encoding, target.collation]
            + sourceArguments + [sync ? "sync" : "restore", target.exists ? "replace" : "new", connection.identifier]
            + options.arguments
        try await runDatabase(command, input: connection.passwordLine)
    }

    private func export(_ source: DatabaseSource, to destination: URL, nested: Bool) async throws {
        guard source.acceptsOutput(destination) else {
            throw SetupProcess.Failure.command(source.isCompressed
                ? "Choose a .sql.gz output file for this compressed dump."
                : "Choose a .sql output file for this uncompressed dump.")
        }
        let parent = destination.deletingLastPathComponent()
        let accessing = parent.startAccessingSecurityScopedResource()
        defer { if accessing { parent.stopAccessingSecurityScopedResource() } }
        let directory = try transferDirectory(in: parent)
        defer { try? FileManager.default.removeItem(at: directory) }
        let staged = directory.appendingPathComponent("export.sql")
        try await createExport(of: source, at: staged)
        // ZIP backups still have to encrypt the login and verify the archive.
        if nested { try transfer?.check() } else { try transfer?.commit() }
        // Moving within the output directory keeps a partial dump out of the requested destination.
        try FileManager.default.moveItem(at: staged, to: destination)
        append("Saved \(destination.path).")
    }

    private func transferDirectory(in parent: URL) throws -> URL {
        let directory = parent.appendingPathComponent(".mamp-media-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }

    private func createExport(of source: DatabaseSource, at staging: URL) async throws {
        switch source {
        case let .file(url), let .stagedSQL(url):
            try await Task.detached(priority: .utility) {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                let input = url.resolvingSymlinksInPath()
                guard try input.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw SetupProcess.Failure.command("Choose a readable SQL dump file.")
                }
                try FileManager.default.copyItem(at: input, to: staging)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
                let file = try FileHandle(forReadingFrom: staging)
                defer { try? file.close() }
                guard let header = try file.read(upToCount: 2), !header.isEmpty else {
                    throw SetupProcess.Failure.command("The SQL dump is empty.")
                }
                guard (header == Data([0x1f, 0x8b])) == source.isCompressed else {
                    throw SetupProcess.Failure.command("The dump’s contents do not match its .sql or .sql.gz filename.")
                }
                if source.isCompressed {
                    try TLSProcess.run("/usr/bin/gzip", ["-t", "--", staging.path])
                }
            }.value
        case let .schema(name, sourceConnection):
            guard FileManager.default.createFile(atPath: staging.path, contents: nil,
                                                 attributes: [.posixPermissions: 0o600]) else {
                throw SetupProcess.Failure.command("Could not create a temporary export file.")
            }
            try await runDatabase(["export"] + sourceConnection.arguments
                                  + [name, sourceConnection.identifier, staging.path], input: sourceConnection.passwordLine)
        }
    }

    private func runDatabase(_ command: [String], input: String) async throws {
        try transfer?.check()
        let writes = command.first == "restore" || command.first == "revert"
        let directory = writes ? try BackupArchive.temporaryFolder() : nil
        let decision = directory?.appendingPathComponent("decision")
        defer {
            if let directory {
                transfer?.endSQL()
                try? FileManager.default.removeItem(at: directory)
            }
        }
        if let decision { try transfer?.beginSQL(at: decision) }
        let code = try await SetupProcess.runScript("database", command, input: input, transferDecision: decision) { [weak self] line in
            self?.append(line)
        }
        if writes && code == 125 { throw CancellationError() }
        if code != 0 { throw SetupProcess.Failure.command("MySQL operation exited with status \(code).") }
    }

    private func credentialInput() throws -> String {
        guard !password.contains(where: \.isNewline), !password.contains("\0") else {
            throw SetupProcess.Failure.command("Enter a password without line breaks or null characters.")
        }
        return password + "\n"
    }

    private func append(_ line: String) {
        output += line + "\n"
        if output.utf8.count > 48_000 { output = String(output.suffix(24_000)) }
    }

    private func queryCatalog(with arguments: [String], expectedServer: String? = nil) async throws {
        guard matchesConnection(arguments) else {
            throw SetupProcess.Failure.command("The MySQL connection changed. Connect again to refresh the database list.")
        }
        let revision = connectionRevision
        var result: [String] = []
        let code = try await SetupProcess.runScript(
            "database", ["catalog"] + arguments, input: credentialInput()
        ) { result.append($0) }
        guard code == 0 else { throw SetupProcess.Failure.command(result.joined(separator: "\n")) }
        guard revision == connectionRevision, matchesConnection(arguments) else {
            throw SetupProcess.Failure.command("The MySQL connection changed. Connect again to refresh the database list.")
        }
        var current: DatabaseServer?
        var loaded: [DatabaseSchema] = []
        var encodings: [String: [String]] = [:]
        for line in result {
            let fields = line.components(separatedBy: "\t")
            if fields.count == 5 && fields[0] == "server",
               let lowerCaseTableNames = Int(fields[4]), (0...2).contains(lowerCaseTableNames) {
                current = DatabaseServer(identifier: fields[1], version: fields[2], directory: fields[3],
                                         lowerCaseTableNames: lowerCaseTableNames)
            } else if fields.count == 4 && fields[0] == "schema" {
                loaded.append(DatabaseSchema(name: fields[1], encoding: fields[2], collation: fields[3]))
            } else if fields.count == 3 && fields[0] == "collation" {
                encodings[fields[1], default: []].append(fields[2])
            }
        }
        guard let current else { throw SetupProcess.Failure.command("MySQL did not return a server identity.") }
        if let expectedServer, current.identifier != expectedServer {
            throw SetupProcess.Failure.command("The MySQL server changed since this operation began.")
        }
        server = current
        schemas = loaded
        collations = encodings
        catalogConnection = arguments
    }

    private func refreshHistory() async {
        do {
            try await loadHistory()
        } catch {
            snapshots = []
            append(error.localizedDescription)
        }
    }

    private func loadHistory() async throws {
        var loaded: [DatabaseSnapshot] = []
        let formatter = ISO8601DateFormatter()
        let code = try await SetupProcess.runScript("database", ["history"]) { line in
            let values = line.components(separatedBy: "\t")
            guard values.count == 9, UUID(uuidString: values[0]) != nil,
                  ["present", "absent"].contains(values[3]),
                  let date = formatter.date(from: values[6]) else { return }
            loaded.append(DatabaseSnapshot(id: values[0], server: values[1], name: values[2],
                                           wasPresent: values[3] == "present", date: date, cause: values[7],
                                           reviewedRecord: line))
        }
        guard code == 0 else { throw SetupProcess.Failure.command("The restore point history could not be read.") }
        snapshots = loaded.sorted { $0.date > $1.date }
    }
}
