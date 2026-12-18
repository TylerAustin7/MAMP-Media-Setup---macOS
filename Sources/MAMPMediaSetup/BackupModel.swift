import AppKit
import Observation
import UniformTypeIdentifiers

enum CloudBackupFolder {
    static var drive: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    static func prepare(in root: URL) throws -> URL {
        let files = FileManager.default
        guard let values = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else {
            throw BackupError("iCloud Drive is unavailable. Enable it in System Settings or choose another location.")
        }
        let folder = root.appendingPathComponent("MAMP Media Setup", isDirectory: true)
        do {
            // Never create a local imitation of the iCloud Drive root.
            try files.createDirectory(at: folder, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
        } catch CocoaError.fileWriteFileExists {
            // Reuse the folder only after checking its type below.
        }
        let details = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isWritableKey])
        guard details.isDirectory == true, details.isSymbolicLink != true, details.isWritable == true else {
            throw BackupError("MAMP Media Setup in iCloud Drive must be a writable folder, not a file or link.")
        }
        return folder
    }

    @MainActor
    static func installIcon(on folder: URL, badge: NSImage) async -> Bool {
        // Finder stores custom folder icons in a hidden Icon file ending with a carriage return.
        let iconFile = folder.appendingPathComponent("Icon\r")
        let exists = await Task.detached(priority: .utility) {
            FileManager.default.fileExists(atPath: iconFile.path)
        }.value
        if exists { return true }
        let base = NSWorkspace.shared.icon(for: .folder)
        let image = NSImage(size: NSSize(width: 512, height: 512), flipped: false) { bounds in
            base.draw(in: bounds)
            badge.draw(in: NSRect(x: 138, y: 86, width: 236, height: 236))
            return true
        }
        guard let data = image.tiffRepresentation else { return false }
        return await Task.detached(priority: .utility) {
            guard let icon = NSImage(data: data) else { return false }
            return NSWorkspace.shared.setIcon(icon, forFile: folder.path, options: [])
        }.value
    }
}

struct BackupInput: Identifiable, Sendable {
    let id = UUID()
    let kind: BackupKind
    let name: String
    let source: URL
    var proTemplate: URL? = nil

    func currentSource() throws -> URL {
        guard let proTemplate else { return source }
        try MAMPProTemplates.check(proTemplate)
        if FileManager.default.fileExists(atPath: proTemplate.path) { return proTemplate }
        guard source != proTemplate else {
            throw BackupError("The selected MAMP PRO template was removed. Add the PHP settings again.")
        }
        return source
    }

    func copy(into staging: URL) throws -> BackupItem {
        let url = try currentSource()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let item = try PortableBackup.copy(url, kind: kind, name: name, into: staging)
        if kind == .php {
            guard try currentSource() == url else {
                throw BackupError("MAMP PRO changed the PHP settings during backup. Save your changes and try again.")
            }
            try verifyPHP(item)
        }
        return item
    }

    func verifyPHP(_ item: BackupItem) throws {
        let url = try currentSource()
        guard kind == .php, item.kind == .php, let saved = item.entries.first,
              try PortableBackup.fileEntry(url, path: saved.path).sha256 == saved.sha256,
              try currentSource() == url else {
            throw BackupError("The PHP settings changed during backup. Save your changes and try again.")
        }
    }
}

@MainActor
@Observable
final class BackupModel {
    let database = DatabaseModel(notifyOperations: false)
    private(set) var working = false
    private(set) var message = ""
    private(set) var didFail = false
    private(set) var manifest: BackupManifest?
    private(set) var backupDirectory: URL?
    private(set) var revealedItem: URL?
    private(set) var restoredSite: (url: URL, identity: PortableBackup.RestoreDestination)?

    var busy: Bool { working || database.busy }
    @ObservationIgnored var databaseOperationInProgress: () -> Bool = { false }
    private var transfer: TransferControl?
    private(set) var wasCanceled = false
    var canCancel: Bool { transfer != nil }
    private var priorLogin: BackupLogin?

