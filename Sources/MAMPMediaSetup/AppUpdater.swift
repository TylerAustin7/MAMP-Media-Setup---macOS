import AppKit
import Observation
import Sparkle
import SwiftUI
import UserNotifications

@MainActor
@Observable
final class AppUpdater: NSObject, SPUUpdaterDelegate {
    private(set) var canCheck = false
    private(set) var automaticChecks = false
    private(set) var automaticDownloads = false
    private(set) var allowsDownloads = false
    private(set) var interval: TimeInterval = 86_400
    private(set) var lastCheck: Date?
    private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored var operationInProgress: () -> Bool = { false }
    @ObservationIgnored private var pendingRelaunch: (() -> Void)?

    var isAvailable: Bool { controller != nil }

    func start() {
        guard controller == nil, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        let controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil
        )
        self.controller = controller
        // Sparkle can also change preferences from its own update dialogs.
        let updater = controller.updater
        func observe<Value>(_ key: KeyPath<SPUUpdater, Value>) {
            observations.append(updater.observe(key, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.refresh() }
            })
        }
        observe(\.canCheckForUpdates)
        observe(\.automaticallyChecksForUpdates)
        observe(\.automaticallyDownloadsUpdates)
        observe(\.allowsAutomaticUpdates)
        observe(\.updateCheckInterval)
        observe(\.lastUpdateCheckDate)
        refresh()
    }

    private func refresh() {
        guard let updater = controller?.updater else { return }
        canCheck = updater.canCheckForUpdates
        automaticChecks = updater.automaticallyChecksForUpdates
        automaticDownloads = updater.automaticallyDownloadsUpdates
        allowsDownloads = updater.allowsAutomaticUpdates
        interval = updater.updateCheckInterval
        lastCheck = updater.lastUpdateCheckDate
    }

    func setAutomaticChecks(_ enabled: Bool) {
        if !enabled { controller?.updater.automaticallyDownloadsUpdates = false }
        controller?.updater.automaticallyChecksForUpdates = enabled
        refresh()
    }

    func setAutomaticDownloads(_ enabled: Bool) {
        controller?.updater.automaticallyDownloadsUpdates = automaticChecks && allowsDownloads && enabled
        refresh()
    }

    func setInterval(_ seconds: TimeInterval) {
        controller?.updater.updateCheckInterval = seconds
        refresh()
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        ActivityNotice.updates.post("Update available", body: "MAMP Media Setup \(item.displayVersionString) is available.",
                                    identifier: "update-\(item.versionString)")
    }

    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        ActivityNotice.updates.post("Update downloaded", body: "MAMP Media Setup \(item.displayVersionString) finished downloading.",
                                    identifier: "update-\(item.versionString)")
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        pendingRelaunch = nil
        let failure = error as NSError
        if failure.domain == SUSparkleErrorDomain,
           failure.code == Int(SUError.noUpdateError.rawValue) || failure.code == Int(SUError.installationCanceledError.rawValue) { return }
        if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled { return }
        ActivityNotice.updates.post("Update interrupted", body: "Open Settings and check for updates again.",
                                    identifier: "update-failure")
    }

    func checkForUpdates() {
        guard canCheck, !operationInProgress() else { return }
        controller?.checkForUpdates(nil)
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        postponeIfBusy(installHandler)
    }

    func postponeIfBusy(_ install: @escaping () -> Void) -> Bool {
        guard operationInProgress() else { return false }
        pendingRelaunch = install
        resumeWhenIdle()
        return true
    }

    private func resumeWhenIdle() {
        guard let install = pendingRelaunch else { return }
        // Observe the models directly so closing the window cannot lose the
        // completion of a backup, server validation or database rollback.
        let busy = withObservationTracking {
            operationInProgress()
        } onChange: { [weak self] in
            Task { @MainActor in self?.resumeWhenIdle() }
        }
        guard !busy else { return }
        pendingRelaunch = nil
        install()
    }
}

@MainActor
final class AppTerminationDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        PushRegistration.shared.resume()
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        PushRegistration.shared.registered(token)
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PushRegistration.shared.failed(error)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let request = notification.request
        guard ActivityNotice.shouldPresent(remote: request.trigger is UNPushNotificationTrigger,
                                           thread: request.content.threadIdentifier) else { return [] }
        return [.banner, .list, .sound]
    }

    var operationInProgress: () -> Bool = { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        operationInProgress() ? .terminateCancel : .terminateNow
    }
}
