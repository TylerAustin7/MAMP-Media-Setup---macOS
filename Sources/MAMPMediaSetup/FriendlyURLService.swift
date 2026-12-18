import CryptoKit
import Darwin
import Foundation

struct FriendlyURLChange: Sendable {
    let htaccess: URL
    let action: String
    let backup: URL?
}

struct FriendlyURLService: Sendable {
    let mampRoot: URL
    let proResources: URL
    let proTemplates: URL
    let backups: URL

    init(mampRoot: URL = URL(fileURLWithPath: "/Applications/MAMP"),
         proResources: URL = URL(fileURLWithPath: "/Applications/MAMP PRO.app/Contents/Resources"),
         proTemplates: URL = URL.applicationSupportDirectory.appendingPathComponent("appsolute/MAMP PRO/templates"),
         backups: URL = URL.applicationSupportDirectory.appendingPathComponent("MAMP Media Setup/Friendly URLs Backups")) {
        self.mampRoot = mampRoot
        self.proResources = proResources
        self.proTemplates = proTemplates
        self.backups = backups
    }

    func apply(site: URL, edition: Edition) throws -> FriendlyURLChange {
        guard site.isFileURL, let resolved = realpath(site.path, nil) else {
            throw failure("Choose an existing XenForo folder.")
        }
        defer { free(resolved) }
        let root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        try validateSite(root)
        let htaccess = root.appendingPathComponent(".htaccess")
        let htaccessEdit = try rewriteFile(htaccess, from: root.appendingPathComponent("htaccess.txt"))
        let block = scope(for: root.path)
        var edits = [htaccessEdit.edit]
        switch edition {
        case .mamp:
            let url = mampRoot.appendingPathComponent("conf/apache/httpd.conf")
            let old = try requireFile(url)
            let modified = try editText(old) { try apacheMain($0, directoryBlock: block) }
            try validateApache(modified, near: url.deletingLastPathComponent())
            edits.append(FileEdit(url: url, previous: old, contents: Data(modified.utf8)))
        case .pro:
            try checkTemplates()
            try FileManager.default.createDirectory(at: proTemplates, withIntermediateDirectories: true)
            let main = try template("httpd.conf") { source in
                let global = try addingScope(block, to: enablingRewrite(source), before: "MAMP_SSL_Include_MAMP")
                return try addingVirtualHostScope(block, to: global, closing: "MAMP_VirtualHost_iteration_end_MAMP")
            }
            let ssl = try template("httpd-ssl.conf") { source in
                try addingVirtualHostScope(block, to: source, closing: "MAMP_SSLVirtualHost_iteration_end_MAMP")
            }
            let validation = """
                ServerRoot "\(mampRoot.appendingPathComponent("Library").path)"
                ServerName localhost
                Listen 127.0.0.1:8080
                ErrorLog /dev/null
                LoadModule rewrite_module modules/mod_rewrite.so
                \(block)
                """
            try validateApache(validation, near: proTemplates)
            edits += [main, ssl]
        case .both:
            throw failure("Choose MAMP or MAMP PRO to configure this XenForo site.")
        }
        let backup = try install(edits, edition: edition)
        return FriendlyURLChange(htaccess: htaccess, action: htaccessEdit.action, backup: backup)
    }

    private func validateSite(_ root: URL) throws {
        // Apache treats wildcard characters in Directory paths as patterns.
        guard root.isFileURL, !root.path.contains(where: { "\"\\$*?[".contains($0) || $0.isNewline }),
              try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw failure("Choose a regular XenForo folder with an Apache-compatible path.")
        }
        for name in ["index.php", "admin.php", "src/XF.php"] {
            let candidate = root.appendingPathComponent(name)
            guard (try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map({
                      $0.isRegularFile == true && $0.isSymbolicLink != true
                  }) == true else { throw failure("Choose the XenForo root folder containing index.php, admin.php, and src/XF.php.") }
        }
    }

