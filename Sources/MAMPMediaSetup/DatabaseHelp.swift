import SwiftUI

enum HelpTopic: String, CaseIterable, Identifiable {
    case overview, howTo, requirements
    var id: Self { self }

    var label: String {
        switch self {
        case .overview: "Help"
        case .howTo: "How To"
        case .requirements: "Requirements"
        }
    }

    var title: String {
        switch self {
        case .overview: "MAMP Media Setup Help"
        case .howTo: "How to Restore, Sync, and Revert"
        case .requirements: "System Requirements"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "questionmark.circle"
        case .howTo: "list.bullet.rectangle"
        case .requirements: "checkmark.shield"
        }
    }
}

enum SetupBundleMetadata {
    static var website: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "WebsiteURL") as? String).flatMap(URL.init(string:))
    }

    static var sourceRepository: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "SourceRepositoryURL") as? String).flatMap(URL.init(string:))
    }

    static var copyright: String? {
        Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String
    }

    static var minimumMAMPVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "MAMPMediaSetupMinimumMAMPVersion") as? String) ?? "7.0"
    }

    static var minimumMacOSVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String) ?? "26.0"
    }
}

struct DatabaseHelpSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var topic: HelpTopic
    let installedVersions: [Edition: String]
    let didScan: Bool
    let homebrewStatus: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 13) {
                Image(systemName: topic.symbol)
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(Color(red: 0.13, green: 0.61, blue: 0.58))
                    .accessibilityHidden(true)
                Text(topic.title)
                    .font(.title2.weight(.semibold))
            }
            .padding(20)
            Picker("Help topic", selection: $topic) {
                ForEach(HelpTopic.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Help topic")
            .padding(.horizontal, 20)
            .padding(.bottom, 15)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 19) {
                    switch topic {
                    case .overview: topics
                    case .howTo: steps
                    case .requirements: requirements
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .id(topic)
            Divider()
            HStack {
                if let copyright = SetupBundleMetadata.copyright {
                    Text(copyright).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 570, height: 500)
    }

    private var topics: some View {
        Group {
            section("Database menu", "Restore Database imports a single MySQL database from a .sql or .sql.gz dump. Sync Database copies a SQL dump or database between local MySQL connections and can export a SQL file. Revert Restore lists the saved states for that server.")
            section("Compatible backups", "Use a logical dump that your MAMP MySQL version can read. A dump that declares several databases, requires a global privilege, or uses unsupported SQL can fail during staging. SQLite files and PostgreSQL dumps require a MySQL-compatible export.")
            section("Before replacing a database", "Pause sites or jobs that write to the destination. MySQL schema changes are applied after a staging import and a backup. A failed write triggers recovery from the saved state.")
            section("Where restore points live", "Backups are stored in your macOS account’s Application Support folder under MAMP Media Setup › Database Backups. They contain database data. The app keeps each point so you can revert after reopening it.")
            section("Backup & Restore", "Open Backup › Backup & Restore to save site folders, MySQL dumps, PHP settings, and other files in one ZIP archive. Choose Save ZIP to export or Open ZIP to restore. Use Open Legacy Folder for older backups. The backup includes instructions for Windows and other computers.")
            section("XenForo friendly URLs", "Open Web Server › XenForo Friendly URLs to enable Apache rewrite support for a selected XenForo site. After Apache loads the configuration, enable Use full friendly URLs in the XenForo Admin CP’s Search engine optimization options.")
            section("SSL Manager", "Open SSL › SSL Manager to install and verify HTTPS for MAMP Apache or Nginx. All-users trust uses System Keychain after macOS administrator approval. Use Browser Extensions for the local HTTPS button in Safari or Edge. MAMP PRO can create a new HTTPS site from the manager. For an existing PRO site, attach the generated files under Sites › SSL.")
            section("PHP and media tools", "Use the main Setup window to enable GMP and Imagick, make FFmpeg available, and configure large uploads for a selected PHP version.")
        }
    }

    private var steps: some View {
        Group {
            section("1. Connect to the right server", "Start MySQL in MAMP or MAMP PRO. Open Database › Restore Database. Choose the matching edition and select Socket or TCP. Enter the Unix socket path or loopback TCP port, then enter your MySQL credentials and click Connect.")
            section("2. Choose a dump and destination", "Choose a .sql or .sql.gz file. Select an existing database, or use New Database to set a name, encoding, and collation. The new database is created only after confirmation.")
            section("3. Review and restore", "Click Start Restore and confirm the destination name. Use an account that can create databases, create scoped import accounts, and back up the selected schema. Watch the status in the sheet.")
            section("4. Revert a restore", "Open Database › Revert Restore and connect to the same MySQL server. Choose a point and review its date and previous state. Reverting a newly created database removes it after saving its current contents.")
            section("Copy a local database", "Open Database › Sync Database. Set From and To separately, choose a source database or dump, then choose a different database or an export location. Use Schedule to run the sync once while the app stays open.")
        }
    }

    private var requirements: some View {
        Group {
            section("Mac", "A Mac with Apple silicon and macOS \(SetupBundleMetadata.minimumMacOSVersion) or later.")
            section("MAMP installation", "MAMP or MAMP PRO \(SetupBundleMetadata.minimumMAMPVersion) or later. Releases in the 7.x and 8.x series and newer releases qualify.")
            section("Homebrew", "Homebrew can install missing FFmpeg tools and Autoconf for GMP builds. Open Homebrew › Check for Homebrew Updates to check the latest release or download the official Apple silicon installer.")
            VStack(alignment: .leading, spacing: 6) {
                Text("Detected on this Mac").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach([Edition.mamp, .pro], id: \.self) { edition in
                    LabeledContent(edition.title, value: installedVersions[edition] ?? (didScan ? "Not installed" : "Checking…"))
                }
                LabeledContent("Homebrew", value: homebrewStatus)
            }
            section("Feature tools", "Use the PHP versions installed with MAMP for PHP setup. Start the selected installation’s MySQL server to use database tools.")
            if let site = SetupBundleMetadata.website {
                Link("Tyler Austin website", destination: site)
            }
        }
    }

    private func section(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(text).fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
        }
    }
}
