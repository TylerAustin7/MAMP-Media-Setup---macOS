import Foundation
import Testing
@testable import MAMPMediaSetup

private func withFolder(_ body: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    try body(folder)
}

@Test func foregroundNotificationsHonorIndependentPreferences() throws {
    let suite = "MAMP-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    for notice in ActivityNotice.allCases {
        #expect(!ActivityNotice.shouldPresent(remote: false, thread: notice.key, defaults: defaults))
        defaults.set(true, forKey: notice.key)
        #expect(ActivityNotice.shouldPresent(remote: false, thread: notice.key, defaults: defaults))
        #expect(!ActivityNotice.shouldPresent(remote: true, thread: notice.key, defaults: defaults))
        defaults.set(false, forKey: notice.key)
    }
    defaults.set(true, forKey: ActivityNotice.remoteKey)
    #expect(ActivityNotice.shouldPresent(remote: true, thread: "", defaults: defaults))
    #expect(!ActivityNotice.shouldPresent(remote: false, thread: ActivityNotice.backups.key, defaults: defaults))
}

@Test @MainActor func sparkleWaitsUntilAllWorkIsIdle() async throws {
    let updater = AppUpdater()
    let selector = NSSelectorFromString("updater:shouldPostponeRelaunchForUpdate:untilInvokingBlock:")
    #expect(updater.responds(to: selector))
    let first = SetupModel()
    let second = SetupModel()
    updater.operationInProgress = { !first.version.isEmpty || !second.version.isEmpty }
    var resumptions = 0
    #expect(!updater.postponeIfBusy { resumptions += 1 })
    first.version = "8.3.36"
    second.version = "8.5.12"
    #expect(updater.postponeIfBusy { resumptions += 1 })
    first.version = ""
    await Task.yield()
    #expect(resumptions == 0)
    second.version = ""
    for _ in 0..<100 where resumptions == 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(resumptions == 1)
    second.version = "8.5.12"
    second.version = ""
    await Task.yield()
    #expect(resumptions == 1)
}

@Test @MainActor func scheduledExportAndBackupRespectCompetingOperations() async throws {
    let root = try BackupArchive.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let input = root.appendingPathComponent("source.sql")
    let output = root.appendingPathComponent("copy.sql")
    let zip = root.appendingPathComponent("backup.zip")
    try Data("SELECT 42;\n".utf8).write(to: input)
    let db = DatabaseModel(notifyOperations: false)
    let action = DatabaseAction.export(.file(input), output)
    #expect(action.notice == .backups)
    db.otherOperationInProgress = { true }
    db.schedule(action, at: Date().addingTimeInterval(0.1))
    try #require(db.scheduledTime != nil)
    for _ in 0..<200 where db.scheduledTime != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(db.didFail && db.status.contains("skipped"))
    #expect(!FileManager.default.fileExists(atPath: output.path))
    let backup = BackupModel()
    backup.databaseOperationInProgress = { true }
    let file = BackupInput(kind: .extra, name: "Source", source: input)
    await backup.backup(to: zip, files: [file], databases: [])
    #expect(backup.didFail && !backup.busy && !backup.wasCanceled)
    #expect(!FileManager.default.fileExists(atPath: zip.path))
    backup.databaseOperationInProgress = { false }
    await backup.backup(to: zip, files: [file], databases: [])
    #expect(!backup.didFail)
    #expect(FileManager.default.fileExists(atPath: zip.path))
}

@Test func schemaSelectionsPreserveExactMySQLNames() {
    let composed = DatabaseSchema(name: "caf\u{e9}", encoding: "utf8mb4", collation: "utf8mb4_bin")
    let decomposed = DatabaseSchema(name: "cafe\u{301}", encoding: "utf8mb4", collation: "utf8mb4_bin")
    #expect(composed != decomposed)
    #expect(Set([composed.id, decomposed.id]).count == 2)
}

@Test func transferConnectionUsesExactAccountAndPasswordBytes() {
    func login(_ user: String, _ password: String) -> DatabaseTransferConnection {
        DatabaseTransferConnection(arguments: ["pro", "socket", "/tmp/mysql.sock", user, "auto"],
                                   identifier: "same-instance", passwordLine: password + "\n")
    }
    let source = login("reader", "caf\u{e9}")
    #expect(source == login("reader", "caf\u{e9}"))
    #expect(source != login("writer", "caf\u{e9}"))
    #expect(source != login("reader", "cafe\u{301}"))
    #expect(login("caf\u{e9}", "") != login("cafe\u{301}", ""))
}

@Test @MainActor func databaseReviewRequiresTheConfirmedServerAndAccount() async {
    func connection(_ server: String, _ user: String = "root", _ secret: String = "fixture-secret") -> DatabaseTransferConnection {
        DatabaseTransferConnection(arguments: ["pro", "tcp", "8889", user, "auto"],
                                   identifier: server, passwordLine: secret + "\n")
    }
    let target = DatabaseDestination(name: "forum", encoding: "-", collation: "-", exists: true)
    let action = DatabaseAction.restore(target, .file(URL(fileURLWithPath: "/tmp/fixture.sql")), sync: false)
    let review = DatabaseReview(action: action, destination: connection("first"))
    #expect(review.matches(connection("first")))
    #expect(!review.matches(connection("second")))
    #expect(!review.matches(connection("first", "other")))
    #expect(!review.matches(connection("first", "root", "changed")))
    #expect(!review.matches(nil))
    #expect(review.details.contains("MAMP PRO"))
    #expect(review.details.contains("127.0.0.1:8889"))
    #expect(!review.details.contains("fixture-secret"))
    let model = DatabaseModel(notifyOperations: false)
    let accepted = await model.perform(review)
    #expect(!accepted)
    #expect(model.didFail)
    #expect(model.status.contains("review the destination"))
}

