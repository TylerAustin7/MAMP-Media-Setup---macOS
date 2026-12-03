import CryptoKit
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
}

struct BackupItem: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    let kind: BackupKind
    let name: String
    let encoding: String?
    let collation: String?
    let entries: [BackupEntry]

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
        let item = BackupItem(id: UUID(), kind: kind, name: name, encoding: nil, collation: nil, entries: [])
        let target = try prepareItem(in: folder, item: item)
        let values = try metadata(source)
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
        return BackupItem(id: item.id, kind: item.kind, name: item.name, encoding: nil, collation: nil, entries: entries)
    }

    static func finish(_ backup: BackupFolder, items: [BackupItem], instructions: String) throws -> URL {
        guard !items.isEmpty else { throw BackupError("Select at least one backup item.") }
        let manifest = BackupManifest(format: 1, created: .now, items: items)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(manifest)
        guard data.count <= 64 * 1024 * 1024 else {
            throw BackupError("The file index is too large for a single backup. Create separate backups for these sites.")
        }
        try data.write(to: backup.staging.appendingPathComponent(BackupManifest.filename), options: .atomic)
        try instructions.write(to: backup.staging.appendingPathComponent("RESTORE.md"), atomically: true, encoding: .utf8)
        try FileManager.default.moveItem(at: backup.staging, to: backup.final)
        return backup.final
    }

    static func read(at folder: URL) throws -> BackupManifest {
        try validateDirectory(folder)
        let url = folder.appendingPathComponent(BackupManifest.filename)
        let values = try metadata(url)
        guard values.isRegularFile == true, let size = values.fileSize, size <= 64 * 1024 * 1024 else {
            throw BackupError("Choose a complete MAMP backup folder with a valid manifest.")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(BackupManifest.self, from: Data(contentsOf: url))
        guard manifest.format == 1, !manifest.items.isEmpty,
              Set(manifest.items.map(\.id)).count == manifest.items.count else {
            throw BackupError("This backup format is unsupported or its index is invalid.")
        }
        for item in manifest.items { try validate(item) }
        return manifest
    }

    static func restore(_ item: BackupItem, from folder: URL, to destination: URL, replaceExisting: Bool) throws -> URL? {
        try validate(item)
        let parent = destination.deletingLastPathComponent()
        try validateDirectory(parent)
        guard !contains(destination, in: folder), !contains(folder, in: destination) else {
            throw BackupError("Choose a restore destination outside the backup folder.")
        }
        let stage = parent.appendingPathComponent(".mamp-restore-\(UUID().uuidString)", isDirectory: true)
        try makeDirectory(stage)
        defer { try? FileManager.default.removeItem(at: stage) }
        try materialize(item, from: folder, into: stage)
        var previous: URL?
        if FileManager.default.fileExists(atPath: destination.path) {
            guard replaceExisting else { throw BackupError("The destination folder already exists. Choose another name or confirm replacement.") }
            try validateDirectory(destination)
            let backup = parent.appendingPathComponent("\(destination.lastPathComponent)-before-restore-\(UUID().uuidString.prefix(8))")
            try FileManager.default.moveItem(at: destination, to: backup)
            previous = backup
        }
        do {
            let mode = previous.flatMap {
                (try? FileManager.default.attributesOfItem(atPath: $0.path)[.posixPermissions]) as? NSNumber
            }?.intValue ?? 0o755
            try FileManager.default.setAttributes([.posixPermissions: mode & 0o777], ofItemAtPath: stage.path)
            try FileManager.default.moveItem(at: stage, to: destination)
            return previous
        } catch {
            if let previous {
                do { try FileManager.default.moveItem(at: previous, to: destination) }
                catch { throw BackupError("The original files are still available at \(previous.path).") }
            }
            throw error
        }
    }

    static func materialize(_ item: BackupItem, from folder: URL, into destination: URL) throws {
        try validate(item)
        try validateDirectory(folder)
        try validateDirectory(folder.appendingPathComponent(item.kind.rawValue, isDirectory: true))
        let source = itemFolder(in: folder, item: item)
        try validateDirectory(source)
        for entry in item.entries {
            var input = source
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
                let actual = try copyFile(input, to: output, path: entry.path)
                guard actual == entry else {
                    throw BackupError("The checksum failed for \(entry.path.joined(separator: "/")). Download or copy the backup again.")
                }
            }
        }
    }

    static func fileEntry(_ url: URL, path: [String]) throws -> BackupEntry {
        try fingerprint(url, path: path)
    }

    private static func validate(_ item: BackupItem) throws {
        guard !item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !item.name.contains(where: \.isNewline) else { throw BackupError("A backup item has an invalid name.") }
        var seen = Set<[String]>()
        for entry in item.entries {
            guard !entry.path.isEmpty, entry.path.count <= 128,
                  seen.insert(entry.path.map(portableKey)).inserted, entry.size >= 0 else {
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
        for child in children where child.lastPathComponent != ".DS_Store" {
            let name = child.lastPathComponent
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
                entries.append(BackupEntry(path: childPath, size: 0, sha256: nil))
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
        return actual
    }

    private static func fingerprint(_ url: URL, path: [String]) throws -> BackupEntry {
        guard try metadata(url).isRegularFile == true else { throw BackupError("Expected a regular file: \(url.path).") }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        var size: Int64 = 0
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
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

    private static func contains(_ child: URL, in root: URL) -> Bool {
        let path = child.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let parent = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return path.starts(with: parent)
    }
}
