import AppKit
import Observation

struct BackupInput: Identifiable, Sendable {
    let id = UUID()
    let kind: BackupKind
    let name: String
    let source: URL
}

@MainActor
@Observable
final class BackupModel {
    let database = DatabaseModel()
    private(set) var working = false
    private(set) var message = ""
    private(set) var didFail = false
    private(set) var manifest: BackupManifest?
    private(set) var backupDirectory: URL?
    private(set) var revealedItem: URL?
    private(set) var restoredSite: URL?

    var busy: Bool { working || database.busy }

    func backup(to parent: URL, files: [BackupInput], databases: [DatabaseSchema]) async {
        guard !busy else { return }
        clearFeedback()
        await perform("Creating backup…") {
            let parentScoped = parent.startAccessingSecurityScopedResource()
            defer { if parentScoped { parent.stopAccessingSecurityScopedResource() } }
            let work = try await Task.detached(priority: .userInitiated) {
                try PortableBackup.begin(in: parent, sourceRoots: files.map(\.source))
            }.value
            defer { try? FileManager.default.removeItem(at: work.staging) }
            var items: [BackupItem] = []
            for input in files {
                message = "Backing up \(input.name)…"
                items.append(try await Task.detached(priority: .userInitiated) {
                    let scoped = input.source.startAccessingSecurityScopedResource()
                    defer { if scoped { input.source.stopAccessingSecurityScopedResource() } }
                    return try PortableBackup.copy(input.source, kind: input.kind, name: input.name, into: work.staging)
                }.value)
            }
            if !databases.isEmpty {
                guard let connection = database.transferConnection else {
                    throw BackupError("Connect to MySQL before backing up databases.")
                }
                for schema in databases {
                    message = "Exporting \(schema.name)…"
                    let item = BackupItem(id: UUID(), kind: .database, name: schema.name,
                                          encoding: schema.encoding, collation: schema.collation, entries: [])
                    let section = try PortableBackup.prepareItem(in: work.staging, item: item)
                    let dump = section.appendingPathComponent("database.sql")
                    guard await database.perform(.export(.schema(schema.name, connection), dump)) else {
                        throw BackupError(database.busy ? "Another database operation is running." : database.output)
                    }
                    let entry = try await Task.detached(priority: .utility) {
                        try PortableBackup.fileEntry(dump, path: ["database.sql"])
                    }.value
                    items.append(BackupItem(id: item.id, kind: item.kind, name: item.name,
                                            encoding: item.encoding, collation: item.collation, entries: [entry]))
                }
            }
            let captured = items
            let completed = try await Task.detached(priority: .utility) {
                try PortableBackup.finish(work, items: captured, instructions: Self.instructions)
            }.value
            revealedItem = completed
            message = "Saved \(captured.count) backup items to \(completed.lastPathComponent)."
        }
    }

    func open(_ directory: URL) async -> Bool {
        guard !busy else { return false }
        clearFeedback()
        await perform("Reading backup…") {
            let info = try await Task.detached(priority: .utility) {
                let scoped = directory.startAccessingSecurityScopedResource()
                defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
                return try PortableBackup.read(at: directory)
            }.value
            manifest = info
            backupDirectory = directory
            message = "Opened a backup with \(info.items.count) items."
        }
        return !didFail
    }

    func restoreFiles(_ item: BackupItem, to parent: URL, name: String, replace: Bool) async {
        guard !busy, let folder = backupDirectory, item.kind == .site || item.kind == .extra else { return }
        clearFeedback()
        await perform("Checking and restoring \(item.name)…") {
            try PortableBackup.validateComponent(name)
            let target = parent.appendingPathComponent(name, isDirectory: true)
            let previous = try await Task.detached(priority: .userInitiated) {
                let folderScope = folder.startAccessingSecurityScopedResource()
                let parentScope = parent.startAccessingSecurityScopedResource()
                defer {
                    if folderScope { folder.stopAccessingSecurityScopedResource() }
                    if parentScope { parent.stopAccessingSecurityScopedResource() }
                }
                return try PortableBackup.restore(item, from: folder, to: target, replaceExisting: replace)
            }.value
            revealedItem = target
            restoredSite = item.kind == .site ? target : nil
            message = previous.map { "Restored \(name). The previous folder is at \($0.path)." }
                ?? "Restored \(name) to \(parent.path)."
        }
    }

    func restorePHP(_ item: BackupItem, edition: Edition, version: String) async {
        guard !busy, let folder = backupDirectory, item.kind == .php else { return }
        clearFeedback()
        await perform("Checking and restoring PHP settings…") {
            let result = try await Task.detached(priority: .userInitiated) {
                let stage = try Self.stage(item, from: folder)
                defer { try? FileManager.default.removeItem(at: stage) }
                let paths = try PHPRestoreSettings.paths(edition: edition, version: version)
                return try PHPRestoreSettings.restore(from: stage.appendingPathComponent("php.ini"), to: paths)
            }.value
            revealedItem = result.1
            message = "Restored \(result.0) PHP settings. Restart the selected MAMP web server to load them."
        }
    }

