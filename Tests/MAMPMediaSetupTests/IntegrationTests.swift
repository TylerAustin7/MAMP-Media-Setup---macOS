import Foundation
import Testing
@testable import MAMPMediaSetup

private func withFolder(_ body: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    try body(folder)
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
        let old = try #require(try PortableBackup.restore(saved, from: backup, to: site, replaceExisting: true))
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
    model.edition = .pro
    #expect(model.version == "8.3.1")
    model.updateInstallations(from: scan + "pro-active\t8.4.1")
    #expect(model.version == "8.4.1")
    model.version = "8.2.1"
    model.updateInstallations(from: scan + "pro-active\t8.3.1")
    #expect(model.version == "8.2.1")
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
    try Data("broken".utf8).write(to: zip)
    let invalid = await model.open(zip)
    #expect(!invalid)
    #expect(model.manifest == nil)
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
    model.closeBackup()
    #expect(model.database.username == "original-account")
    #expect(model.database.password == "previous-fixture-password")
    #expect(!model.database.connected)
    let swapped = BackupItem(id: UUID(), kind: .database, name: db.name, encoding: nil, collation: nil,
                             entries: db.entries, login: encrypted)
    #expect(throws: BackupError.self) { try BackupLogin.unlock(swapped, passphrase: phrase) }
}
