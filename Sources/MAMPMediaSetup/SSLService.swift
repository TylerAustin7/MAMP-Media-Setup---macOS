import Darwin
import Foundation

enum SSLWebServer: String, CaseIterable, Identifiable, Sendable {
    case apache = "Apache"
    case nginx = "Nginx"

    var id: Self { self }

    var configurationPath: String {
        switch self {
        case .apache: "conf/apache/httpd.conf"
        case .nginx: "conf/nginx/nginx.conf"
        }
    }
}

struct SSLCertificate: Sendable {
    let folder: URL
    var certificate: URL { folder.appendingPathComponent("certificate.crt") }
    var privateKey: URL { folder.appendingPathComponent("private-key.key") }
}

struct SSLConfigurationChange: Sendable {
    let backup: URL
    let original: Data
    let certificate: SSLCertificate?
    let site: URL?
    let installed: Data
}

struct SSLService: Sendable {
    private static let start = "# BEGIN MAMP Media Setup HTTPS"
    private static let end = "# END MAMP Media Setup HTTPS"
    private static let addedSeparator = "# MAMP Media Setup added preceding newline"

    let mampRoot: URL
    let storage: URL

    init(mampRoot: URL = URL(fileURLWithPath: "/Applications/MAMP", isDirectory: true),
         storage: URL = URL.applicationSupportDirectory
            .appendingPathComponent("MAMP Media Setup/SSL", isDirectory: true)) {
        self.mampRoot = mampRoot
        self.storage = storage
    }

    static func hostname(_ value: String) throws -> String {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard name.utf8.count <= 253, labels.allSatisfy({
            $0.range(of: "^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$", options: .regularExpression) != nil
        }), name == "localhost" || (labels.count > 1 && labels.last?.contains(where: \.isLetter) == true) else {
            throw Failure("Enter localhost or a local name such as mysite.test.")
        }
        return name
    }

