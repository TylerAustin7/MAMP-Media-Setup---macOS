import Darwin
import Foundation

enum PHPRestoreSettings {
    private static let rules: [String: String] = [
        "memory_limit": #"^(?:-1|[0-9]{1,12}[KMG]?)$"#,
        "post_max_size": #"^[0-9]{1,12}[KMG]?$"#,
        "upload_max_filesize": #"^[0-9]{1,12}[KMG]?$"#,
        "max_input_vars": #"^[0-9]{1,9}$"#,
        "max_execution_time": #"^[0-9]{1,9}$"#,
        "max_input_time": #"^(?:-1|[0-9]{1,9})$"#,
        "max_file_uploads": #"^[0-9]{1,9}$"#,
        "display_errors": #"^(?:On|Off|0|1|stderr)$"#,
        "display_startup_errors": #"^(?:On|Off|0|1)$"#,
        "log_errors": #"^(?:On|Off|0|1)$"#,
        "date.timezone": #"^[A-Za-z0-9_./+-]{1,80}$"#,
        "short_open_tag": #"^(?:On|Off|0|1)$"#,
        "error_reporting": #"^[A-Za-z0-9_()~&|^! +.-]{1,120}$"#
    ]

    static func paths(edition: Edition, version: String, mampRoot: URL = URL(fileURLWithPath: "/Applications/MAMP"),
                      proTemplates: URL = URL.applicationSupportDirectory
                        .appendingPathComponent("appsolute/MAMP PRO/templates")) throws -> (source: URL, target: URL) {
        guard version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
              edition != .both else { throw BackupError("Choose an installed MAMP edition and PHP version.") }
        let root = mampRoot.appendingPathComponent("bin/php/php\(version)")
        guard FileManager.default.isExecutableFile(atPath: root.appendingPathComponent("bin/php").path) else {
            throw BackupError("This PHP version is missing from MAMP.")
        }
        let conf = root.appendingPathComponent("conf", isDirectory: true)
        let standard = conf.appendingPathComponent("php.ini")
        if edition == .mamp { return (standard, standard) }
        let target = proTemplates.appendingPathComponent("php\(version).ini.temp")
        let fallback = conf.appendingPathComponent("php.ini.temp")
        try checkTemplate(target)
        return (FileManager.default.fileExists(atPath: target.path) ? target : fallback, target)
    }

    private static func checkTemplate(_ target: URL) throws {
        guard target.lastPathComponent.hasSuffix(".ini.temp") else { return }
        let templates = target.deletingLastPathComponent()
        let data = templates.deletingLastPathComponent()
        let manager = FileManager.default
        for folder in [data, templates] {
            if (try? manager.destinationOfSymbolicLink(atPath: folder.path)) != nil {
                throw BackupError("MAMP PRO template folders must be real directories.")
            }
        }
        let unsaved = data.appendingPathComponent("templates-unsaved").appendingPathComponent(target.lastPathComponent)
        guard !manager.fileExists(atPath: unsaved.path) else {
            throw BackupError("Save the open PHP template in MAMP PRO, then try again.")
        }
    }

    static func restore(from ini: URL, to paths: (source: URL, target: URL)) throws -> (Int, URL) {
        try checkTemplate(paths.target)
        let settings = values(in: try read(ini))
        guard !settings.isEmpty else { throw BackupError("This PHP file contains no supported portable settings.") }
        let baseline = try read(paths.source)
        var updated = ""
        var inGlobal = true
        var applied = Set<String>()
        var lines = baseline.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        for line in lines {
            if isScopedSection(line) {
                if inGlobal { appendMissing(settings, applied: applied, to: &updated) }
                inGlobal = false
            }
            if inGlobal, let (key, _) = assignment(line), let setting = settings[key] {
                let lineEnding = line.hasSuffix("\r") ? "\r\n" : "\n"
                updated += "\(key) = \(setting)\(lineEnding)"
                applied.insert(key)
            } else {
                updated += line + "\n"
            }
        }
        if inGlobal { appendMissing(settings, applied: applied, to: &updated) }

        let manager = FileManager.default
        let target = paths.target
        let parent = target.deletingLastPathComponent()
        try manager.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try parent.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw BackupError("The PHP configuration folder must be a regular directory.")
        }
        let id = UUID().uuidString
        let backup = parent.appendingPathComponent("\(target.lastPathComponent).before-restore-\(id.prefix(8))")
        let stage = parent.appendingPathComponent(".php-restore-\(id)")
        defer { try? manager.removeItem(at: stage) }
        let original = Data(baseline.utf8)
        try original.write(to: backup, options: .withoutOverwriting)
        var published = false
        defer { if !published { try? manager.removeItem(at: backup) } }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        let mode = (try manager.attributesOfItem(atPath: paths.source.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
        try Data(updated.utf8).write(to: stage, options: .withoutOverwriting)
        try manager.setAttributes([.posixPermissions: mode & 0o777], ofItemAtPath: stage.path)
        try checkTemplate(target)
        guard Data(try read(paths.source).utf8) == original,
              paths.source == target || !manager.fileExists(atPath: target.path) else {
            throw BackupError("The PHP settings changed during restore. Save your open settings and try again.")
        }
        // A new PRO template may have been saved since the last existence check.
        let flags = paths.source == target ? UInt32(0) : UInt32(RENAME_EXCL)
        try TransferControl.current?.commit()
        guard renamex_np(stage.path, target.path, flags) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        published = true
        return (settings.count, backup)
    }

    private static func read(_ file: URL) throws -> String {
        let attributes = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard attributes.isSymbolicLink != true, attributes.isRegularFile == true,
              attributes.fileSize.map({ $0 <= 4 * 1024 * 1024 }) == true else {
            throw BackupError("Expected a regular PHP configuration file smaller than 4 MiB.")
        }
        return try String(contentsOf: file, encoding: .utf8)
    }

    private static func values(in contents: String) -> [String: String] {
        var values: [String: String] = [:]
        for line in contents.components(separatedBy: .newlines) {
            if isScopedSection(line) { break }
            guard let (key, scalar) = assignment(line), let rule = rules[key] else { continue }
            let raw = scalar.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .trimmingCharacters(in: .whitespaces)
            let value = raw.hasPrefix("\"") && raw.hasSuffix("\"") && raw.count >= 2
                ? String(raw.dropFirst().dropLast()) : raw
            if value.range(of: rule, options: [.regularExpression, .caseInsensitive]) != nil {
                values[key] = value
            } else {
                values.removeValue(forKey: key)
            }
        }
        return values
    }

    private static func isScopedSection(_ line: String) -> Bool {
        let section = line.trimmingCharacters(in: .whitespaces).lowercased()
        return section.range(of: #"^\[(?:path|host)\s*="#, options: .regularExpression) != nil
    }

    private static func assignment(_ line: String) -> (String, String)? {
        guard let separator = line.firstIndex(of: "=") else { return nil }
        let key = line[..<separator].trimmingCharacters(in: .whitespaces).lowercased()
        guard rules[key] != nil else { return nil }
        return (key, String(line[line.index(after: separator)...]))
    }

    private static func appendMissing(_ values: [String: String], applied: Set<String>, to result: inout String) {
        let missing = Set(values.keys).subtracting(applied).sorted()
        guard !missing.isEmpty else { return }
        result += "\n; Settings restored by MAMP Media Setup\n"
        for key in missing {
            if let value = values[key] { result += "\(key) = \(value)\n" }
        }
        result += "\n"
    }
}