@Test @MainActor func syncPreservesSQLFormatAndRejectsDamagedCopies() async throws {
    let files = FileManager.default
    let root = try BackupArchive.temporaryFolder()
    defer { try? files.removeItem(at: root) }
    let model = DatabaseModel(notifyOperations: false)
    let sql = root.appendingPathComponent("source.sql")
    let zip = root.appendingPathComponent("source.sql.gz")
    let plain = root.appendingPathComponent("copy.sql")
    let compressed = root.appendingPathComponent("copy.SQL.GZ")
    let original = Data("SELECT 42;\n".utf8)
    try original.write(to: sql)
    try TLSProcess.run("/usr/bin/gzip", ["-k", sql.path])
    let zipped = try Data(contentsOf: zip)
    for (source, destination) in [(sql, compressed), (zip, plain)] {
        let accepted = await model.perform(.export(.file(source), destination))
        #expect(!accepted)
        #expect(!files.fileExists(atPath: destination.path))
    }
    let exported = await model.perform(.export(.file(zip), compressed))
    try #require(exported, "\(model.output)")
    #expect(try Data(contentsOf: compressed) == zipped)
    let copied = await model.perform(.export(.file(sql), plain))
    try #require(copied, "\(model.output)")
    #expect(try Data(contentsOf: plain) == original)
    let damaged = root.appendingPathComponent("damaged.sql.gz")
    let output = root.appendingPathComponent("invalid.sql.gz")
    for data in [Data(), original, Data(zipped.dropLast(6))] {
        try data.write(to: damaged)
        let success = await model.perform(.export(.file(damaged), output))
        #expect(!success)
        #expect(!files.fileExists(atPath: output.path))
    }
    #expect(try files.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasPrefix(".mamp-media-") })
}

@Test func portableSiteRoundTrip() throws {
    try withFolder { folder in
        let site = folder.appendingPathComponent("site")
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: false)
        let file = site.appendingPathComponent(".htaccess")
        try Data("original".utf8).write(to: file)
        let work = try PortableBackup.begin(in: folder, sourceRoots: [site])
        let item = try PortableBackup.copy(site, kind: .site, name: "Site", into: work.staging)
        let backup = try PortableBackup.finish(work, items: [item], instructions: "")
        let saved = try #require(try PortableBackup.read(at: backup).items.first)
        try Data("current".utf8).write(to: file)
        let old = try #require(try PortableBackup.restore(saved, from: backup, to: site, replaceExisting: true).previous)
        #expect(try Data(contentsOf: file) == Data("original".utf8))
        #expect(try Data(contentsOf: old.appendingPathComponent(".htaccess")) == Data("current".utf8))
        let payload = PortableBackup.itemFolder(in: backup, item: saved).appendingPathComponent(".htaccess")
        try Data("tampered".utf8).write(to: payload)
        #expect(throws: BackupError.self) {
            try PortableBackup.restore(saved, from: backup, to: site, replaceExisting: true)
        }
        #expect(try Data(contentsOf: file) == Data("original".utf8))
    }
}

@Test func phpRestorePreservesHostSettings() throws {
    try withFolder { folder in
        let source = folder.appendingPathComponent("backup.ini")
        let target = folder.appendingPathComponent("php.ini")
        let initial = "[PHP]\r\nmemory_limit = 128M\r\n[HOST=private.test]\r\nmemory_limit = 64M\r\n"
        try Data(initial.utf8).write(to: target)
        try Data("memory_limit = 512M\nextension = foreign.so\n".utf8).write(to: source)
        let result = try PHPRestoreSettings.restore(from: source, to: (target, target))
        #expect(try Data(contentsOf: result.1) == Data(initial.utf8))
        #expect(try Data(contentsOf: target) == Data(initial.replacingOccurrences(of: "128M", with: "512M").utf8))
    }
}

@Test func phpRestorePreservesCommentsAndInsertsUploadFlagBeforeHost() throws {
    try withFolder { folder in
        let source = folder.appendingPathComponent("backup.ini")
        let target = folder.appendingPathComponent("php.ini")
        let host = "[HOST=private.test]\r\nfile_uploads = Off"
        let initial = "  memory_limit  = \"128M\"  ; local setting\r\n" + host
        try Data(initial.utf8).write(to: target)
        try Data("memory_limit=512M\nfile_uploads=On\n".utf8).write(to: source)
        let result = try PHPRestoreSettings.restore(from: source, to: (target, target))
        #expect(result.0 == 2)
        let expected = "  memory_limit  = 512M  ; local setting\r\n\r\n; Settings restored by MAMP Media Setup\r\nfile_uploads = On\r\n\r\n" + host
        #expect(try Data(contentsOf: target) == Data(expected.utf8))
        _ = try PHPRestoreSettings.restore(from: source, to: (target, target))
        #expect(try Data(contentsOf: target) == Data(expected.utf8))
    }
}

