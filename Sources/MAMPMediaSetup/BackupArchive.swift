import CryptoKit
import Foundation
import ZIPFoundation

// A transfer stays cancellable until the final rename or MySQL commit decision.
// Detached workers share this control with the sheet that started the transfer.
final class TransferControl: @unchecked Sendable {
    @TaskLocal static var current: TransferControl?
    private let lock = NSLock()
    private var canceled = false
    private var committed = false
    private var decision: URL?

    @discardableResult
    func cancel() -> Bool {
        lock.withLock {
            guard !committed, !canceled else { return false }
            if let decision {
                // mkdir is atomic. Either the shell commits or this request wins.
                guard mkdir(decision.path, 0o700) == 0 else { return false }
            }
            canceled = true
            return true
        }
    }

    func check() throws {
        try lock.withLock {
            if canceled { throw CancellationError() }
        }
    }

    func commit() throws {
        try lock.withLock {
            if canceled { throw CancellationError() }
            committed = true
        }
    }

    func beginSQL(at path: URL) throws {
        try lock.withLock {
            if canceled { throw CancellationError() }
            decision = path
        }
    }

    func endSQL() {
        lock.withLock {
            decision = nil
            committed = true
        }
    }

    static func worker<T: Sendable>(priority: TaskPriority, _ work: @escaping @Sendable () throws -> T) -> Task<T, Error> {
        let control = current
        return Task.detached(priority: priority) {
            try control?.check()
            return try $current.withValue(control) { try work() }
        }
    }
}

enum BackupArchive {
    static func temporaryFolder(in parent: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let url = parent.appendingPathComponent(".mamp-archive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return url
    }

    static func publish(_ folder: URL, to destination: URL, beforeCommit: () throws -> Void = {}) throws {
        let files = FileManager.default
        guard destination.pathExtension.lowercased() == "zip", !files.fileExists(atPath: destination.path) else {
            throw BackupError("Choose a new ZIP filename. Existing backups are preserved.")
        }
        let staging = try temporaryFolder(in: destination.deletingLastPathComponent())
        defer { try? files.removeItem(at: staging) }
        let archive = staging.appendingPathComponent("backup.zip")
        // Explicit UTF-8 flags keep non-ASCII site names portable across Mac and Windows.
        let names = try files.contentsOfDirectory(atPath: folder.path).sorted()
        try TransferControl.current?.check()
        try TLSProcess.run("/usr/bin/tar", ["--format", "zip", "--options", "zip:hdrcharset=UTF-8",
                                           "--no-mac-metadata", "-cf", archive.path, "-C", folder.path, "--"] + names)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archive.path)
        try verifyPayload(in: archive, manifest: read(archive))
        try TransferControl.current?.check()
        try beforeCommit()
        try TransferControl.current?.commit()
        try files.moveItem(at: archive, to: destination)
    }

    // Verify the compressed output before publishing, without a second extracted copy.
    private static func verifyPayload(in url: URL, manifest: BackupManifest) throws {
        var expected: [String: BackupEntry] = [:]
        for item in manifest.items {
            for file in item.entries where file.sha256 != nil {
                let path = ([item.kind.rawValue, item.folderName] + file.path).joined(separator: "/")
                expected[path] = file
            }
        }
        let archive = try Archive(url: url, accessMode: .read)
        for entry in archive where entry.type == .file {
            let path = entry.path
            if path == BackupManifest.filename || path.hasPrefix("File Index/") { continue }
            let file = expected.removeValue(forKey: path)
            guard path == "RESTORE.md" || file?.size == Int64(exactly: entry.uncompressedSize) && file != nil else {
                throw BackupError("The ZIP contents differ from the backup index.")
            }
            var hash = SHA256()
            try stream(entry, from: archive) { hash.update(data: $0) }
            if let digest = file?.sha256,
               hash.finalize().map({ String(format: "%02x", $0) }).joined() != digest {
                throw BackupError("A file changed while creating the ZIP. Run backup again.")
            }
        }
        guard expected.isEmpty else { throw BackupError("The ZIP is missing backup files.") }
    }

    private static func stream(_ entry: Entry, from archive: Archive, consume: (Data) throws -> Void) throws {
        var remaining = entry.uncompressedSize
        let checksum = try archive.extract(entry) { data in
            try TransferControl.current?.check()
            guard UInt64(data.count) <= remaining else { throw BackupError("Invalid ZIP entry length.") }
            try consume(data)
            remaining -= UInt64(data.count)
        }
        guard remaining == 0, checksum == entry.checksum else { throw BackupError("The ZIP integrity check failed.") }
    }

    static func read(_ source: URL) throws -> BackupManifest {
        try withContents(of: source, item: nil) { try PortableBackup.read(at: $0) }
    }

    // The caller owns an empty, private staging directory and discards it on
    // error. Only the index needs a separate temporary folder for ZIP restores.
    static func materialize(_ item: BackupItem, from source: URL, into stage: URL) throws {
        try PortableBackup.validate(item)
        try withContents(of: source, item: item, payloadDestination: stage) { _ in }
    }