    func restoreDatabase(_ item: BackupItem, name: String, replace: Bool, useDefaults: Bool) async {
        guard !busy, let folder = backupDirectory, item.kind == .database,
              let connection = database.transferConnection else { return }
        clearFeedback()
        await perform("Checking and restoring \(name)…") {
            guard !name.isEmpty else { throw BackupError("Enter the destination database name.") }
            let existing = database.schema(named: name)
            if let existing, (!replace || !existing.canRestore) {
                throw BackupError("Choose a new database name or explicitly enable replacement for an existing user database.")
            }
            let sourcePair = (item.encoding ?? "-", item.collation ?? "-")
            let available = database.collations[sourcePair.0]?.contains(sourcePair.1) == true
            guard existing != nil || useDefaults || available else {
                throw BackupError("The target MySQL server does not support the saved collation. Choose destination defaults to continue.")
            }
            let defaults = useDefaults ? ("-", "-") : sourcePair
            let target = existing.map(DatabaseDestination.init(schema:))
                ?? DatabaseDestination(name: name, encoding: defaults.0, collation: defaults.1)
            let stage = try await Task.detached(priority: .userInitiated) { try Self.stage(item, from: folder) }.value
            defer { try? FileManager.default.removeItem(at: stage) }
            guard database.transferConnection == connection else {
                throw BackupError("The destination connection changed. Reconnect and retry.")
            }
            let dump = stage.appendingPathComponent("database.sql")
            guard await database.perform(.restore(target, .stagedSQL(dump), sync: false)) else {
                throw BackupError(database.busy ? "Another database operation is running." : database.output)
            }
            message = "Restored \(target.name). The previous state is available under Database → Revert Restore."
        }
    }

    func registerSite(host: String) async {
        guard !busy, let restoredSite else { return }
        await perform("Adding the restored site to MAMP PRO…") {
            try await Task.detached(priority: .userInitiated) {
                try MAMPProSSL.createSite(hostname: host, documentRoot: restoredSite, enableSSL: false)
            }.value
            message = "MAMP PRO added the restored site. Review its PHP and database settings in MAMP PRO."
        }
    }

    func clearFeedback() {
        message = ""
        didFail = false
        revealedItem = nil
        restoredSite = nil
    }

    private func perform(_ progress: String, _ block: () async throws -> Void) async {
        working = true
        didFail = false
        message = progress
        defer { working = false }
        do { try await block() }
        catch {
            didFail = true
            message = error.localizedDescription
        }
    }

    private nonisolated static func stage(_ item: BackupItem, from folder: URL) throws -> URL {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let stage = FileManager.default.temporaryDirectory
            .appendingPathComponent("MAMPBackup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            try PortableBackup.materialize(item, from: folder, into: stage)
            return stage
        } catch {
            try? FileManager.default.removeItem(at: stage)
            throw error
        }
    }

    private nonisolated static let instructions = """
        # Restore this MAMP backup

        Keep the whole backup folder together, including MAMP-Backup.json and the File Index folder. If you moved it through iCloud Drive, wait for the full folder to download. Use exFAT for a USB drive shared by Mac and Windows. This folder can contain application secrets and database data. Keep it private. Site links within the selected folder are stored as ordinary files or directories.

        ## Mac with MAMP Media Setup

        Open Backup → Backup & Restore, then Restore. Open this folder and select an item. Restore sites to a document root, connect to the destination MySQL server for database items, and select the destination PHP edition and version for PHP items. The app verifies the selected files before restoring them.

        ## Windows or another computer

        - Sites: Copy the contents of the matching folder under Sites into the destination site’s document root. Set that folder in MAMP or create a site in MAMP PRO and assign its document root.
        - Databases: Use the dump named database.sql under Databases. This is a single-database mysqldump which declares its original database name. Check the name and use a fresh target or save a separate backup before importing into an existing database. Import the trusted dump with MAMP’s phpMyAdmin or MySQL client. Use a compatible MySQL release and collation. Existing DEFINER accounts may need to be recreated or adapted on the destination.
        - PHP: Open the matching php.ini under PHP as a reference. Copy the values you need into the destination’s active php.ini or MAMP PRO PHP template. Keep the destination’s extension names, paths and server-specific settings, then restart the web server.
        - Other Files: Copy the needed files from Other Files. Review paths and settings before using Apache, Nginx or other platform-specific configuration.

        Recreate hostnames, HTTPS certificates, database users and any dependencies for the destination installation.
        """
}