    func createCertificate(for name: String) throws -> SSLCertificate {
        let host = try Self.hostname(name)
        try prepareStorage()
        let folder = storage.appendingPathComponent("\(host.prefix(80))-\(UUID().uuidString)", isDirectory: true)
        let certificate = SSLCertificate(folder: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let config = folder.appendingPathComponent("request.cnf")
        do {
            let ipNames = host == "localhost" ? "\nIP.1 = 127.0.0.1\nIP.2 = ::1" : ""
            try """
                [req]
                distinguished_name = subject
                x509_extensions = extensions
                prompt = no
                [subject]
                CN = \(host.count <= 64 ? host : "MAMP Media Setup")
                [extensions]
                basicConstraints = critical,CA:FALSE
                keyUsage = critical,digitalSignature,keyEncipherment
                extendedKeyUsage = serverAuth
                subjectAltName = @names
                [names]
                DNS.1 = \(host)\(ipNames)
                """.write(to: config, atomically: true, encoding: .utf8)
            try TLSProcess.run("/usr/bin/openssl", [
                "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "365",
                "-config", config.path, "-keyout", certificate.privateKey.path,
                "-out", certificate.certificate.path
            ])
            try FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                 ofItemAtPath: certificate.privateKey.path)
            try FileManager.default.removeItem(at: config)
            return certificate
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    func hasManagedHTTPS(on server: SSLWebServer) -> Bool {
        let path = mampRoot.appendingPathComponent(server.configurationPath)
        guard let configuration = try? String(contentsOf: path, encoding: .utf8) else { return false }
        return (try? managedBlock(in: configuration)) != nil
    }

    func configure(_ server: SSLWebServer, hostname: String, port: Int,
                   using systemCertificate: SSLCertificate? = nil) throws -> SSLConfigurationChange {
        let host = try Self.hostname(hostname)
        guard (1024...65535).contains(port) else {
            throw Failure("Choose a local HTTPS port from 1024 through 65535.")
        }
        return try withConfigurationLock {
            let certificate = try systemCertificate ?? createCertificate(for: host)
            do {
                let change = try updateConfiguration(server) { original in
                    let base = try removingManagedBlock(in: original)
                    try checkPort(port, in: base)
                    return try insertingHTTPS(into: base, server: server, hostname: host,
                                              port: port, certificate: certificate)
                }
                var url = URLComponents()
                url.scheme = "https"
                url.host = host
                url.port = port
                return SSLConfigurationChange(backup: change.backup, original: change.original,
                                              certificate: certificate, site: url.url, installed: change.installed)
            } catch {
                if systemCertificate == nil { try? FileManager.default.removeItem(at: certificate.folder) }
                throw error
            }
        }
    }

    func remove(_ server: SSLWebServer) throws -> SSLConfigurationChange {
        try withConfigurationLock {
            let change = try updateConfiguration(server) { original in
                let plain = try removingManagedBlock(in: original)
                guard plain != original else {
                    throw Failure("No HTTPS configuration created by SSL Manager was found for \(server.rawValue).")
                }
                return plain
            }
            return SSLConfigurationChange(backup: change.backup, original: change.original,
                                          certificate: nil, site: nil, installed: change.installed)
        }
    }

    func managedSite(_ server: SSLWebServer) throws -> ManagedTLSSite? {
        let file = mampRoot.appendingPathComponent(server.configurationPath)
        let config = try String(contentsOf: file, encoding: .utf8)
        guard let block = try managedBlock(in: config) else { return nil }
        let lines = config[block].split(whereSeparator: \.isNewline)
        guard let quoted = lines.first(where: {
            let line = $0.trimmingCharacters(in: .whitespaces)
            return line.hasPrefix("SSLCertificateFile ") || line.hasPrefix("ssl_certificate ")
        })?.split(separator: "\"", omittingEmptySubsequences: false), quoted.count == 3,
              quoted[1].hasPrefix("/"), quoted[1].hasSuffix("/certificate.crt") else { return nil }
        let identity = URL(fileURLWithPath: String(quoted[1])).deletingLastPathComponent()
        let certificate = SSLCertificate(folder: identity)
        if let settings = lines.first(where: { $0.hasPrefix("# MAMP Local HTTPS ") })?.split(separator: " "),
           settings.count == 6, let host = try? Self.hostname(String(settings[4])),
           let port = Int(settings[5]), (1024...65535).contains(port) {
            return ManagedTLSSite(host: host, port: port, certificate: certificate)
        }
        let listenerPrefix = server == .apache ? "Listen 127.0.0.1:" : "listen 127.0.0.1:"
        let listener = lines.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix(listenerPrefix) }
        let hostFolder = identity.lastPathComponent
        guard let listener, let digits = listener.dropFirst(listenerPrefix.count).split(separator: " ").first,
              let port = Int(digits), (1024...65535).contains(port),
              hostFolder.count > 37, UUID(uuidString: String(hostFolder.suffix(36))) != nil,
              let host = try? Self.hostname(String(hostFolder.dropLast(37))) else { return nil }
        return ManagedTLSSite(host: host, port: port, certificate: certificate)
    }

    func rollBack(_ server: SSLWebServer, change: SSLConfigurationChange) throws {
        try withConfigurationLock {
            _ = try updateConfiguration(server) { current in
                guard Data(current.utf8) == change.installed else {
                    throw Failure("The web server configuration changed again. Its backup is at \(change.backup.path).")
                }
                // The user-visible backup can be moved or edited during a reload.
                return String(decoding: change.original, as: UTF8.self)
            }
        }
    }

    private func checkPort(_ port: Int, in configuration: String) throws {
        let pattern = try NSRegularExpression(pattern: #"(?im)^[ \t]*listen[ \t]+"?([^ \t\r\n;"]+)"?"#)
        let search = NSRange(configuration.startIndex..., in: configuration)
        for entry in pattern.matches(in: configuration, range: search) {
            guard let range = Range(entry.range(at: 1), in: configuration),
                  let endpoint = configuration[range].split(separator: ":").last,
                  Int(endpoint) == port else { continue }
            throw Failure("Port \(port) is already configured for this web server. Choose another HTTPS port.")
        }
    }

    private func insertingHTTPS(into configuration: String, server: SSLWebServer, hostname: String,
                                port: Int, certificate: SSLCertificate) throws -> String {
        let cert = try configurationPath(certificate.certificate)
        let key = try configurationPath(certificate.privateKey)
        let newline = configuration.contains("\r\n") ? "\r\n" : "\n"
        switch server {
        case .apache:
            let needsSeparator = !configuration.isEmpty && configuration.utf8.last != 10
            let block = """
                \(Self.start)
                \(needsSeparator ? Self.addedSeparator + "\n" : "")# MAMP Local HTTPS \(hostname) \(port)
                Listen 127.0.0.1:\(port) https
                Listen [::1]:\(port) https
                <VirtualHost 127.0.0.1:\(port) [::1]:\(port)>
                    ServerName \(hostname)
                    SSLEngine on
                    SSLProtocol -all +TLSv1.2 +TLSv1.3
                    SSLCertificateFile "\(cert)"
                    SSLCertificateKeyFile "\(key)"
                </VirtualHost>
                \(Self.end)

                """
            return configuration + (needsSeparator ? newline : "") + block.replacingOccurrences(of: "\n", with: newline)
        case .nginx:
            let anchor = try NSRegularExpression(pattern:
                #"(?m)^[ \t]*listen[ \t]+[^;\r\n]+[ \t]+default_server[ \t]*;[ \t]*\r?\n(?:[ \t]*\r?\n)*[ \t]*# MAMP DOCUMENT_ROOT[^\r\n]*"#)
            let matches = anchor.matches(in: configuration, range: NSRange(configuration.startIndex..., in: configuration))
            guard matches.count == 1, let location = matches.first,
                  let range = Range(location.range, in: configuration),
                  let insertion = configuration[range].firstIndex(where: \.isNewline) else {
                throw Failure("The Nginx configuration does not contain MAMP’s standard default site. Review the file before adding HTTPS.")
            }
            let block = """

                \(Self.start)
                # MAMP Local HTTPS \(hostname) \(port)
                        listen 127.0.0.1:\(port) ssl;
                        listen [::1]:\(port) ssl;
                        ssl_protocols TLSv1.2 TLSv1.3;
                        ssl_certificate "\(cert)";
                        ssl_certificate_key "\(key)";
                \(Self.end)
                """
            var result = configuration
            result.insert(contentsOf: block.replacingOccurrences(of: "\n", with: newline), at: insertion)
            return result
        }
    }

    private func managedBlock(in configuration: String) throws -> Range<String.Index>? {
        let starts = configuration.components(separatedBy: Self.start).count - 1
        let ends = configuration.components(separatedBy: Self.end).count - 1
        if starts == 0 && ends == 0 { return nil }
        // Match in UTF-16 and convert both boundaries together for CRLF files.
        let pattern = try NSRegularExpression(
            pattern: "(?ms)^" + Self.start + #"\r?\n.*?^"# + Self.end + #"(?:\r?\n|\z)"#)
        guard starts == 1, ends == 1,
              let match = pattern.firstMatch(in: configuration, range: NSRange(configuration.startIndex..., in: configuration)),
              let range = Range(match.range, in: configuration) else {
            throw Failure("SSL Manager found an incomplete HTTPS block. Review the configuration before editing it.")
        }
        if configuration[range].split(whereSeparator: \.isNewline).dropFirst().first == Substring(Self.addedSeparator),
           range.lowerBound > configuration.startIndex {
            let previous = configuration.index(before: range.lowerBound)
            if configuration[previous].isNewline { return previous..<range.upperBound }
        }
        return range
    }

    private func removingManagedBlock(in configuration: String) throws -> String {
        guard let range = try managedBlock(in: configuration) else { return configuration }
        var remaining = configuration
        remaining.removeSubrange(range)
        return remaining
    }

    private func updateConfiguration(_ server: SSLWebServer, transform: (String) throws -> String) throws
        -> (backup: URL, original: Data, installed: Data) {
        let file = mampRoot.appendingPathComponent(server.configurationPath)
        let details = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard details.isRegularFile == true, details.isSymbolicLink == false else {
            throw Failure("MAMP needs a regular \(server.rawValue) configuration file.")
        }
        let original = try Data(contentsOf: file)
        guard let text = String(data: original, encoding: .utf8) else {
            throw Failure("MAMP’s \(server.rawValue) configuration must use UTF-8.")
        }
        let modified = try transform(text)
        let temporary = file.deletingLastPathComponent().appendingPathComponent(".mamp-media-ssl-\(UUID().uuidString).conf")
        try FileManager.default.copyItem(at: file, to: temporary)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let handle = try FileHandle(forWritingTo: temporary)
        do {
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: Data(modified.utf8))
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        switch server {
        case .apache:
            try TLSProcess.validate(mampRoot.appendingPathComponent("Library/bin/httpd").path,
                         ["-t", "-f", temporary.path])
        case .nginx:
            try TLSProcess.validate(mampRoot.appendingPathComponent("Library/sbin/nginx").path,
                         ["-t", "-e", "stderr", "-c", temporary.path])
        }
        let installed = Data(modified.utf8)
        func unchanged(_ url: URL, expected: Data) throws -> Bool {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
            return try Data(contentsOf: url) == expected
        }
        let backup = storage.appendingPathComponent("\(server.rawValue)-\(UUID().uuidString).conf")
        try original.write(to: backup, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        guard try unchanged(temporary, expected: installed), try unchanged(file, expected: original) else {
            throw Failure("MAMP’s configuration changed during validation. Try again after saving your MAMP settings.")
        }
        guard rename(temporary.path, file.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return (backup, original, installed)
    }

    private func withConfigurationLock<T>(_ action: () throws -> T) throws -> T {
        try prepareStorage()
        let lock = storage.appendingPathComponent(".configuration.lock")
        let descriptor = open(lock.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw Failure("Another SSL Manager configuration change is in progress.")
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try action()
    }

    private func prepareStorage() throws {
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let details = try storage.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard details.isDirectory == true, details.isSymbolicLink == false else {
            throw Failure("SSL Manager needs a private settings folder in Application Support.")
        }
    }

    private func configurationPath(_ url: URL) throws -> String {
        guard !url.path.contains(where: { $0.isNewline || $0 == "\"" || $0 == "\\" || $0 == "$" }) else {
            throw Failure("The certificate folder path contains characters the web server cannot use safely.")
        }
        return url.path
    }

    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message.isEmpty ? "The web server could not validate HTTPS." : message }
    }
}