    private static func checkSelection(_ item: BackupItem?, in folder: URL) throws {
        guard let item else { return }
        let current = try PortableBackup.read(at: folder, selecting: item.id)
        guard current.items.contains(where: { $0 == item && $0.name.utf8.elementsEqual(item.name.utf8) }) else {
            throw BackupError("The backup changed since it was opened. Reopen it and review the selected item.")
        }
    }

    // Restore rechecks the selected index against the same archive as the payload.
    // Empty folders have no file hashes to detect an archive swap on their own.
    static func withContents<T>(of source: URL, item: BackupItem?, indexOnly: Bool = false,
                                payloadDestination: URL? = nil,
                                body: (URL) throws -> T) throws -> T {
        let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
                                                         .ubiquitousItemDownloadingStatusKey])
        guard values.isSymbolicLink != true else { throw BackupError("Choose the original backup file.") }
        if values.isDirectory == true {
            try checkSelection(item, in: source)
            if let item, let payloadDestination {
                try PortableBackup.materialize(item, from: source, into: payloadDestination)
            }
            return try body(source)
        }
        guard values.isRegularFile == true, source.pathExtension.lowercased() == "zip" else {
            throw BackupError("Choose a MAMP backup ZIP archive.")
        }
        let files = FileManager.default
        if values.ubiquitousItemDownloadingStatus == .notDownloaded {
            try files.startDownloadingUbiquitousItem(at: source)
            throw BackupError("Downloading the archive from iCloud. Open it again after the download finishes.")
        }
        let archive = try Archive(url: source, accessMode: .read)
        let root = try temporaryFolder()
        defer { try? files.removeItem(at: root) }
        var expected: [String: BackupEntry] = [:]
        let indexPrefix = item.map { $0.id.uuidString.lowercased() + "-" }
        try files.createDirectory(at: root.appendingPathComponent("File Index"), withIntermediateDirectories: false)
        if let item, !indexOnly {
            let base = try payloadDestination ?? PortableBackup.prepareItem(in: root, item: item)
            for entry in item.entries {
                try TransferControl.current?.check()
                try entry.path.forEach(PortableBackup.validateComponent)
                let relative = entry.path.joined(separator: "/")
                if entry.sha256 == nil {
                    try files.createDirectory(at: base.appendingPathComponent(relative), withIntermediateDirectories: true)
                } else {
                    expected["\(item.kind.rawValue)/\(item.folderName)/\(relative)"] = entry
                }
            }
        }
        var seen = Set<String>()
        var indexBytes: UInt64 = 0
        for entry in archive {
            try TransferControl.current?.check()
            guard entry.type != .symlink else { throw BackupError("The ZIP contains a symbolic link.") }
            if entry.type == .directory { continue }
            let path = entry.path
            let parts = path.components(separatedBy: "/")
            guard parts.count <= 130 else { throw BackupError("The ZIP contains an excessively deep path.") }
            try parts.forEach(PortableBackup.validateComponent)
            guard seen.insert(path).inserted else { throw BackupError("The ZIP contains duplicate files.") }
            let isChunk = parts.count == 2 && parts.first == "File Index" && path.hasSuffix(".json")
            let url: URL
            let payload: BackupEntry?
            if path == BackupManifest.filename || isChunk {
                if isChunk, let indexPrefix, !parts[1].hasPrefix(indexPrefix) { continue }
                guard entry.uncompressedSize <= 64 * 1024 * 1024, indexBytes + entry.uncompressedSize <= 1024 * 1024 * 1024 else {
                    throw BackupError("The ZIP index is too large.")
                }
                indexBytes += entry.uncompressedSize
                url = root.appendingPathComponent(path)
                payload = nil
            } else {
                guard let file = expected.removeValue(forKey: path) else { continue }
                guard UInt64(exactly: file.size) == entry.uncompressedSize else {
                    throw BackupError("A file differs from the backup index.")
                }
                payload = file
                if let payloadDestination {
                    url = payloadDestination.appendingPathComponent(file.path.joined(separator: "/"))
                } else {
                    url = root.appendingPathComponent(path)
                }
            }
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Bound actual output and ignore archive permissions and links.
            try Data().write(to: url, options: .withoutOverwriting)
            let handle = try FileHandle(forWritingTo: url)
            do {
                try stream(entry, from: archive) { try handle.write(contentsOf: $0) }
            } catch {
                try? handle.close()
                throw error
            }
            try handle.close()
            if let payload {
                let actual = try PortableBackup.fileEntry(url, path: payload.path)
                guard actual.size == payload.size, actual.sha256 == payload.sha256 else {
                    throw BackupError("The checksum failed for \(payload.path.joined(separator: "/")). Download or copy the backup again.")
                }
            }
        }
        guard expected.isEmpty else { throw BackupError("The ZIP is missing files from the selected item.") }
        try checkSelection(item, in: root)
        return try body(root)
    }
}
