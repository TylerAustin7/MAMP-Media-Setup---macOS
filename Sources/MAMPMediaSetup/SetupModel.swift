import AppKit
import Foundation
import Observation

enum Edition: String, CaseIterable, Identifiable, Sendable {
    case mamp, pro, both

    var id: Self { self }

    var title: String {
        switch self {
        case .mamp: "MAMP"
        case .pro: "MAMP PRO"
        case .both: "Both"
        }
    }

    var applicationPath: String {
        switch self {
        case .mamp: "/Applications/MAMP/MAMP.app"
        case .pro, .both: "/Applications/MAMP PRO.app"
        }
    }
}

enum Capability: String, CaseIterable, Identifiable, Hashable, Sendable {
    case gmp, imagick, ffmpeg, uploads

    var id: Self { self }

    var title: String {
        switch self {
        case .gmp: "GMP"
        case .imagick: "Imagick"
        case .ffmpeg: "FFmpeg and FFprobe"
        case .uploads: "2 GiB file uploads"
        }
    }

    var subtitle: String {
        switch self {
        case .gmp: "Reuse or build the module for the selected PHP version."
        case .imagick: "Enable the ImageMagick module bundled with MAMP."
        case .ffmpeg: "Install missing tools with Homebrew and expose them to PHP."
        case .uploads: "Set upload, POST, memory, and web server limits."
        }
    }

    var icon: String {
        switch self {
        case .gmp: "number"
        case .imagick: "photo.on.rectangle"
        case .ffmpeg: "film"
        case .uploads: "arrow.up.document"
        }
    }
}

@MainActor
@Observable
final class SetupModel {
    var edition: Edition = .both {
        didSet {
            guard edition != oldValue else { return }
            if let preferred = defaultsByEdition[edition] { version = preferred }
            resetTargetFeedback()
        }
    }
    var version = "" {
        didSet {
            if version != oldValue { resetTargetFeedback() }
        }
    }
    var selected = Set(Capability.allCases)
    private(set) var installedEditions: [Edition] = []
    private(set) var installationVersions: [Edition: String] = [:]
    private(set) var didScanInstallations = false
    private(set) var versions: [String] = []
    private(set) var defaultsByEdition: [Edition: String] = [:]

    func versionLabel(_ value: String) -> String {
        let matches = installedEditions.filter { defaultsByEdition[$0] == value }
        guard !matches.isEmpty else { return value }
        let name = matches.count == 2 ? "Both" : matches[0].title
        return "\(value) · \(name) default"
    }
    private(set) var output = ""
    private(set) var status = "Finding installed PHP versions…"
    private(set) var outcome: Outcome = .neutral
    private(set) var isBusy = false

    enum Outcome { case neutral, success, failure }

    private func resetTargetFeedback() {
        guard !isBusy, didScanInstallations, !installedEditions.isEmpty, !versions.isEmpty else { return }
        output = ""
        outcome = .neutral
        status = "Choose an edition and PHP version."
    }

    var phpPath: String { "/Applications/MAMP/bin/php/php\(version)/bin/php" }
    var editionChoices: [Edition] {
        installedEditions.count == 2 ? Edition.allCases : installedEditions
    }

    func discoverIfNeeded() async {
        guard !didScanInstallations else { return }
        await discover()
    }