    func cancelTransfer() {
        if transfer?.cancel() == true {
            message = "Canceling after the current step. Waiting for cleanup…"
        }
    }

    func undoLogin() {
        guard let priorLogin else { return }
        database.clearConnection()
        database.username = priorLogin.username
        database.password = priorLogin.password
        self.priorLogin = nil
    }

    func backup(to destination: URL, files: [BackupInput], databases: [DatabaseSchema],
                loginPassphrase: String? = nil) async {
        guard !busy else { return }
        clearFeedback()
        await perform("Creating backup…", notice: .backups) {
            let connection = databases.isEmpty ? nil : database.transferConnection
            guard databases.isEmpty || (connection != nil && databases.allSatisfy({
                $0.canRestore && database.schema(named: $0.name) == $0
            })) else {
                throw BackupError("Reconnect to MySQL and review the selected databases before backing up.")
            }
            let scoped = destination.startAccessingSecurityScopedResource()
            defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
            let work = try await TransferControl.worker(priority: .userInitiated) {
                let parent = destination.deletingLastPathComponent()
                let sources = try files.map { try $0.currentSource() }
                for source in sources where PortableBackup.contains(parent, in: source) {
                    throw BackupError("Save the ZIP outside the site or folder you’re backing up.")
                }
                return try PortableBackup.begin(in: FileManager.default.temporaryDirectory, sourceRoots: sources)
            }.value
            defer { try? FileManager.default.removeItem(at: work.staging) }
            var items: [BackupItem] = []
            for input in files {
                message = "Backing up \(input.name)…"
                items.append(try await TransferControl.worker(priority: .userInitiated) {
                    try input.copy(into: work.staging)
                }.value)
            }
            if let connection {
                let credentials = BackupLogin(username: database.username, password: database.password)
                for schema in databases {
                    guard database.transferConnection == connection else {
                        throw BackupError("The MySQL connection changed during backup. Reconnect and try again.")
                    }
                    message = "Exporting \(schema.name)…"
                    let item = BackupItem(id: UUID(), kind: .database, name: schema.name,
                                          encoding: schema.encoding, collation: schema.collation, entries: [])
                    let section = try PortableBackup.prepareItem(in: work.staging, item: item)
                    let dump = section.appendingPathComponent("database.sql")
                    guard await database.perform(.export(.schema(schema.name, connection), dump)) else {
                        if database.wasCanceled { throw CancellationError() }
                        throw BackupError(database.busy ? "Another database operation is running." : database.output)
                    }
                    let entry = try await TransferControl.worker(priority: .utility) {
                        try PortableBackup.fileEntry(dump, path: ["database.sql"])
                    }.value
                    let login = try await TransferControl.worker(priority: .utility) { () throws -> BackupLogin.Envelope? in
                        guard let loginPassphrase else { return nil }
                        guard let digest = entry.sha256 else {
                            throw BackupError(String(localized: "The SQL dump is missing its checksum."))
                        }
                        return try credentials.seal(passphrase: loginPassphrase, id: item.id, name: item.name, digest: digest)
                    }.value
                    items.append(BackupItem(id: item.id, kind: item.kind, name: item.name,
                                            encoding: item.encoding, collation: item.collation, entries: [entry], login: login))
                }
            }
            let captured = items
            message = "Compressing and verifying the ZIP archive…"
            try await TransferControl.worker(priority: .utility) {
                let folder = try PortableBackup.finish(work, items: captured, instructions: Self.instructions)
                defer { try? FileManager.default.removeItem(at: folder) }
                try BackupArchive.publish(folder, to: destination) {
                    // Database exports and compression can outlast a PHP template edit.
                    for (input, item) in zip(files, captured) where input.kind == .php {
                        try input.verifyPHP(item)
                    }
                }
            }.value
            revealedItem = destination
            message = "Saved \(captured.count) backup items to \(destination.lastPathComponent)."
        }
    }