@Test func canceledFileAndPHPRestoresPreserveOriginals() throws {
    try withFolder { root in
        let files = FileManager.default
        let site = root.appendingPathComponent("site")
        try files.createDirectory(at: site, withIntermediateDirectories: false)
        let ini = site.appendingPathComponent("php.ini")
        let incoming = root.appendingPathComponent("incoming.ini")
        try Data("memory_limit = 512M\n".utf8).write(to: incoming)
        let original = Data("memory_limit = 64M\n".utf8)
        try original.write(to: ini)
        let work = try PortableBackup.begin(in: root, sourceRoots: [site])
        let item = try PortableBackup.copy(site, kind: .site, name: "Site", into: work.staging)
        let backup = try PortableBackup.finish(work, items: [item], instructions: "")
        let before = try files.contentsOfDirectory(atPath: root.path).sorted()
        let control = TransferControl()
        #expect(control.cancel())
        TransferControl.$current.withValue(control) {
            #expect(throws: CancellationError.self) {
                try PortableBackup.restore(item, from: backup, to: site, replaceExisting: true)
            }
            #expect(throws: CancellationError.self) {
                try PHPRestoreSettings.restore(from: incoming, to: (ini, ini))
            }
            #expect(throws: CancellationError.self) {
                try BackupArchive.publish(backup, to: root.appendingPathComponent("output.zip"))
            }
        }
        #expect(try files.contentsOfDirectory(atPath: root.path).sorted() == before)
        #expect(try files.contentsOfDirectory(atPath: site.path) == ["php.ini"])
        #expect(try Data(contentsOf: ini) == original)
    }
}

@Test func cancellationCannotOverrideCommittedTransfer() throws {
    try withFolder { root in
        let decision = root.appendingPathComponent("decision")
        let control = TransferControl()
        try control.beginSQL(at: decision)
        try FileManager.default.createDirectory(at: decision, withIntermediateDirectories: false)
        #expect(!control.cancel())
        control.endSQL()
        #expect(!control.cancel())
        let fileControl = TransferControl()
        try fileControl.commit()
        #expect(!fileControl.cancel())
    }
}

@Test @MainActor func taskCancellationStopsBackupBeforePublishing() async throws {
    let root = try BackupArchive.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let zip = root.appendingPathComponent("test.zip")
    let source = root.appendingPathComponent("source.ini")
    try Data("memory_limit = 64M\n".utf8).write(to: source)
    let model = BackupModel()
    let task = Task {
        await model.backup(to: zip, files: [BackupInput(kind: .php, name: "PHP", source: source)], databases: [])
    }
    task.cancel()
    await task.value
    #expect(model.wasCanceled)
    #expect(!model.busy && !model.didFail)
    #expect(!FileManager.default.fileExists(atPath: zip.path))
}

@Test(.enabled(if: FileManager.default.fileExists(atPath: "/Applications/MAMP PRO.app")))
func proRewriteIsRepeatable() throws {
    try withFolder { folder in
        let site = folder.appendingPathComponent("site")
        try FileManager.default.createDirectory(at: site.appendingPathComponent("src"), withIntermediateDirectories: true)
        for file in ["index.php", "admin.php", "src/XF.php"] {
            try Data().write(to: site.appendingPathComponent(file))
        }
        try Data("RewriteEngine On\nRewriteRule ^.*$ index.php [L]\n".utf8).write(to: site.appendingPathComponent("htaccess.txt"))
        let templates = folder.appendingPathComponent("templates")
        let service = FriendlyURLService(proTemplates: templates, backups: folder.appendingPathComponent("backups"))
        _ = try service.apply(site: site, edition: .pro)
        let repeated = try service.apply(site: site, edition: .pro)
        #expect(repeated.backup == nil)
        for name in ["httpd.conf.temp", "httpd-ssl.conf.temp"] {
            let text = try String(contentsOf: templates.appendingPathComponent(name), encoding: .utf8)
            #expect(text.contains("BEGIN MAMP Media Setup XenForo"))
        }
        let access = site.appendingPathComponent(".htaccess")
        let vendor = site.appendingPathComponent("htaccess.txt")
        let custom = "Options -Indexes\n"
        try Data(custom.utf8).write(to: access)
        let rules = """
            <IfModule mod_rewrite.c>
                RewriteEngine On
                RewriteRule ^old$ /new [R]
            </IfModule>
            <IfModule mod_rewrite.c>
                RewriteEngine On
                <IfModule mod_headers.c>
                    Header set X-Test test
                </IfModule>
                RewriteRule ^.*$ index.php [L]
            </IfModule>
            """
        try Data(rules.utf8).write(to: vendor)
        let merged = try service.apply(site: site, edition: .pro)
        let backup = try #require(merged.backup)
        #expect(try Data(contentsOf: backup.appendingPathComponent(".htaccess")) == Data(custom.utf8))
        let result = try String(contentsOf: access, encoding: .utf8)
        #expect(result.hasPrefix(custom))
        #expect(result.contains("Header set X-Test test"))
        #expect(result.contains("index.php [L]"))
        #expect(!result.contains("/new [R]"))
        #expect(try service.apply(site: site, edition: .pro).backup == nil)
        try Data(custom.utf8).write(to: access)
        try Data(rules.dropLast("</IfModule>".count).utf8).write(to: vendor)
        #expect(throws: SSLService.Failure.self) { try service.apply(site: site, edition: .pro) }
        #expect(try Data(contentsOf: access) == Data(custom.utf8))
        try FileManager.default.removeItem(at: access)
        #expect(throws: SSLService.Failure.self) { try service.apply(site: site, edition: .pro) }
        #expect(!FileManager.default.fileExists(atPath: access.path))
        for name in ["httpd.conf.temp", "httpd-ssl.conf.temp"] {
            let file = templates.appendingPathComponent(name)
            let text = try String(contentsOf: file, encoding: .utf8)
            try Data(text.replacingOccurrences(of: "\n", with: "\r\n").utf8).write(to: file)
        }
        try Data("Options -Indexes\r\n".utf8).write(to: access)
        try Data(rules.replacingOccurrences(of: "\n", with: "\r\n").utf8).write(to: vendor)
        let crlf = try service.apply(site: site, edition: .pro)
        let saved = try #require(crlf.backup)
        #expect(try FileManager.default.contentsOfDirectory(atPath: saved.path) == [".htaccess"])
        let mergedText = try String(contentsOf: access, encoding: .utf8)
        #expect(!mergedText.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        #expect(try service.apply(site: site, edition: .pro).backup == nil)
    }
}