    private func rewriteFile(_ target: URL, from vendor: URL) throws -> (edit: FileEdit, action: String) {
        let existing = try read(target)
        if let existing, let config = String(data: existing, encoding: .utf8), hasFrontController(config) {
            // Keep unchanged files in the validation set without rewriting them.
            return (FileEdit(url: target, previous: existing, contents: existing), "Preserved your existing XenForo .htaccess.")
        }
        let source = try requireFile(vendor)
        let original = try utf8(source).replacingOccurrences(of: "\r\n", with: "\n")
        guard hasFrontController(original) else {
            throw failure("The XenForo htaccess.txt file does not contain the expected front-controller rule.")
        }
        if let existing {
            let prior = try utf8(existing)
            guard prior.range(of: #"(?im)^[ \t]*Rewrite(?:Engine|Rule|Cond|Base|Options)\b"#,
                              options: .regularExpression) == nil else {
                throw failure("The existing .htaccess contains custom rewrite rules. Merge the XenForo rewrite block from htaccess.txt into their intended order, then run this setup again.")
            }
            let block = try rewriteBlock(in: original)
            let newline = prior.contains("\r\n") ? "\r\n" : "\n"
            let merged = prior + (prior.utf8.last == 10 ? "" : newline) + newline
                + block.replacingOccurrences(of: "\n", with: newline) + newline
            return (FileEdit(url: target, previous: existing, contents: Data(merged.utf8)),
                    "Added XenForo rewrite rules after your existing .htaccess directives.")
        }
        if original.range(of: #"(?im)^[ \t]*<IfModule\s+(?:mod_rewrite\.c|rewrite_module)\s*>"#,
                          options: .regularExpression) != nil {
            _ = try rewriteBlock(in: original)
        }
        return (FileEdit(url: target, previous: nil, contents: source),
                "Created .htaccess from XenForo’s htaccess.txt.")
    }

    // Vendor files can contain several IfModule sections, including nested ones.
    // Copy only a complete section that actually contains the front controller.
    private func rewriteBlock(in text: String) throws -> String {
        var depth = 0
        var lines: [String] = []
        var matches: [String] = []
        for line in text.components(separatedBy: "\n") {
            let directive = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if depth == 0 {
                guard directive.range(of: #"^<ifmodule\s+(?:mod_rewrite\.c|rewrite_module)\s*>"#,
                                      options: .regularExpression) != nil else { continue }
                lines.removeAll(keepingCapacity: true)
            }
            lines.append(line)
            if directive.hasPrefix("<ifmodule") { depth += 1 }
            if directive.hasPrefix("</ifmodule>") {
                depth -= 1
                if depth == 0 {
                    let block = lines.joined(separator: "\n")
                    if hasFrontController(block) { matches.append(block) }
                }
            }
        }
        guard depth == 0, matches.count == 1, let block = matches.first else {
            throw failure("Could not identify a single complete XenForo rewrite section in htaccess.txt.")
        }
        return block
    }

