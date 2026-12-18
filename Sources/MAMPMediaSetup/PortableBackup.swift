import CryptoKit
import Darwin
import Foundation

enum BackupKind: String, Codable, Sendable {
    case site = "Sites"
    case database = "Databases"
    case php = "PHP"
    case extra = "Other Files"

    var icon: String {
        switch self {
        case .site: "folder"
        case .database: "cylinder"
        case .php: "slider.horizontal.3"
        case .extra: "doc"
        }
    }
}

struct BackupEntry: Codable, Hashable, Sendable {
    let path: [String]
    let size: Int64
    let sha256: String?
    let permissions: Int?

    init(path: [String], size: Int64, sha256: String?, permissions: Int? = nil) {
        self.path = path
        self.size = size
        self.sha256 = sha256
        self.permissions = permissions
    }
}

struct BackupItem: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    let kind: BackupKind
    let name: String
    let encoding: String?
    let collation: String?
    let entries: [BackupEntry]
    let rootPermissions: Int?
    let login: BackupLogin.Envelope?

    init(id: UUID, kind: BackupKind, name: String, encoding: String?, collation: String?,
         entries: [BackupEntry], rootPermissions: Int? = nil, login: BackupLogin.Envelope? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.encoding = encoding
        self.collation = collation
        self.entries = entries
        self.rootPermissions = rootPermissions
        self.login = login
    }

    var folderName: String {
        let slug = String(name.prefix(72).map {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "-"
        })
        return "\(slug.isEmpty ? "Item" : slug)-\(id.uuidString.lowercased())"
    }
}

struct BackupManifest: Codable, Sendable {
    static let filename = "MAMP-Backup.json"
    let format: Int
    let created: Date
    let items: [BackupItem]
}

struct BackupFolder: Sendable {
    let staging: URL
    let final: URL
}