@Test(.enabled(if: FileManager.default.fileExists(atPath: "/Applications/MAMP PRO.app")))
func proRewriteRejectsLinksAndPendingEditsDuringValidation() throws {
    try withFolder { folder in
        let files = FileManager.default
        let site = folder.appendingPathComponent("forum")
        try files.createDirectory(at: site.appendingPathComponent("src"), withIntermediateDirectories: true)
        for name in ["index.php", "admin.php", "src/XF.php"] {
            try Data().write(to: site.appendingPathComponent(name))
        }
        try Data("RewriteEngine On\nRewriteRule ^.*$ index.php [L]\n".utf8).write(to: site.appendingPathComponent("htaccess.txt"))
        let data = folder.appendingPathComponent("PRO")
        let alias = folder.appendingPathComponent("linked")
        let pending = data.appendingPathComponent("templates-unsaved/httpd-ssl.conf.temp")
        try files.createDirectory(at: pending.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: alias, withDestinationURL: data)
        let linked = FriendlyURLService(proTemplates: alias.appendingPathComponent("templates"))
        #expect(throws: BackupError.self) { try linked.apply(site: site, edition: .pro) }
        let templates = data.appendingPathComponent("templates")
        #expect(!files.fileExists(atPath: templates.path))

        // Simulate PRO opening a template between the initial check and publication.
        let validator = folder.appendingPathComponent("Library/bin/httpd")
        try files.createDirectory(at: validator.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\ntouch \"$(dirname \"$0\")/../../PRO/templates-unsaved/httpd-ssl.conf.temp\"\necho 'rewrite_module (shared)'\n".utf8).write(to: validator)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: validator.path)
        let service = FriendlyURLService(mampRoot: folder, proTemplates: templates, backups: folder.appendingPathComponent("backups"))
        #expect(throws: BackupError.self) { try service.apply(site: site, edition: .pro) }
        #expect(files.fileExists(atPath: pending.path))
        #expect(!files.fileExists(atPath: site.appendingPathComponent(".htaccess").path))
        #expect(try files.contentsOfDirectory(atPath: templates.path).isEmpty)

        try files.removeItem(at: pending)
        let access = site.appendingPathComponent(".htaccess")
        try files.copyItem(at: site.appendingPathComponent("htaccess.txt"), to: access)
        let editor = """
            #!/bin/sh
            echo 'Options -Indexes' > "$(dirname "$0")/../../forum/.htaccess"
            echo 'rewrite_module (shared)'

            """
        try Data(editor.utf8).write(to: validator)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: validator.path)
        #expect(throws: SSLService.Failure.self) { try service.apply(site: site, edition: .pro) }
        #expect(try Data(contentsOf: access) == Data("Options -Indexes\n".utf8))
        #expect(try files.contentsOfDirectory(atPath: templates.path).isEmpty)
    }
}

@Test func httpsRejectsChangesToStagedConfiguration() throws {
    try withFolder { folder in
        let files = FileManager.default
        let validator = folder.appendingPathComponent("Library/bin/httpd")
        let config = folder.appendingPathComponent(SSLWebServer.apache.configurationPath)
        for file in [validator, config] {
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try Data("#!/bin/sh\necho '# changed during validation' >> \"$3\"\n".utf8).write(to: validator)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: validator.path)
        let original = Data("Listen 8888\n".utf8)
        try original.write(to: config)
        let service = SSLService(mampRoot: folder, storage: folder.appendingPathComponent("ssl"))
        #expect(throws: SSLService.Failure.self) {
            try service.configure(.apache, hostname: "localhost", port: 8443)
        }
        #expect(try Data(contentsOf: config) == original)
        #expect(try files.contentsOfDirectory(atPath: config.deletingLastPathComponent().path) == ["httpd.conf"])
    }
}

@Test func stalledWebServerValidationStops() throws {
    do {
        try TLSProcess.validate("/bin/sleep", ["5"], timeout: 1)
        Issue.record("The validator did not time out.")
    } catch let error as SSLService.Failure {
        #expect(error.localizedDescription.contains("timed out"))
    }
}

@Test(.enabled(if: FileManager.default.fileExists(atPath: "/Applications/MAMP/Library")),
      arguments: SSLWebServer.allCases)
func localHTTPSRoundTrip(server: SSLWebServer) throws {
    try withFolder { folder in
        let files = FileManager.default
        let library = URL(fileURLWithPath: "/Applications/MAMP/Library")
        try files.createSymbolicLink(at: folder.appendingPathComponent("Library"), withDestinationURL: library)
        let config = folder.appendingPathComponent(server.configurationPath)
        try files.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = server == .apache ? """
            ServerRoot "/Applications/MAMP/Library"
            ServerName localhost
            Listen 127.0.0.1:8888
            ErrorLog /dev/null

            """ : """
            error_log stderr;
            pid "\(folder.path)/nginx.pid";
            events {}
            http {
                access_log off;
                server {
                    listen 8888 default_server;
                    # MAMP DOCUMENT_ROOT
                    root "\(folder.path)";
                }
            }

            """
        try Data(original.utf8).write(to: config)
        let service = SSLService(mampRoot: folder, storage: folder.appendingPathComponent("ssl"))
        let change = try service.configure(server, hostname: "localhost", port: 8443)
        #expect(try service.managedSite(server)?.port == 8443)
        _ = try service.remove(server)
        #expect(try Data(contentsOf: config) == Data(original.utf8))
        #expect(try Data(contentsOf: change.backup) == Data(original.utf8))
        let windows = original.replacingOccurrences(of: "\n", with: "\r\n")
        try Data(windows.utf8).write(to: config)
        let updated = try service.configure(server, hostname: "localhost", port: 8443)
        let configured = try String(contentsOf: config, encoding: .utf8)
        #expect(!configured.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        #expect(try service.managedSite(server)?.port == 8443)
        try Data("changed outside the app".utf8).write(to: updated.backup)
        try service.rollBack(server, change: updated)
        #expect(try Data(contentsOf: config) == Data(windows.utf8))
        let noNewline = original.trimmingCharacters(in: .newlines)
        try Data(noNewline.utf8).write(to: config)
        _ = try service.configure(server, hostname: "localhost", port: 8443)
        _ = try service.remove(server)
        #expect(try Data(contentsOf: config) == Data(noNewline.utf8))
    }
}

