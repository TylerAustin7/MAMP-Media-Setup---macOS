import AppKit
import CryptoKit
import Foundation
import Observation

private struct HomebrewRelease: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
        let name: String
        let size: Int64
        let digest: String?
        let browserDownloadURL: URL

        private enum CodingKeys: String, CodingKey {
            case name, size, digest
            case browserDownloadURL = "browser_download_url"
        }
    }

    let version: String
    let assets: [Asset]

    private enum CodingKeys: String, CodingKey {
        case version = "tag_name"
        case assets
    }

    var installer: Asset? {
        assets.first {
            $0.name == "Homebrew.pkg" && $0.size > 0
                && $0.browserDownloadURL.absoluteString == "https://github.com/Homebrew/brew/releases/download/\(version)/Homebrew.pkg"
                && $0.digest?.wholeMatch(of: #/^sha256:[a-f0-9]{64}$/#) != nil
        }
    }
}

private enum HomebrewError: LocalizedError {
    case release, installer, integrity, signature, notarization, open

    var errorDescription: String? {
        switch self {
        case .release: "GitHub didn’t return a valid Homebrew release."
        case .installer: "The official installer could not be downloaded."
        case .integrity: "The installer’s size or SHA-256 digest did not match the GitHub release."
        case .signature: "The installer did not pass the Homebrew Developer ID signature check."
        case .notarization: "macOS could not confirm Apple notarization for this installer."
        case .open: "macOS could not open Installer."
        }
    }
}

@MainActor
@Observable
final class HomebrewModel {
    enum Phase: Equatable {
        case idle, checking, downloading, verifying, ready, opening, handedOff, failed(String)

        var working: Bool {
            self == .checking || self == .downloading || self == .verifying || self == .opening
        }
    }

    static let installationGuide = URL(string: "https://docs.brew.sh/Installation")!
    private(set) var installedVersion: String?
    private(set) var didScan = false
    private(set) var phase = Phase.idle
    private(set) var receivedBytes: Int64 = 0
    private var release: HomebrewRelease?
    @ObservationIgnored private var download: Task<Void, Never>?
    @ObservationIgnored private var package: URL?

    var latestVersion: String? { release?.version }
    var installerBytes: Int64? { release?.installer?.size }
    var canDownload: Bool { release?.installer != nil && !phase.working }
    var canOpenInstaller: Bool { package != nil && !phase.working }
    var updateAvailable: Bool {
        guard let installedVersion, let latestVersion else { return false }
        return installedVersion.compare(latestVersion, options: .numeric) == .orderedAscending
    }