struct BackupError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum PortableBackup {
    static func begin(in parent: URL, sourceRoots: [URL]) throws -> BackupFolder {
        try validateDirectory(parent)
        for source in sourceRoots where contains(parent, in: source) {
            throw BackupError("Choose a backup destination outside the selected site or folder.")
        }
        let id = UUID().uuidString.lowercased()
        let stamp = Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash))
        let backup = BackupFolder(
            staging: parent.appendingPathComponent(".mamp-backup-\(id)", isDirectory: true),
            final: parent.appendingPathComponent("MAMP Backup \(stamp)-\(id.prefix(8))", isDirectory: true)
        )
        try makeDirectory(backup.staging)
        return backup
    }

    static func itemFolder(in folder: URL, item: BackupItem) -> URL {
        folder.appendingPathComponent(item.kind.rawValue, isDirectory: true)
            .appendingPathComponent(item.folderName, isDirectory: true)
    }

    static func prepareItem(in folder: URL, item: BackupItem) throws -> URL {
        let target = itemFolder(in: folder, item: item)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return target
    }

    static func copy(_ source: URL, kind: BackupKind, name: String, into folder: URL) throws -> BackupItem {
        try validateItemName(name)
        let item = BackupItem(id: UUID(), kind: kind, name: name, encoding: nil, collation: nil, entries: [])
        let target = try prepareItem(in: folder, item: item)
        let values = try metadata(source)
        if kind == .php || kind == .database {
            guard values.isRegularFile == true else { throw BackupError("Choose a regular PHP or SQL file.") }
        } else if kind == .site, values.isDirectory != true {
            throw BackupError("Choose a site folder.")
        }
        var entries: [BackupEntry] = []
        if values.isDirectory == true {
            try copyDirectory(source, into: target, path: [], root: source, ancestors: [], entries: &entries)
        } else if values.isRegularFile == true {
            let sourceName = kind == .php ? "php.ini" : source.lastPathComponent
            try validateComponent(sourceName)
            entries.append(try copyFile(source, to: target.appendingPathComponent(sourceName), path: [sourceName]))
        } else {
            throw BackupError("Choose a regular file or folder.")
        }
        let rootPermissions = values.isDirectory == true ? try permissions(at: source) : nil
        return BackupItem(id: item.id, kind: item.kind, name: item.name, encoding: nil, collation: nil,
                          entries: entries, rootPermissions: rootPermissions)
    }

    private struct Index: Codable {
        struct Item: Codable {
            let id: UUID
            let kind: BackupKind
            let name: String
            let encoding: String?
            let collation: String?
            let entryCount: Int
            let login: BackupLogin.Envelope?
            let rootPermissions: Int?

            init(_ item: BackupItem) {
                id = item.id
                kind = item.kind
                name = item.name
                encoding = item.encoding
                collation = item.collation
                entryCount = item.entries.count
                login = item.login
                rootPermissions = item.rootPermissions
            }
        }

        let format: Int
        let created: Date
        let items: [Item]
    }

    private struct Format: Decodable {
        let format: Int
    }

    private static let indexDirectory = "File Index"
    // Bound each JSON decode even when one site contains millions of entries.
    private static let entriesPerChunk = 512
    private static let maximumIndexFileSize = 64 * 1024 * 1024

    static func finish(_ backup: BackupFolder, items: [BackupItem], instructions: String) throws -> URL {
        guard !items.isEmpty else { throw BackupError("Select at least one backup item.") }
        guard Set(items.map(\.id)).count == items.count else {
            throw BackupError("The backup contains duplicate item identifiers.")
        }
        for item in items { try validateItemName(item.name) }
        let index = Index(format: 2, created: .now, items: items.map(Index.Item.init))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let directory = backup.staging.appendingPathComponent(indexDirectory, isDirectory: true)
        try makeDirectory(directory)
        for item in items {
            for offset in stride(from: 0, to: item.entries.count, by: entriesPerChunk) {
                try TransferControl.current?.check()
                let count = min(entriesPerChunk, item.entries.count - offset)
                let chunk = Array(item.entries[offset..<(offset + count)])
                let data = try encoder.encode(chunk)
                try data.write(to: chunkURL(in: directory, id: item.id, offset: offset), options: .atomic)
            }
        }
        let data = try encoder.encode(index)
        guard data.count <= maximumIndexFileSize else {
            throw BackupError("The backup contains too much item metadata.")
        }
        try data.write(to: backup.staging.appendingPathComponent(BackupManifest.filename), options: .atomic)
        try instructions.write(to: backup.staging.appendingPathComponent("RESTORE.md"), atomically: true, encoding: .utf8)
        try FileManager.default.moveItem(at: backup.staging, to: backup.final)
        return backup.final
    }

    static func read(at folder: URL, selecting selection: UUID? = nil) throws -> BackupManifest {
        try validateDirectory(folder)
        let data = try readIndexFile(folder.appendingPathComponent(BackupManifest.filename))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest: BackupManifest
        switch try decoder.decode(Format.self, from: data).format {
        case 1:
            manifest = try decoder.decode(BackupManifest.self, from: data)
        case 2:
            let index = try decoder.decode(Index.self, from: data)
            guard !index.items.isEmpty, Set(index.items.map(\.id)).count == index.items.count else {
                throw BackupError("This backup format is unsupported or its index is invalid.")
            }
            let directory = folder.appendingPathComponent(indexDirectory, isDirectory: true)
            try validateDirectory(directory)
            let selected = index.items.filter { selection == nil || $0.id == selection }
            guard !selected.isEmpty else {
                throw BackupError("The selected item is missing. Reopen the backup and review its contents.")
            }
            let items = try selected.map { item in
                guard item.entryCount >= 0 else { throw BackupError("A backup item has an invalid file count.") }
                var entries: [BackupEntry] = []
                while entries.count < item.entryCount {
                    try TransferControl.current?.check()
                    let url = chunkURL(in: directory, id: item.id, offset: entries.count)
                    let chunk = try decoder.decode([BackupEntry].self, from: readIndexFile(url))
                    guard chunk.count == min(entriesPerChunk, item.entryCount - entries.count) else {
                        throw BackupError("A backup file index has an invalid number of entries.")
                    }
                    entries.append(contentsOf: chunk)
                }
                return BackupItem(id: item.id, kind: item.kind, name: item.name, encoding: item.encoding,
                                  collation: item.collation, entries: entries, rootPermissions: item.rootPermissions, login: item.login)
            }
            manifest = BackupManifest(format: index.format, created: index.created, items: items)
        default:
            throw BackupError("This backup format is unsupported.")
        }
        guard !manifest.items.isEmpty, Set(manifest.items.map(\.id)).count == manifest.items.count else {
            throw BackupError("This backup format is unsupported or its index is invalid.")
        }
        for item in manifest.items { try validate(item) }
        return manifest
    }

    private static func chunkURL(in directory: URL, id: UUID, offset: Int) -> URL {
        directory.appendingPathComponent("\(id.uuidString.lowercased())-\(offset / entriesPerChunk).json")
    }

    private static func readIndexFile(_ url: URL) throws -> Data {
        let values = try metadata(url)
        guard values.isRegularFile == true, let size = values.fileSize, size <= maximumIndexFileSize else {
            throw BackupError("Choose a complete MAMP backup folder with a valid file index.")
        }
        return try Data(contentsOf: url)
    }

    static func restore(_ item: BackupItem, from folder: URL, to destination: URL,
                        replaceExisting: Bool) throws -> (previous: URL?, installed: RestoreDestination) {
        let parent = destination.deletingLastPathComponent()
        try validateDirectory(parent)
        guard !contains(parent, in: folder), !contains(folder, in: destination) else {
            throw BackupError("Choose a restore destination outside the backup folder.")
        }
        let original = try restoreDestination(at: destination)
        guard original == nil || replaceExisting else {
            throw BackupError("The destination folder already exists. Choose another name or confirm replacement.")
        }

        let files = FileManager.default
        let stage = parent.appendingPathComponent(".mamp-restore-\(UUID().uuidString)", isDirectory: true)
        try makeDirectory(stage)
        var discardStage = true
        var changedDirectories: [URL] = []
        defer {
            if discardStage {
                try? setPermissions(0o700, at: stage)
                for directory in changedDirectories.reversed() {
                    try? setPermissions(0o700, at: directory)
                }
                try? files.removeItem(at: stage)
            }
        }
        try BackupArchive.materialize(item, from: folder, into: stage)
        for entry in item.entries where entry.sha256 != nil {
            try TransferControl.current?.check()
            if let mode = entry.permissions { try setPermissions(mode, at: entryURL(in: stage, path: entry.path)) }
        }
        // Keep parent folders traversable until every child has had its permissions restored.
        let directories = item.entries.filter { $0.sha256 == nil && $0.permissions != nil }
            .sorted { $0.path.count > $1.path.count }
        for entry in directories {
            try TransferControl.current?.check()
            guard let mode = entry.permissions else { continue }
            let directory = entryURL(in: stage, path: entry.path)
            try setPermissions(mode, at: directory)
            changedDirectories.append(directory)
        }
        try setPermissions(original?.permissions ?? item.rootPermissions ?? 0o755, at: stage)
        guard let installed = try restoreDestination(at: stage), try restoreDestination(at: destination) == original else {
            throw BackupError("The restore destination changed while the backup was being checked. Select it again and retry.")
        }

        try TransferControl.current?.commit()
        guard original != nil else {
            try files.moveItem(at: stage, to: destination)
            discardStage = false
            return (nil, installed)
        }

        let backup = parent.appendingPathComponent(previousFolderName(for: destination))
        if renamex_np(stage.path, destination.path, UInt32(RENAME_SWAP)) == 0 {
            // After the exchange, the staging path contains the user's original folder.
            discardStage = false
            do {
                try files.moveItem(at: stage, to: backup)
                return (backup, installed)
            } catch {
                return (stage, installed)
            }
        }
        let swapError = errno
        guard swapError == ENOTSUP else {
            throw POSIXError(POSIXErrorCode(rawValue: swapError) ?? .EIO)
        }

        // Some external filesystems cannot exchange directory entries.
        try files.moveItem(at: destination, to: backup)
        do {
            try files.moveItem(at: stage, to: destination)
            discardStage = false
            return (backup, installed)
        } catch {
            do { try files.moveItem(at: backup, to: destination) }
            catch { throw BackupError("The original files are still available at \(backup.path).") }
            throw error
        }
    }

    struct RestoreDestination: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let permissions: Int
    }

    static func restoreDestination(at url: URL) throws -> RestoreDestination? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            let error = errno
            if error == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else {
            throw BackupError("Choose a regular folder or a new name for the restore destination.")
        }
        return RestoreDestination(device: info.st_dev, inode: info.st_ino, permissions: Int(info.st_mode & 0o777))
    }

    private static func previousFolderName(for destination: URL) -> String {
        var remainingBytes = 180
        let prefix = destination.lastPathComponent.prefix { character in
            remainingBytes -= String(character).utf8.count
            return remainingBytes >= 0
        }
        return "\(prefix.isEmpty ? "MAMP" : String(prefix))-before-restore-\(UUID().uuidString.prefix(8))"
    }

    static func materialize(_ item: BackupItem, from folder: URL, into destination: URL) throws {
        try validate(item)
        try validateDirectory(folder)
        try validateDirectory(folder.appendingPathComponent(item.kind.rawValue, isDirectory: true))
        let source = itemFolder(in: folder, item: item)
        try validateDirectory(source)
        for entry in item.entries {
            var input = source
            try TransferControl.current?.check()
            var output = destination
            for component in entry.path.dropLast() {
                input = input.appendingPathComponent(component, isDirectory: true)
                output = output.appendingPathComponent(component, isDirectory: true)
                try validateDirectory(input)
            }
            let name = entry.path[entry.path.count - 1]
            input.appendPathComponent(name)
            output.appendPathComponent(name)
            if entry.sha256 == nil {
                try validateDirectory(input)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            } else {
                try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                let values = try metadata(input)
                guard values.isRegularFile == true, values.fileSize.map(Int64.init) == entry.size else {
                    throw BackupError("The file size or type differs from the backup index for \(entry.path.joined(separator: "/")).")
                }
                try FileManager.default.copyItem(at: input, to: output)
                let restored = try fingerprint(output, path: entry.path)
                guard restored.size == entry.size, restored.sha256 == entry.sha256 else {
                    throw BackupError("The checksum failed for \(entry.path.joined(separator: "/")). Download or copy the backup again.")
                }
            }
        }
    }

    static func fileEntry(_ url: URL, path: [String]) throws -> BackupEntry {
        try fingerprint(url, path: path)
    }

    private static func validateItemName(_ name: String) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !name.contains(where: \.isNewline) else { throw BackupError("A backup item has an invalid name.") }
    }

    static func validate(_ item: BackupItem) throws {
        try validateItemName(item.name)
        if let mode = item.rootPermissions, !(0...0o777).contains(mode) {
            throw BackupError("A backup folder has invalid permissions.")
        }
        var paths: [[String]: Bool] = [:]
        for entry in item.entries {
            try TransferControl.current?.check()
            guard !entry.path.isEmpty, entry.path.count <= 128, entry.size >= 0 else {
                throw BackupError("A backup contains an invalid or conflicting path.")
            }
            if let mode = entry.permissions, !(0...0o777).contains(mode) {
                throw BackupError("A backup entry has invalid permissions.")
            }
            let path = entry.path.map(portableKey)
            guard paths.updateValue(entry.sha256 != nil, forKey: path) == nil else {
                throw BackupError("A backup contains an invalid or conflicting path.")
            }
            try entry.path.forEach(validateComponent)
            if let sha = entry.sha256 {
                guard sha.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
                    throw BackupError("A backup has an invalid checksum.")
                }
            } else if entry.size != 0 {
                throw BackupError("A backup directory has invalid metadata.")
            }
        }
        for path in paths.keys {
            try TransferControl.current?.check()
            var parent = path.dropLast()
            while !parent.isEmpty {
                if let isFile = paths[Array(parent)] {
                    guard !isFile else { throw BackupError("A backup lists a file as a parent directory.") }
                    break
                }
                parent = parent.dropLast()
            }
        }
        let fixedName = item.kind == .database ? "database.sql" : item.kind == .php ? "php.ini" : nil
        if let fixedName, item.entries.count != 1 || item.entries.first?.path != [fixedName]
            || item.entries.first?.sha256 == nil {
            throw BackupError("A database or PHP file is missing from the backup index.")
        }
    }

    private static func copyDirectory(_ source: URL, into target: URL, path: [String], root: URL,
                                      ancestors: Set<URL>, entries: inout [BackupEntry]) throws {
        let canonical = source.resolvingSymlinksInPath().standardizedFileURL
        guard !ancestors.contains(canonical) else { throw BackupError("A symbolic link loops back to an enclosing folder: \(source.path).") }
        let ancestors = ancestors.union([canonical])
        let children = try FileManager.default.contentsOfDirectory(at: source,
            includingPropertiesForKeys: nil, options: []).sorted { $0.lastPathComponent < $1.lastPathComponent }
        var seen = Set<String>()
        for child in children where child.lastPathComponent != ".DS_Store" && child.lastPathComponent != "Icon\r" {
            let name = child.lastPathComponent
            try TransferControl.current?.check()
            try validateComponent(name)
            guard seen.insert(portableKey(name)).inserted else {
                throw BackupError("Names differing only by case cannot share a portable folder: \(child.path).")
            }
            let childPath = path + [name]
            guard childPath.count <= 128 else { throw BackupError("A site folder is nested too deeply.") }
            let dest = target.appendingPathComponent(name)
            let isLink = try child.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true
            let payload = isLink ? child.resolvingSymlinksInPath() : child
            guard !isLink || contains(payload, in: root) else {
                throw BackupError("This symbolic link points outside the selected folder: \(child.path). Choose its target separately.")
            }
            let values = try metadata(payload)
            if values.isDirectory == true {
                try makeDirectory(dest)
                entries.append(BackupEntry(path: childPath, size: 0, sha256: nil, permissions: try permissions(at: payload)))
                try copyDirectory(payload, into: dest, path: childPath, root: root, ancestors: ancestors, entries: &entries)
            } else if values.isRegularFile == true {
                entries.append(try copyFile(payload, to: dest, path: childPath))
            } else {
                throw BackupError("This site contains a special file: \(child.path).")
            }
        }
    }

    private static func copyFile(_ input: URL, to output: URL, path: [String]) throws -> BackupEntry {
        let entry = try fingerprint(input, path: path)
        try FileManager.default.copyItem(at: input, to: output)
        let actual = try fingerprint(output, path: path)
        guard actual == entry else { throw BackupError("A file changed while being copied: \(input.lastPathComponent).") }
        return BackupEntry(path: actual.path, size: actual.size, sha256: actual.sha256,
                           permissions: try permissions(at: input))
    }

    private static func entryURL(in folder: URL, path: [String]) -> URL {
        path.reduce(folder) { $0.appendingPathComponent($1) }
    }

    private static func permissions(at url: URL) throws -> Int? {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber).map { $0.intValue & 0o777 }
    }

    private static func setPermissions(_ mode: Int, at url: URL) throws {
        guard chmod(url.path, mode_t(mode)) == 0 else {
            let error = errno
            if error == ENOTSUP { return }
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
    }

    private static func fingerprint(_ url: URL, path: [String]) throws -> BackupEntry {
        guard try metadata(url).isRegularFile == true else { throw BackupError("Expected a regular file: \(url.path).") }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        var size: Int64 = 0
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            try TransferControl.current?.check()
            size += Int64(chunk.count)
            hash.update(data: chunk)
        }
        return BackupEntry(path: path, size: size, sha256: hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    static func validateComponent(_ name: String) throws {
        let forbidden = CharacterSet(charactersIn: "<>:\"/\\|?*").union(.controlCharacters)
        let reserved = "^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(\\.|$)"
        guard !name.isEmpty, name.utf8.count <= 255, !name.hasSuffix("."), !name.hasSuffix(" "),
              name.rangeOfCharacter(from: forbidden) == nil,
              name.range(of: reserved, options: [.regularExpression, .caseInsensitive]) == nil else {
            throw BackupError("This name cannot be moved safely between Mac and Windows: \(name).")
        }
    }

    private static func portableKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func metadata(_ url: URL) throws -> URLResourceValues {
        let values = try url.resourceValues(forKeys: [
            .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey,
            .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey
        ])
        if values.isSymbolicLink == true {
            throw BackupError("Choose a direct file or folder instead of a symbolic link: \(url.path).")
        }
        if values.isUbiquitousItem == true, values.ubiquitousItemDownloadingStatus == .notDownloaded {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            throw BackupError("A file is still in iCloud. In Finder, choose Download Now for the backup and then retry.")
        }
        return values
    }

    private static func validateDirectory(_ url: URL) throws {
        guard try metadata(url).isDirectory == true else { throw BackupError("Choose a readable folder: \(url.path).") }
    }

    private static func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    static func contains(_ child: URL, in root: URL) -> Bool {
        let path = child.resolvingSymlinksInPath().standardizedFileURL
        let parent = root.resolvingSymlinksInPath().standardizedFileURL
        if path.pathComponents.starts(with: parent.pathComponents) { return true }
        // Existing directories may have alternate spellings on case-insensitive volumes.
        var relationship: FileManager.URLRelationship = .other
        try? FileManager.default.getRelationship(&relationship, ofDirectoryAt: parent, toItemAt: path)
        return relationship == .contains || relationship == .same
    }
}