@Test(.enabled(if: FileManager.default.fileExists(atPath: "/Applications/MAMP/MAMP.app")
               && FileManager.default.fileExists(atPath: "/Applications/MAMP PRO.app")))
@MainActor func installationDefaultsMatchEdition() async {
    let model = SetupModel()
    await model.discover()
    #expect(model.didScanInstallations)
    for (edition, domain) in [(Edition.mamp, "de.appsolute.MAMP"), (.pro, "de.appsolute.mamppro")] {
        guard let value = UserDefaults(suiteName: domain)?.string(forKey: "phpVersion"),
              model.versions.contains(value), model.installedEditions.contains(edition) else { continue }
        model.edition = edition
        #expect(model.version == value)
        #expect(model.defaultsByEdition[edition] == value)
    }
}

@Test @MainActor func refreshFollowsEditionDefaultAndPreservesOtherSelections() {
    let model = SetupModel()
    let scan = "edition\tmamp\nedition\tpro\nphp\t8.2.1\nphp\t8.3.1\nphp\t8.4.1\nactive\t8.2.1\n"
    model.updateInstallations(from: scan + "pro-active\t8.3.1")
    #expect(model.edition == .both)
    #expect(model.version == "8.2.1")
    model.updateInstallations(from: scan.replacingOccurrences(of: "active\t8.2.1", with: "active\t8.3.1") + "pro-active\t8.3.1")
    #expect(model.version == "8.3.1")
    model.version = "8.4.1"
    model.updateInstallations(from: scan + "pro-active\t8.3.1")
    #expect(model.version == "8.4.1")
    model.edition = .pro
    #expect(model.version == "8.3.1")
    model.updateInstallations(from: scan + "pro-active\t8.4.1")
    #expect(model.version == "8.4.1")
    model.version = "8.2.1"
    model.updateInstallations(from: scan + "pro-active\t8.3.1")
    #expect(model.version == "8.2.1")
}

@Test @MainActor func discoveryIgnoresDuplicateAndInvalidTargets() {
    let model = SetupModel()
    model.edition = .pro
    model.updateInstallations(from: """
        edition\tboth
        edition\tmamp
        edition\tpro
        edition\tpro
        active\t8.2.1
        php\t8.2.1
        php\t8.2.1
        php\t8.4.1
        php\tinvalid
        """)
    #expect(model.installedEditions == [.mamp, .pro])
    #expect(model.versions == ["8.4.1", "8.2.1"])
    #expect(model.version == "8.4.1")
    model.edition = .mamp
    #expect(model.version == "8.2.1")
    model.updateInstallations(from: "")
    #expect(model.versions.isEmpty)
    #expect(model.version.isEmpty)
}

@Test func proRestoreRejectsOpenTemplatesAndLinkedParents() throws {
    try withFolder { root in
        let files = FileManager.default
        let source = root.appendingPathComponent("php.ini.temp")
        try Data("memory_limit = 128M\n".utf8).write(to: source)
        let data = root.appendingPathComponent("PRO")
        let target = data.appendingPathComponent("templates/php8.3.1.ini.temp")
        let unsaved = data.appendingPathComponent("templates-unsaved/php8.3.1.ini.temp")
        try files.createDirectory(at: unsaved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: unsaved)
        #expect(throws: BackupError.self) {
            try PHPRestoreSettings.restore(from: source, to: (source, target))
        }
        let link = root.appendingPathComponent("alias")
        try files.createSymbolicLink(at: link, withDestinationURL: data)
        try files.removeItem(at: unsaved)
        #expect(throws: BackupError.self) {
            try PHPRestoreSettings.restore(from: source, to: (source, link.appendingPathComponent("templates/php8.3.1.ini.temp")))
        }
        #expect(!files.fileExists(atPath: target.deletingLastPathComponent().path))
    }
}

@Test func newPROTemplateDoesNotReplaceAnotherEditorsChanges() throws {
    try withFolder { folder in
        let incoming = folder.appendingPathComponent("backup.ini")
        let fallback = folder.appendingPathComponent("php.ini.temp")
        let target = folder.appendingPathComponent("custom.ini.temp")
        try Data("memory_limit = 512M\n".utf8).write(to: incoming)
        try Data("memory_limit = 64M\n".utf8).write(to: fallback)
        _ = try PHPRestoreSettings.restore(from: incoming, to: (fallback, target))
        #expect(try Data(contentsOf: target) == Data(contentsOf: incoming))
        try Data("memory_limit = 256M\n".utf8).write(to: target)
        #expect(throws: BackupError.self) {
            try PHPRestoreSettings.restore(from: incoming, to: (fallback, target))
        }
        #expect(try Data(contentsOf: target) == Data("memory_limit = 256M\n".utf8))
    }
}