    func discover() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let lines = try await capture(["list"])
            updateInstallations(from: lines)
        } catch {
            // A failed rescan must not leave the previous installation actionable.
            updateInstallations(from: "")
            didScanInstallations = false
            fail(error)
        }
    }

    func updateInstallations(from lines: String) {
        output = ""
        let previousDefault = edition == .both ? defaultsByEdition[.mamp] ?? defaultsByEdition[.pro]
            : defaultsByEdition[edition]
        let followedDefault = previousDefault != nil && previousDefault == version
        var choices: [Edition] = []
        var found: [String] = []
        var detected: [Edition: String] = [:]
        var defaults: [Edition: String] = [:]
        for line in lines.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            if fields.count == 3, fields[0] == "installation",
               let installation = Edition(rawValue: String(fields[1])), installation != .both {
                detected[installation] = String(fields[2])
                continue
            }
            guard fields.count == 2 else { continue }
            switch fields[0] {
            case "edition":
                if let choice = Edition(rawValue: String(fields[1])), choice != .both, !choices.contains(choice) {
                    choices.append(choice)
                }
            case "php":
                let value = String(fields[1])
                if value.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
                   !found.contains(value) {
                    found.append(value)
                }
            case "active": defaults[.mamp] = String(fields[1])
            case "pro-active": defaults[.pro] = String(fields[1])
            default: break
            }
        }
        installedEditions = choices
        installationVersions = detected
        didScanInstallations = true
        versions = found.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        defaultsByEdition = defaults.filter { choices.contains($0.key) && found.contains($0.value) }
        if !editionChoices.contains(edition), let fallback = editionChoices.first {
            edition = fallback
        }
        if followedDefault || !versions.contains(version) {
            let preferred = edition == .both ? defaultsByEdition[.mamp] ?? defaultsByEdition[.pro]
                : defaultsByEdition[edition]
            version = preferred ?? versions.first ?? ""
        }
        outcome = versions.isEmpty || choices.isEmpty ? .failure : .neutral
        if choices.isEmpty {
            status = "Install MAMP or MAMP PRO 7.0 or later."
        } else if versions.isEmpty {
            status = "Install a PHP version in MAMP or MAMP PRO."
        } else {
            status = "Choose an edition and PHP version."
        }
    }

    func inspect() async {
        await perform(["inspect", edition.rawValue, version], applying: false)
    }

    func apply() async {
        guard !selected.isEmpty else { return }
        let flags = Capability.allCases.filter(selected.contains).map(\.rawValue).joined(separator: ",")
        await perform(["apply", edition.rawValue, version, flags], applying: true)
    }

    func open(_ edition: Edition) {
        NSWorkspace.shared.open(URL(fileURLWithPath: edition.applicationPath))
    }

    func copy(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    private func perform(_ arguments: [String], applying: Bool) async {
        guard !isBusy, editionChoices.contains(edition), versions.contains(version) else { return }
        isBusy = true
        outcome = .neutral
        output = ""
        status = applying ? "Applying the selected settings…" : "Checking the selected installation…"
        defer { isBusy = false }

        do {
            let exitCode = try await SetupProcess.run(arguments) { [weak self] line in
                self?.output += line + "\n"
            }
            if exitCode == 0 {
                outcome = .success
                status = applying ? "Setup finished. Restart the selected MAMP servers." : "Configuration checked."
            } else {
                outcome = .failure
                status = "Setup needs attention. See the details below."
            }
        } catch {
            fail(error)
        }
    }

    private func capture(_ arguments: [String]) async throws -> String {
        var result = ""
        let code = try await SetupProcess.run(arguments) { result += $0 + "\n" }
        if code != 0 { throw SetupProcess.Failure.command(result) }
        return result
    }

    private func fail(_ error: Error) {
        outcome = .failure
        status = error.localizedDescription
    }
}

enum SetupProcess {
    nonisolated static var childEnvironment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        // Xcode can inject its preview dylib into the app. External tools cannot load that dylib.
        environment.removeValue(forKey: "DYLD_INSERT_LIBRARIES")
        return environment
    }

    enum Failure: LocalizedError {
        case missingResources
        case command(String)

        var errorDescription: String? {
            switch self {
            case .missingResources: "The app bundle is missing its setup files."
            case let .command(message): message
            }
        }
    }

    static func run(
        _ arguments: [String],
        output: @MainActor @escaping (String) -> Void
    ) async throws -> Int32 {
        try await runScript("setup", arguments, output: output)
    }

    static func runScript(
        _ name: String,
        _ arguments: [String],
        input: String? = nil,
        transferDecision: URL? = nil,
        output: @MainActor @escaping (String) -> Void
    ) async throws -> Int32 {
        #if SWIFT_PACKAGE
        let resourceBundle = Bundle.main.url(
            forResource: "MAMPMediaSetup_MAMPMediaSetup",
            withExtension: "bundle"
        ).flatMap(Bundle.init(url:)) ?? .module
        #else
        let resourceBundle = Bundle.main
        #endif
        guard let script = resourceBundle.url(forResource: name, withExtension: "sh", subdirectory: "Resources") else {
            throw Failure.missingResources
        }

        return try await Task.detached(priority: .userInitiated) {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [script.path] + arguments
            var environment = childEnvironment
            environment["MMS_TRANSFER_DECISION"] = transferDecision?.path
            process.environment = environment
            process.standardOutput = pipe
            process.standardError = pipe
            let inputPipe = input == nil ? nil : Pipe()
            if let inputPipe {
                process.standardInput = inputPipe
            } else {
                process.standardInput = FileHandle.nullDevice
            }

            try process.run()
            if let input, let inputPipe {
                try inputPipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
                try inputPipe.fileHandleForWriting.close()
            }
            for try await line in pipe.fileHandleForReading.bytes.lines {
                await output(line)
            }
            process.waitUntilExit()
            return process.terminationStatus
        }.value
    }
}