    func closeBackup() {
        guard !busy else { return }
        undoLogin()
        manifest = nil
        backupDirectory = nil
        clearFeedback()
    }

    func open(_ directory: URL) async -> Bool {
        guard !busy else { return false }
        closeBackup()
        await perform("Reading backup…", cancellable: true) {
            let info = try await TransferControl.worker(priority: .utility) {
                let scoped = directory.startAccessingSecurityScopedResource()
                defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
                return try BackupArchive.read(directory)
            }.value
            try TransferControl.current?.commit()
            manifest = info
            backupDirectory = directory
            message = "Opened a backup with \(info.items.count) items."
        }
        return !didFail && !wasCanceled
    }

    func restoreFiles(_ item: BackupItem, to parent: URL, name: String, replace: Bool) async {
        guard !busy, let folder = backupDirectory, item.kind == .site || item.kind == .extra else { return }
        clearFeedback()
        await perform("Checking and restoring \(item.name)…", notice: .restores) {
            try PortableBackup.validateComponent(name)
            let target = parent.appendingPathComponent(name, isDirectory: true)
            let result = try await TransferControl.worker(priority: .userInitiated) {
                let folderScope = folder.startAccessingSecurityScopedResource()
                let parentScope = parent.startAccessingSecurityScopedResource()
                defer {
                    if folderScope { folder.stopAccessingSecurityScopedResource() }
                    if parentScope { parent.stopAccessingSecurityScopedResource() }
                }
                guard !PortableBackup.contains(folder, in: target) else {
                    throw BackupError("Choose a restore destination that does not contain the backup.")
                }
                return try PortableBackup.restore(item, from: folder, to: target, replaceExisting: replace)
            }.value
            revealedItem = target
            restoredSite = item.kind == .site ? (target, result.installed) : nil
            message = result.previous.map { "Restored \(name). The previous folder is at \($0.path)." }
                ?? "Restored \(name) to \(parent.path)."
        }
    }

    func restorePHP(_ item: BackupItem, edition: Edition, version: String) async {
        guard !busy, let folder = backupDirectory, item.kind == .php else { return }
        clearFeedback()
        await perform("Checking and restoring PHP settings…", notice: .restores) {
            let result = try await TransferControl.worker(priority: .userInitiated) {
                let stage = try Self.stage(item, from: folder)
                defer { try? FileManager.default.removeItem(at: stage) }
                let paths = try PHPRestoreSettings.paths(edition: edition, version: version)
                return try PHPRestoreSettings.restore(from: stage.appendingPathComponent("php.ini"), to: paths)
            }.value
            revealedItem = result.1
            message = "Restored \(result.0) PHP settings. Restart the selected MAMP web server to load them."
        }
    }

    func unlockLogin(_ item: BackupItem, passphrase: String) async {
        guard !busy, let folder = backupDirectory, item.login != nil, manifest?.items.contains(item) == true else { return }
        clearFeedback()
        undoLogin()
        priorLogin = BackupLogin(username: database.username, password: database.password)
        database.clearConnection()
        database.password = ""
        await perform(String(localized: "Unlocking saved MySQL login…")) {
            let login = try await TransferControl.worker(priority: .userInitiated) {
                let scoped = folder.startAccessingSecurityScopedResource()
                defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
                return try BackupArchive.withContents(of: folder, item: item, indexOnly: true) { _ in
                    try BackupLogin.unlock(item, passphrase: passphrase)
                }
            }.value
            database.username = login.username
            database.password = login.password
            message = String(localized: "Login filled. Check the destination server before connecting.")
        }
        if didFail || wasCanceled { undoLogin() }
    }