    func detectInstallation() async {
        installedVersion = await Task.detached(priority: .utility) {
            let paths = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
            for path in paths where FileManager.default.isExecutableFile(atPath: path) {
                guard let result = try? Self.command(path, arguments: ["--version"]),
                      let line = result.split(whereSeparator: \.isNewline).first,
                      line.hasPrefix("Homebrew "),
                      let version = line.dropFirst("Homebrew ".count).split(separator: " ").first,
                      version.wholeMatch(of: #/^[0-9]+\.[0-9]+\.[0-9]+$/#) != nil else { continue }
                return String(version)
            }
            return nil
        }.value
        didScan = true
    }

    func check() async {
        guard !phase.working else { return }
        discardPackage()
        phase = .checking
        release = nil
        await detectInstallation()
        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/Homebrew/brew/releases/latest")!)
            request.timeoutInterval = 30
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url?.host == "api.github.com" else { throw HomebrewError.release }
            let latest = try JSONDecoder().decode(HomebrewRelease.self, from: data)
            guard latest.version.wholeMatch(of: #/^[0-9]+\.[0-9]+\.[0-9]+$/#) != nil else {
                throw HomebrewError.release
            }
            release = latest
            if latest.installer == nil {
                phase = .failed("GitHub hasn’t published a verifiable Homebrew installer for this release.")
            } else {
                phase = .idle
            }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func downloadInstaller() {
        guard canDownload, let asset = release?.installer else { return }
        discardPackage()
        receivedBytes = 0
        phase = .downloading
        download = Task { [self] in
            defer { download = nil }
            do {
                let progress = InstallerDownloadProgress(maximumBytes: asset.size) { [weak owner = self] bytes in
                    Task { @MainActor in owner?.updateProgress(bytes) }
                }
                let (temporary, response) = try await URLSession.shared.download(from: asset.browserDownloadURL, delegate: progress)
                defer { try? FileManager.default.removeItem(at: temporary) }
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    throw HomebrewError.installer
                }

                let folder = FileManager.default.temporaryDirectory
                    .appendingPathComponent("MAMPMediaSetup-Homebrew-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                let destination = folder.appendingPathComponent(asset.name)
                var keepPackage = false
                defer { if !keepPackage { try? FileManager.default.removeItem(at: folder) } }
                try FileManager.default.moveItem(at: temporary, to: destination)
                phase = .verifying
                try await Task.detached(priority: .utility) {
                    try Self.verify(destination, asset: asset)
                }.value
                package = destination
                keepPackage = true
                phase = .ready
            } catch {
                phase = Task.isCancelled ? .idle : .failed(error.localizedDescription)
            }
        }
    }

    func cancelDownload() {
        guard phase == .downloading else { return }
        download?.cancel()
    }

    func openInstaller() async {
        guard canOpenInstaller, let package, let asset = release?.installer else { return }
        phase = .verifying
        do {
            try await Task.detached(priority: .utility) {
                try Self.verify(package, asset: asset)
            }.value
        } catch {
            removePackage()
            phase = .failed(error.localizedDescription)
            return
        }

        phase = .opening
        let installer = URL(fileURLWithPath: "/System/Library/CoreServices/Installer.app", isDirectory: true)
        do {
            _ = try await NSWorkspace.shared.open([package], withApplicationAt: installer,
                                                  configuration: NSWorkspace.OpenConfiguration())
            self.package = nil
            phase = .handedOff
        } catch {
            phase = .failed("\(HomebrewError.open.localizedDescription) \(error.localizedDescription)")
        }
    }

    func discardPackage() {
        guard canOpenInstaller else { return }
        removePackage()
        phase = .idle
    }

    private func removePackage() {
        guard let package else { return }
        try? FileManager.default.removeItem(at: package.deletingLastPathComponent())
        self.package = nil
    }

    private func updateProgress(_ bytes: Int64) {
        guard phase == .downloading else { return }
        receivedBytes = max(receivedBytes, bytes)
    }

    private nonisolated static func verify(_ url: URL, asset: HomebrewRelease.Asset) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard try file.seekToEnd() == UInt64(asset.size) else { throw HomebrewError.integrity }
        try file.seek(toOffset: 0)
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 1_048_576), !chunk.isEmpty {
            hash.update(data: chunk)
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard asset.digest == "sha256:\(digest)" else { throw HomebrewError.integrity }

        let signature = try command("/usr/sbin/pkgutil", arguments: ["--check-signature", url.path])
        let signer = signature.split(whereSeparator: \.isNewline).first {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("1. ")
        }
        guard signature.contains("Status: signed by a developer certificate issued by Apple for distribution"),
              signer?.trimmingCharacters(in: .whitespaces)
                .wholeMatch(of: #/^1\. Developer ID Installer: .+ \(927JGANW46\)$/#) != nil else {
            throw HomebrewError.signature
        }

        if !signature.contains("Notarization: trusted by the Apple notary service") {
            let assessment = try? command("/usr/sbin/spctl", arguments: ["--assess", "--type", "install", "--verbose=2", url.path])
            guard assessment?.split(whereSeparator: \.isNewline).contains("source=Notarized Developer ID") == true,
                  assessment?.contains("override=") == false else {
                throw HomebrewError.notarization
            }
        }
    }

    private nonisolated static func command(_ executable: String, arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var environment = SetupProcess.childEnvironment
        environment["LC_ALL"] = "C"
        environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw HomebrewError.signature }
        return String(decoding: data, as: UTF8.self)
    }
}

private final class InstallerDownloadProgress: NSObject, URLSessionDownloadDelegate, Sendable {
    let maximumBytes: Int64
    let update: @Sendable (Int64) -> Void

    init(maximumBytes: Int64, update: @escaping @Sendable (Int64) -> Void) {
        self.maximumBytes = maximumBytes
        self.update = update
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > maximumBytes {
            downloadTask.cancel()
        } else {
            update(totalBytesWritten)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let trustedHosts = ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
        guard let url = request.url, url.scheme == "https", let host = url.host,
              trustedHosts.contains(host) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
