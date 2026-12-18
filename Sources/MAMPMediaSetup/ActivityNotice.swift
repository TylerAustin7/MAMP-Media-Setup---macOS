import AppKit
import SwiftUI
import UserNotifications

enum ActivityNotice: String, CaseIterable, Identifiable {
    case updates, backups, restores

    var id: String { rawValue }
    var key: String { "notify.\(rawValue)" }
    static let remoteKey = "notify.remote"

    static func shouldPresent(remote: Bool, thread: String, defaults: UserDefaults = .standard) -> Bool {
        if remote { return defaults.bool(forKey: remoteKey) }
        guard let notice = allCases.first(where: { $0.key == thread }) else { return false }
        return defaults.bool(forKey: notice.key)
    }
    var label: String {
        switch self {
        case .updates: String(localized: "notifications.updates", defaultValue: "Software updates")
        case .backups: String(localized: "notifications.backups", defaultValue: "Backups and SQL exports")
        case .restores: String(localized: "notifications.restores", defaultValue: "Restores, syncs, and reverts")
        }
    }

    func post(_ title: String, body: String, identifier: String = UUID().uuidString) {
        guard UserDefaults.standard.bool(forKey: key), Bundle.main.bundleURL.pathExtension == "app" else { return }
        Task {
            guard Self.shouldPresent(remote: false, thread: key) else { return }
            let center = UNUserNotificationCenter.current()
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.threadIdentifier = key
            try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
        }
    }

    func finished(_ operation: String, failed: Bool) {
        post(failed ? "\(operation) failed" : "\(operation) complete",
             body: failed ? "Open MAMP Media Setup to review the details." : "The operation finished successfully.")
    }
}

@MainActor
@Observable
final class PushRegistration {
    static let shared = PushRegistration()
    private(set) var enabled = UserDefaults.standard.bool(forKey: ActivityNotice.remoteKey)
    private(set) var registering = false
    private(set) var token: Data?
    private(set) var problem: String?

    func resume() {
        guard enabled else { return }
        registering = true
        problem = nil
        NSApp.registerForRemoteNotifications()
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value, forKey: ActivityNotice.remoteKey)
        if value {
            resume()
        } else {
            NSApp.unregisterForRemoteNotifications()
            registering = false
            problem = nil
            token = nil
        }
    }

    func registered(_ deviceToken: Data) {
        guard enabled else { return }
        registering = false
        problem = nil
        // APNs can rotate the token. Keep only the current value in memory.
        token = deviceToken
    }

    func failed(_ error: Error) {
        guard enabled else { return }
        registering = false
        token = nil
        problem = error.localizedDescription
    }

    func copyToken() {
        guard let token else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(token.map { String(format: "%02x", $0) }.joined(), forType: .string)
    }
}

struct NotificationPreferences: View {
    @Environment(\.appearsActive) private var active
    @State private var status: UNAuthorizationStatus = .notDetermined
    private let push = PushRegistration.shared
    @State private var pending = false
    @State private var problem: String?
    @AppStorage("notify.updates") private var updates = false
    @AppStorage("notify.backups") private var backups = false
    @AppStorage("notify.restores") private var restores = false

    var body: some View {
        Section {
            Toggle("Enable push notifications", isOn: Binding(get: { push.enabled }, set: setPush))
            if push.enabled {
                if push.registering {
                    Text("Registering with Apple…")
                } else if let error = push.problem {
                    Text(error).foregroundStyle(.red)
                    Button("Retry Registration") { push.resume() }
                } else if push.token != nil {
                    HStack {
                        Label("Registered with Apple", systemImage: "checkmark.circle")
                        Spacer()
                        Button("Copy APNs Device Token") { push.copyToken() }
                    }
                }
                Text("Remote push notifications require an APNs provider. Local alerts work independently while the app is running.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            preference(.updates, $updates)
            preference(.backups, $backups)
            preference(.restores, $restores)
        } header: {
            Label("Notifications", systemImage: "bell")
        } footer: {
            if status == .denied {
                Text("Allow MAMP Media Setup in System Settings → Notifications to receive alerts.")
            } else {
                Text(problem ?? "Show alerts on this Mac when an update is found or downloaded, or when a task finishes or fails. Names and paths stay private.")
            }
        }
        .disabled(pending || Bundle.main.bundleURL.pathExtension != "app")
        .task(id: active) {
            guard active, Bundle.main.bundleURL.pathExtension == "app" else { return }
            status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
    }

    private func setPush(_ enabled: Bool) {
        problem = nil
        guard enabled else { push.setEnabled(false); return }
        pending = true
        Task {
            defer { pending = false }
            let center = UNUserNotificationCenter.current()
            do {
                let granted = try await center.requestAuthorization(options: [.alert, .sound])
                status = await center.notificationSettings().authorizationStatus
                if granted { push.setEnabled(true) }
            } catch { problem = error.localizedDescription }
        }
    }

    private func preference(_ notice: ActivityNotice, _ preference: Binding<Bool>) -> some View {
        Toggle(notice.label, isOn: Binding(get: { preference.wrappedValue }, set: { enabled in
            problem = nil
            guard enabled else { preference.wrappedValue = false; return }
            pending = true
            Task {
                defer { pending = false }
                let center = UNUserNotificationCenter.current()
                do {
                    preference.wrappedValue = try await center.requestAuthorization(options: [.alert, .sound])
                    status = await center.notificationSettings().authorizationStatus
                } catch { problem = error.localizedDescription }
            }
        }))
    }
}