    private func hasFrontController(_ config: String) -> Bool {
        config.range(of: #"(?im)^[ \t]*RewriteEngine[ \t]+On(?:[ \t]*\r?$)"#, options: .regularExpression) != nil
            && config.range(of: #"(?im)^[ \t]*RewriteRule[ \t]+(?:\^\.\*\$|\.\*|\.|\^)[ \t]+(?:\./)?index\.php(?:[ \t]|$)"#,
                            options: .regularExpression) != nil
    }

    private func scope(for path: String) -> String {
        let digest = SHA256.hash(data: Data(path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return """
            # BEGIN MAMP Media Setup XenForo \(digest)
            <Directory "\(path)">
                AllowOverride All
                Options +FollowSymLinks -MultiViews
            </Directory>
            # END MAMP Media Setup XenForo \(digest)
            """
    }

    private func apacheMain(_ config: String, directoryBlock: String) throws -> String {
        let enabled = try enablingRewrite(config)
        if enabled.contains(directoryBlock) { return enabled }
        return enabled + (enabled.hasSuffix("\n") ? "\n" : "\n\n") + directoryBlock + "\n"
    }

    private func enablingRewrite(_ config: String) throws -> String {
        if config.range(of: #"(?im)^[ \t]*LoadModule[ \t]+rewrite_module[ \t]+"#, options: .regularExpression) != nil {
            return config
        }
        let pattern = #"(?m)^[ \t]*(?:#[ \t]*|MAMP_rewrite_module_MAMP)LoadModule[ \t]+rewrite_module[ \t]+modules/mod_rewrite\.so[ \t]*(?:#[^\r\n]*)?\r?$"#
        guard let range = config.range(of: pattern, options: .regularExpression) else {
            throw failure("The supplied Apache configuration has no recognizable MAMP mod_rewrite directive.")
        }
        var enabled = config
        enabled.insert(contentsOf: "\n<IfModule !rewrite_module>\n    LoadModule rewrite_module modules/mod_rewrite.so\n</IfModule>", at: range.upperBound)
        return enabled
    }

    private func checkTemplates() throws {
        for name in ["httpd.conf.temp", "httpd-ssl.conf.temp"] {
            try MAMPProTemplates.check(proTemplates.appendingPathComponent(name))
        }
    }

    private func template(_ name: String, change: (String) throws -> String) throws -> FileEdit {
        let target = proTemplates.appendingPathComponent(name + ".temp")
        try MAMPProTemplates.check(target)
        let previous = try read(target)
        let source = try previous ?? requireFile(proResources.appendingPathComponent(name))
        return FileEdit(url: target, previous: previous, contents: Data(try editText(source, change: change).utf8))
    }

    private func editText(_ data: Data, change: (String) throws -> String) throws -> String {
        let text = try utf8(data)
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let modified = try change(normalized)
        if modified == normalized { return text }
        return text.contains("\r\n") ? modified.replacingOccurrences(of: "\n", with: "\r\n") : modified
    }

    private func addingScope(_ block: String, to text: String, before anchor: String) throws -> String {
        var lines = text.components(separatedBy: "\n")
        let matches = lines.indices.filter { lines[$0].trimmingCharacters(in: .whitespacesAndNewlines) == anchor }
        guard matches.count == 1, let index = matches.first else {
            throw failure("This MAMP PRO template has an unexpected structure. Open its Apache template in MAMP PRO.")
        }
        let before = lines[..<index].joined(separator: "\n")
        if before.hasSuffix(block) { return text }
        let marker = block.components(separatedBy: "\n")[0]
        if lines[..<index].contains(marker) && anchor == "MAMP_SSL_Include_MAMP" {
            // The same directory block can also occur inside the generated HTTP virtual host.
            let outside = before.components(separatedBy: "MAMP_VirtualHost_iteration_end_MAMP").last ?? ""
            if outside.contains(marker) { return text }
        }
        if anchor == "MAMP_SSL_Include_MAMP" {
            lines.insert(block, at: index)
        } else {
            guard index > 0, lines[index - 1].trimmingCharacters(in: .whitespacesAndNewlines) == "</VirtualHost>" else {
                throw failure("The MAMP PRO virtual host template is missing its closing tag.")
            }
            lines.insert(block, at: index - 1)
        }
        return lines.joined(separator: "\n")
    }

    private func addingVirtualHostScope(_ block: String, to text: String, closing: String) throws -> String {
        let opening = closing.replacingOccurrences(of: "_end_", with: "_begin_")
        guard let start = text.range(of: opening), let end = text.range(of: closing),
              start.upperBound < end.lowerBound else { throw failure("The MAMP PRO virtual host template could not be found.") }
        if text[start.upperBound..<end.lowerBound].contains(block) { return text }
        return try addingScope(block, to: text, before: closing)
    }

    private func validateApache(_ config: String, near directory: URL) throws {
        let temporary = directory.appendingPathComponent(".mamp-friendly-urls-\(UUID().uuidString).conf")
        try Data(config.utf8).write(to: temporary, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let binary = mampRoot.appendingPathComponent("Library/bin/httpd").path
        let modules = try TLSProcess.validate(binary, ["-t", "-D", "DUMP_MODULES", "-f", temporary.path])
        guard modules.contains("rewrite_module (") else { throw failure("Apache did not load mod_rewrite.") }
    }

    private func read(_ url: URL) throws -> Data? {
        let details: URLResourceValues
        do { details = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) { return nil }
        guard details.isRegularFile == true, details.isSymbolicLink != true,
              let size = details.fileSize, size <= 4 * 1024 * 1024 else {
            throw failure("Expected a regular configuration file at \(url.path).")
        }
        return try Data(contentsOf: url)
    }

    private func requireFile(_ url: URL) throws -> Data {
        guard let contents = try read(url) else { throw failure("The required file is missing: \(url.path).") }
        return contents
    }

    private func utf8(_ data: Data) throws -> String {
        guard let text = String(data: data, encoding: .utf8) else {
            throw failure("The configuration file must be UTF-8.")
        }
        return text
    }

    private struct FileEdit {
        let url: URL
        let previous: Data?
        let contents: Data
    }

    private func install(_ prepared: [FileEdit], edition: Edition) throws -> URL? {
        if edition == .pro { try checkTemplates() }
        for edit in prepared {
            guard try read(edit.url) == edit.previous else {
                throw failure("The configuration changed during validation. Save your settings and try again.")
            }
        }
        let edits = prepared.filter { $0.previous != $0.contents }
        guard !edits.isEmpty else { return nil }
        let files = FileManager.default
        let backup = backups.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let replaced = edits.filter { $0.previous != nil }
        if !replaced.isEmpty {
            try files.createDirectory(at: backup, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for edit in replaced {
                try edit.previous?.write(to: backup.appendingPathComponent(edit.url.lastPathComponent), options: .withoutOverwriting)
            }
        }
        var installed: [FileEdit] = []
        do {
            for edit in edits {
                if edition == .pro { try checkTemplates() }
                guard try read(edit.url) == edit.previous else {
                    throw failure("The configuration changed while it was being prepared. Try again after saving your settings.")
                }
                try publish(edit.contents, at: edit.url, replacing: edit.previous != nil)
                installed.append(edit)
            }
            if edition == .pro { try checkTemplates() }
            for edit in prepared {
                guard try read(edit.url) == edit.contents else {
                    throw failure("A site or server file changed while applying friendly URLs. Review your settings and try again.")
                }
            }
        } catch {
            var unresolved: [String] = []
            for edit in installed.reversed() {
                do {
                    guard try read(edit.url) == edit.contents else {
                        unresolved.append(edit.url.path)
                        continue
                    }
                    if let old = edit.previous { try publish(old, at: edit.url, replacing: true) }
                    else { try files.removeItem(at: edit.url) }
                } catch {
                    unresolved.append(edit.url.path)
                }
            }
            if !unresolved.isEmpty {
                let location = replaced.isEmpty ? "" : " The previous files are available at \(backup.path)."
                throw failure("Could not undo changes to \(unresolved.joined(separator: ", ")).\(location)")
            }
            throw error
        }
        return replaced.isEmpty ? nil : backup
    }

    private func publish(_ contents: Data, at url: URL, replacing: Bool) throws {
        let stage = url.deletingLastPathComponent().appendingPathComponent(".mamp-friendly-urls-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: stage) }
        try contents.write(to: stage, options: .withoutOverwriting)
        if replacing {
            let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]
            if let permissions {
                try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: stage.path)
            }
            guard rename(stage.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } else {
            try FileManager.default.moveItem(at: stage, to: url)
        }
    }

    private func failure(_ explanation: String) -> SSLService.Failure {
        SSLService.Failure(explanation)
    }
}
