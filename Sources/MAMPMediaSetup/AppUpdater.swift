import AppKit
import Sparkle
import SwiftUI

@MainActor
final class AppUpdater: ObservableObject {
    @Published private(set) var canCheck = false
    private var controller: SPUStandardUpdaterController?
    private var availability: NSKeyValueObservation?

    func start() {
        guard controller == nil, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        let controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
        )
        self.controller = controller
        availability = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let available = updater.canCheckForUpdates
            Task { @MainActor in self?.canCheck = available }
        }
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}

@MainActor
final class AppTerminationDelegate: NSObject, NSApplicationDelegate {
    var operationInProgress: () -> Bool = { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        operationInProgress() ? .terminateCancel : .terminateNow
    }
}