    func restoreDatabase(_ item: BackupItem, name: String, replace: Bool, useDefaults: Bool,
                         connection: DatabaseTransferConnection) async {
        guard !busy, let folder = backupDirectory, item.kind == .database else { return }
        clearFeedback()
        await perform("Checking and restoring \(name)…", notice: .restores) {
            guard database.transferConnection == connection else {
                throw BackupError("The destination connection changed. Reconnect and retry.")
            }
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
            let stage = try await TransferControl.worker(priority: .userInitiated) { try Self.stage(item, from: folder) }.value
            defer { try? FileManager.default.removeItem(at: stage) }
            guard database.transferConnection == connection else {
                throw BackupError("The destination connection changed. Reconnect and retry.")
            }
            let dump = stage.appendingPathComponent("database.sql")
            let review = DatabaseReview(action: .restore(target, .stagedSQL(dump), sync: false), destination: connection)
            guard await database.perform(review) else {
                if database.wasCanceled { throw CancellationError() }
                throw BackupError(database.busy ? "Another database operation is running." : database.output)
            }
            message = "Restored \(target.name). The previous state is available under Database → Revert Restore."
        }
        // Keep the original fields available until the user leaves this item.
        if didFail || wasCanceled { undoLogin() }
    }

    func registerSite(host: String) async {
        guard !busy, let restoredSite else { return }
        await perform("Adding the restored site to MAMP PRO…") {
            try await TransferControl.worker(priority: .userInitiated) {
                try MAMPProSSL.createSite(hostname: host, documentRoot: restoredSite.url, enableSSL: false,
                                          expectedRoot: restoredSite.identity)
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

    private func perform(_ progress: String, notice: ActivityNotice? = nil, cancellable: Bool = false,
                         _ block: () async throws -> Void) async {
        if notice != nil, databaseOperationInProgress() {
            didFail = true
            wasCanceled = false
            message = "A database operation is running. Wait for it to finish before starting a backup or restore."
            return
        }
        working = true
        didFail = false
        wasCanceled = false
        let control = cancellable || notice != nil ? TransferControl() : nil
        transfer = control
        message = progress
        defer {
            working = false
            transfer = nil
            let operation = notice == .backups ? "Backup" : "Restore"
            if wasCanceled {
                notice?.post("\(operation) canceled", body: message)
            } else {
                notice?.finished(operation, failed: didFail)
            }
        }
        do {
            try await withTaskCancellationHandler {
                try await TransferControl.$current.withValue(control) { try await block() }
            } onCancel: {
                control?.cancel()
            }
        } catch is CancellationError {
            wasCanceled = true
            message = "Canceled. No destination changes were kept."
        } catch {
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
            try BackupArchive.materialize(item, from: folder, into: stage)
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

        Open Backup → Backup & Restore, then Restore. Open the ZIP archive and select an item. If it is already extracted, use Open Legacy Folder. Restore sites to a document root, connect to the destination MySQL server for database items, and select the destination PHP edition and version for PHP items. The app verifies the selected files before restoring them.

        If you included a MySQL login, select its database and choose Unlock Login with your backup password. This fills the connection fields without creating or modifying any MySQL users. Only the saved login is encrypted.

        ## Windows or another computer

        Extract the ZIP before following these steps.

        - Sites: Copy the contents of the matching folder under Sites into the destination site’s document root. Set that folder in MAMP or create a site in MAMP PRO and assign its document root.
        - Databases: Use the dump named database.sql under Databases. This is a single-database mysqldump which declares its original database name. Check the name and use a fresh target or save a separate backup before importing into an existing database. Import the trusted dump with MAMP’s phpMyAdmin or MySQL client. Use a compatible MySQL release and collation. Existing DEFINER accounts may need to be recreated or adapted on the destination.
        - PHP: Open the matching php.ini under PHP as a reference. Copy the values you need into the destination’s active php.ini or MAMP PRO PHP template. Keep the destination’s extension names, paths and server-specific settings, then restart the web server.
        - Other Files: Copy the needed files from Other Files. Review paths and settings before using Apache, Nginx or other platform-specific configuration.

        Recreate hostnames, HTTPS certificates, database users and any dependencies for the destination installation.
        """
}