@Test func cloudFolderIsReusableAndRejectsLinks() throws {
    try withFolder { drive in
        let folder = try CloudBackupFolder.prepare(in: drive)
        let content = folder.appendingPathComponent("keep.txt")
        try Data("saved".utf8).write(to: content)
        #expect(try CloudBackupFolder.prepare(in: drive) == folder)
        #expect(try Data(contentsOf: content) == Data("saved".utf8))
        try FileManager.default.moveItem(at: folder, to: drive.appendingPathComponent("other"))
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: drive)
        #expect(throws: (any Error).self) { try CloudBackupFolder.prepare(in: drive) }
        let missing = drive.appendingPathComponent("unavailable")
        #expect(throws: BackupError.self) { try CloudBackupFolder.prepare(in: missing) }
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }
}

@Test @MainActor func openingInvalidBackupClearsPreviousSelection() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let site = folder.appendingPathComponent("site")
    try FileManager.default.createDirectory(at: site, withIntermediateDirectories: false)
    try Data().write(to: site.appendingPathComponent("Icon\r"))
    try Data("site".utf8).write(to: site.appendingPathComponent("index.php"))
    let work = try PortableBackup.begin(in: folder, sourceRoots: [site])
    let item = try PortableBackup.copy(site, kind: .site, name: "Site", into: work.staging)
    #expect(item.entries.count == 1)
    let backup = try PortableBackup.finish(work, items: [item], instructions: "")
    let model = BackupModel()
    #expect(await model.open(backup))
    let opened = await model.open(site)
    #expect(!opened)
    #expect(model.manifest == nil)
    #expect(model.backupDirectory == nil)
}

@Test @MainActor func proBackupUsesCurrentTemplateAndRejectsUnsavedChanges() async throws {
    let files = FileManager.default
    let root = try BackupArchive.temporaryFolder()
    defer { try? files.removeItem(at: root) }
    let fallback = root.appendingPathComponent("php.ini.temp")
    let target = root.appendingPathComponent("PRO/templates/php8.3.36.ini.temp")
    let pending = root.appendingPathComponent("PRO/templates-unsaved/php8.3.36.ini.temp")
    try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try files.createDirectory(at: pending.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("memory_limit = 64M\n".utf8).write(to: fallback)
    let input = BackupInput(kind: .php, name: "PRO PHP", source: fallback, proTemplate: target)
    #expect(try input.currentSource() == fallback)
    let expected = Data("memory_limit = 512M\n".utf8)
    try expected.write(to: target)
    let model = BackupModel()
    let zip = root.appendingPathComponent("php.zip")
    try Data().write(to: pending)
    await model.backup(to: zip, files: [input], databases: [])
    #expect(model.didFail)
    #expect(!files.fileExists(atPath: zip.path))
    try files.removeItem(at: pending)
    await model.backup(to: zip, files: [input], databases: [])
    try #require(!model.didFail, "\(model.message)")
    let item = try #require(try BackupArchive.read(zip).items.first)
    try BackupArchive.withContents(of: zip, item: item) { folder in
        let payload = PortableBackup.itemFolder(in: folder, item: item).appendingPathComponent("php.ini")
        let restored = try Data(contentsOf: payload)
        #expect(restored == expected)
    }
}

@Test func phpEditDuringCompressionPreventsPublication() throws {
    try withFolder { root in
        let ini = root.appendingPathComponent("php.ini")
        try Data("memory_limit = 128M\n".utf8).write(to: ini)
        let input = BackupInput(kind: .php, name: "MAMP PHP", source: ini)
        let work = try PortableBackup.begin(in: root, sourceRoots: [ini])
        let item = try input.copy(into: work.staging)
        let folder = try PortableBackup.finish(work, items: [item], instructions: "")
        let zip = root.appendingPathComponent("settings.zip")
        let before = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        #expect(throws: BackupError.self) {
            try BackupArchive.publish(folder, to: zip) {
                try Data("memory_limit = 512M\n".utf8).write(to: ini)
                try input.verifyPHP(item)
            }
        }
        #expect(try Data(contentsOf: ini) == Data("memory_limit = 512M\n".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == before)
    }
}

@Test @MainActor func changedEmptySiteArchiveCannotReplaceAnExistingSite() async throws {
    let files = FileManager.default
    let root = try BackupArchive.temporaryFolder()
    defer { try? files.removeItem(at: root) }
    let empty = root.appendingPathComponent("empty")
    let site = root.appendingPathComponent("live")
    for directory in [empty, site] {
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
    }
    let sentinel = site.appendingPathComponent("index.php")
    try Data("existing".utf8).write(to: sentinel)
    let zip = root.appendingPathComponent("backup.zip")
    let model = BackupModel()
    let input = BackupInput(kind: .site, name: "Example", source: empty)
    await model.backup(to: zip, files: [input], databases: [])
    let opened = await model.open(zip)
    try #require(opened)
    let selected = try #require(model.manifest?.items.first)
    try files.removeItem(at: zip)
    await model.backup(to: zip, files: [input], databases: [])
    try #require(!model.didFail, "\(model.message)")
    await model.restoreFiles(selected, to: root, name: "live", replace: true)
    #expect(model.didFail)
    #expect(try Data(contentsOf: sentinel) == Data("existing".utf8))
}

