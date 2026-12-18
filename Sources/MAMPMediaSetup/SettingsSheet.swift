import AppKit
import SwiftUI

enum AppAppearance: String, CaseIterable, Identifiable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    var id: Self { self }
    var nativeAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

enum BackupLocation: String, CaseIterable, Identifiable {
    case local = "Mac Folder"
    case cloud = "iCloud Drive"
    case usb = "USB or External Drive"

    var id: Self { self }
    var start: URL? {
        switch self {
        case .local: FileManager.default.homeDirectoryForCurrentUser
        case .cloud: CloudBackupFolder.drive
        case .usb: URL(fileURLWithPath: "/Volumes", isDirectory: true)
        }
    }
}

struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearance") private var appearance = AppAppearance.system
    @AppStorage("startupEdition") private var startupEdition = Edition.both
    @AppStorage("backupLocation") private var backupLocation = BackupLocation.local

    let updater: AppUpdater
    let operationInProgress: Bool

    private var version: String {
        let info = Bundle.main.infoDictionary
        let release = info?["CFBundleShortVersionString"] as? String ?? "Development"
        guard let build = info?["CFBundleVersion"] as? String else { return release }
        return "\(release) (\(build))"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Settings").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(20)
            Divider()
            Form {
                Section {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(AppAppearance.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Edition at launch", selection: $startupEdition) {
                        ForEach(Edition.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Default backup location", selection: $backupLocation) {
                        ForEach(BackupLocation.allCases) { Text($0.rawValue).tag($0) }
                    }
                } header: {
                    Label("General", systemImage: "slider.horizontal.3")
                } footer: {
                    Text("If your preferred edition is unavailable, the app selects an installed edition. The backup location applies the next time you open Backup & Restore.")
                }
                Section {
                    LabeledContent("Installed version", value: version)
                    Toggle("Automatically check for updates", isOn: Binding(
                        get: { updater.automaticChecks }, set: updater.setAutomaticChecks
                    ))
                    Picker("Check frequency", selection: Binding(
                        get: { updater.interval }, set: updater.setInterval
                    )) {
                        Text("Daily").tag(86_400.0)
                        Text("Weekly").tag(604_800.0)
                        Text("Every 30 days").tag(2_592_000.0)
                        if ![86_400.0, 604_800.0, 2_592_000.0].contains(updater.interval) {
                            Text("Custom").tag(updater.interval)
                        }
                    }
                    .disabled(!updater.automaticChecks)
                    Toggle("Automatically download and install updates", isOn: Binding(
                        get: { updater.automaticDownloads }, set: updater.setAutomaticDownloads
                    ))
                    .disabled(!updater.automaticChecks || !updater.allowsDownloads)
                    HStack {
                        Text(updater.lastCheck.map { "Last checked \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "No previous check")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Check Now…", action: updater.checkForUpdates)
                            .disabled(!updater.canCheck || operationInProgress)
                    }
                } header: {
                    Label("Software Updates", systemImage: "arrow.triangle.2.circlepath")
                } footer: {
                    if !updater.isAvailable {
                        Text("Update checks are unavailable in this build.")
                    } else if operationInProgress {
                        Text("Manual update checks are available after the current operation finishes.")
                    }
                }
                .disabled(!updater.isAvailable)
                NotificationPreferences()
            }
            .formStyle(.grouped)
        }
        .frame(width: 550, height: 555)
    }
}

#Preview {
    SettingsSheet(updater: AppUpdater(), operationInProgress: false)
}