@Test @MainActor func zipBackupRoundTrip() async throws {
    let files = FileManager.default
    let root = try BackupArchive.temporaryFolder()
    defer { try? files.removeItem(at: root) }
    let site = root.appendingPathComponent("site")
    try files.createDirectory(at: site.appendingPathComponent("empty"), withIntermediateDirectories: true)
    try Data("hello".utf8).write(to: site.appendingPathComponent(".htaccess"))
    try Data().write(to: site.appendingPathComponent("café.txt"))
    let zip = root.appendingPathComponent("portable.zip")
    let model = BackupModel()
    let input = BackupInput(kind: .site, name: "Example", source: site)
    let alias = root.appendingPathComponent("alias")
    try files.createSymbolicLink(at: alias, withDestinationURL: site)
    for parent in [site, alias.appendingPathComponent("empty")] {
        let unsafe = parent.appendingPathComponent("private.zip")
        await model.backup(to: unsafe, files: [input], databases: [])
        #expect(model.didFail)
        #expect(!files.fileExists(atPath: unsafe.path))
    }
    await model.backup(to: zip, files: [input], databases: [])
    try #require(!model.didFail, "\(model.message)")
    #expect(model.revealedItem == zip)
    await model.backup(to: zip, files: [input], databases: [])
    #expect(model.didFail)
    let opened = await model.open(zip)
    try #require(opened, "\(model.message)")
    let saved = try #require(model.manifest?.items.first)
    await model.restoreFiles(saved, to: root, name: "restored", replace: false)
    try #require(!model.didFail, "\(model.message)")
    #expect(try Data(contentsOf: root.appendingPathComponent("restored/.htaccess")) == Data("hello".utf8))
    #expect(files.fileExists(atPath: root.appendingPathComponent("restored/empty").path))
    #expect(files.fileExists(atPath: root.appendingPathComponent("restored/café.txt").path))
    let restored = try #require(model.restoredSite)
    #expect(try PortableBackup.restoreDestination(at: restored.url) == restored.identity)
    try files.moveItem(at: restored.url, to: root.appendingPathComponent("moved-site"))
    try files.createDirectory(at: restored.url, withIntermediateDirectories: false)
    await model.registerSite(host: "fixture.test")
    #expect(model.didFail)
    #expect(model.message.contains("restored site folder changed"))
    try Data("broken".utf8).write(to: zip)
    let invalid = await model.open(zip)
    #expect(!invalid)
    #expect(model.manifest == nil)
}

@Test @MainActor func canceledArchiveOpenClearsSelectionAndAllowsRetry() async throws {
    let root = try BackupArchive.temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("php.ini")
    try Data("memory_limit = 64M\n".utf8).write(to: source)
    let zip = root.appendingPathComponent("settings.zip")
    let model = BackupModel()
    await model.backup(to: zip, files: [BackupInput(kind: .php, name: "PHP", source: source)], databases: [])
    try #require(await model.open(zip))
    let task = Task { await model.open(zip) }
    task.cancel()
    let opened = await task.value
    #expect(!opened)
    #expect(model.wasCanceled && !model.busy && !model.didFail)
    #expect(model.manifest == nil && model.backupDirectory == nil)
    #expect(await model.open(zip))
    #expect(!model.wasCanceled)
}

@Test func multiChunkSiteRestorePreservesLiveFilesOnLateChecksumFailure() throws {
    try withFolder { root in
        let files = FileManager.default
        let site = root.appendingPathComponent("source")
        let nested = site.appendingPathComponent("media")
        let live = root.appendingPathComponent("htdocs")
        try files.createDirectory(at: nested, withIntermediateDirectories: true)
        try files.createDirectory(at: live, withIntermediateDirectories: false)
        let sentinel = live.appendingPathComponent("index.php")
        try Data("live".utf8).write(to: sentinel)
        for index in 0..<513 {
            try Data("file-\(index)".utf8).write(to: nested.appendingPathComponent("\(index).txt"))
        }
        let work = try PortableBackup.begin(in: root, sourceRoots: [site])
        let item = try PortableBackup.copy(site, kind: .site, name: "Site", into: work.staging)
        let folder = try PortableBackup.finish(work, items: [item], instructions: "")
        let archive = root.appendingPathComponent("site.zip")
        try BackupArchive.publish(folder, to: archive)
        let selected = try #require(try BackupArchive.read(archive).items.first)
        #expect(selected.entries.count == 514)
        let payload = PortableBackup.itemFolder(in: folder, item: item)
        try Data("file-bad".utf8).write(to: payload.appendingPathComponent("media/512.txt"))
        let damaged = root.appendingPathComponent("damaged.zip")
        let names = try files.contentsOfDirectory(atPath: folder.path)
        try TLSProcess.run("/usr/bin/tar", ["--format", "zip", "--no-mac-metadata",
                                           "-cf", damaged.path, "-C", folder.path, "--"] + names)
        let before = try files.contentsOfDirectory(atPath: root.path).sorted()
        #expect(throws: BackupError.self) {
            try PortableBackup.restore(selected, from: damaged, to: live, replaceExisting: true)
        }
        #expect(try files.contentsOfDirectory(atPath: root.path).sorted() == before)
        #expect(try Data(contentsOf: sentinel) == Data("live".utf8))
        let result = try PortableBackup.restore(selected, from: archive, to: live, replaceExisting: true)
        let previous = try #require(result.previous)
        #expect(try Data(contentsOf: previous.appendingPathComponent("index.php")) == Data("live".utf8))
        #expect(try files.contentsOfDirectory(atPath: live.appendingPathComponent("media").path).count == 513)
        #expect(try Data(contentsOf: live.appendingPathComponent("media/512.txt")) == Data("file-512".utf8))
    }
}

@Test func archiveRestoresOnlySelectedPayloadAndChecksIntegrity() throws {
    try withFolder { root in
        let work = try PortableBackup.begin(in: root, sourceRoots: [])
        let ini = root.appendingPathComponent("original.ini")
        try Data("memory_limit = 256M".utf8).write(to: ini)
        let php = try PortableBackup.copy(ini, kind: .php, name: "PHP", into: work.staging)
        let sql = root.appendingPathComponent("database.sql")
        try Data("SELECT 1;".utf8).write(to: sql)
        let database = try PortableBackup.copy(sql, kind: .database, name: "DB", into: work.staging)
        let folder = try PortableBackup.finish(work, items: [php, database], instructions: "")
        let archive = root.appendingPathComponent("items.zip")
        try BackupArchive.publish(folder, to: archive)
        let manifest = try BackupArchive.read(archive)
        #expect(manifest.items == [php, database])
        for item in manifest.items {
            let direct = try BackupArchive.temporaryFolder(in: root)
            try BackupArchive.materialize(item, from: archive, into: direct)
            let expected = item == php ? "php.ini" : "database.sql"
            #expect(try FileManager.default.contentsOfDirectory(atPath: direct.path) == [expected])
            #expect(try Data(contentsOf: direct.appendingPathComponent(expected)) == Data(contentsOf: item == php ? ini : sql))
            try BackupArchive.withContents(of: archive, item: item) { payload in
                let other = item == php ? database : php
                #expect(!FileManager.default.fileExists(atPath: PortableBackup.itemFolder(in: payload, item: other).path))
                let stage = try BackupArchive.temporaryFolder(in: root)
                try PortableBackup.materialize(item, from: payload, into: stage)
                let file = stage.appendingPathComponent(item == php ? "php.ini" : "database.sql")
                #expect(try Data(contentsOf: file) == Data(contentsOf: item == php ? ini : sql))
            }
        }
        let changed = PortableBackup.itemFolder(in: folder, item: database).appendingPathComponent("database.sql")
        try Data("SELECT 2;".utf8).write(to: changed)
        let tampered = root.appendingPathComponent("changed.zip")
        #expect(throws: BackupError.self) { try BackupArchive.publish(folder, to: tampered) }
        #expect(!FileManager.default.fileExists(atPath: tampered.path))
        // Simulate an externally modified archive independently of our publisher.
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        try TLSProcess.run("/usr/bin/tar", ["--format", "zip", "--no-mac-metadata",
                                           "-cf", tampered.path, "-C", folder.path, "--"] + names)
        let stage = try BackupArchive.temporaryFolder(in: root)
        #expect(throws: BackupError.self) {
            try BackupArchive.withContents(of: tampered, item: database) { payload in
                try PortableBackup.materialize(database, from: payload, into: stage)
            }
        }
    }
}

@Test @MainActor func encryptedDatabaseLoginRoundTrip() async throws {
    let files = FileManager.default
    let root = try BackupArchive.temporaryFolder()
    defer { try? files.removeItem(at: root) }
    let work = try PortableBackup.begin(in: root, sourceRoots: [])
    let dump = root.appendingPathComponent("database.sql")
    try Data("SELECT 1;".utf8).write(to: dump)
    let db = try PortableBackup.copy(dump, kind: .database, name: "example", into: work.staging)
    let digest = try #require(db.entries.first?.sha256)
    let login = BackupLogin(username: "fixture-account", password: "fixture-secret-🔑")
    let phrase = "different fixture passphrase"
    let encrypted = try login.seal(passphrase: phrase, id: db.id, name: db.name, digest: digest)
    let item = BackupItem(id: db.id, kind: .database, name: db.name, encoding: nil, collation: nil,
                          entries: db.entries, login: encrypted)
    let folder = try PortableBackup.finish(work, items: [item], instructions: "")
    let index = try String(contentsOf: folder.appendingPathComponent(BackupManifest.filename), encoding: .utf8)
    #expect(!index.contains(login.username))
    #expect(!index.contains(login.password))
    #expect(!index.contains(phrase))
    let zip = root.appendingPathComponent("credentials.zip")
    try BackupArchive.publish(folder, to: zip)
    let model = BackupModel()
    let opened = await model.open(zip)
    try #require(opened)
    let saved = try #require(model.manifest?.items.first)
    await model.unlockLogin(saved, passphrase: "wrong passphrase")
    #expect(model.didFail)
    #expect(model.database.password.isEmpty)
    await model.unlockLogin(saved, passphrase: phrase)
    #expect(!model.didFail)
    #expect(model.database.username == login.username)
    #expect(model.database.password == login.password)
    #expect(!model.database.connected)
    await model.unlockLogin(saved, passphrase: "incorrect on retry")
    #expect(model.didFail)
    #expect(model.database.password.isEmpty)
    model.database.username = "original-account"
    model.database.password = "previous-fixture-password"
    await model.unlockLogin(saved, passphrase: phrase)
    #expect(model.database.username == login.username)
    let stale = DatabaseTransferConnection(arguments: ["pro", "tcp", "8889", login.username, "auto"],
                                           identifier: "previous-server", passwordLine: login.password + "\n")
    await model.restoreDatabase(saved, name: "example", replace: true, useDefaults: true, connection: stale)
    #expect(model.didFail)
    #expect(model.message.contains("destination connection changed"))
    #expect(model.database.username == "original-account")
    #expect(model.database.password == "previous-fixture-password")
    await model.unlockLogin(saved, passphrase: phrase)
    #expect(model.database.username == login.username)
    model.closeBackup()
    #expect(model.database.username == "original-account")
    #expect(model.database.password == "previous-fixture-password")
    #expect(!model.database.connected)
    let reopened = await model.open(zip)
    try #require(reopened)
    try files.removeItem(at: zip)
    await model.unlockLogin(saved, passphrase: phrase)
    #expect(model.didFail)
    #expect(model.database.username == "original-account")
    #expect(model.database.password == "previous-fixture-password")
    let swapped = BackupItem(id: UUID(), kind: .database, name: db.name, encoding: nil, collation: nil,
                             entries: db.entries, login: encrypted)
    #expect(throws: BackupError.self) { try BackupLogin.unlock(swapped, passphrase: phrase) }
}
