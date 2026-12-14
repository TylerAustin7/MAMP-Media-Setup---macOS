import AppKit
import Darwin
import Foundation
import Network
import os
import Security

struct ManagedTLSSite: Sendable {
    let host: String
    let port: Int
    let certificate: SSLCertificate

    var url: URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = port
        return components.url
    }
}

enum MAMPWebTLS {
    private static func activePID(_ server: SSLWebServer, root: String) throws -> Int32? {
        let file = "\(root)/Library/logs/\(server == .apache ? "httpd" : "nginx").pid"
        guard FileManager.default.fileExists(atPath: file) else { return nil }
        let raw = try String(contentsOfFile: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pid = Int32(raw), pid > 1 else {
            throw SSLService.Failure("The MAMP \(server.rawValue) process ID is invalid.")
        }
        if kill(pid, 0) != 0 {
            if errno == ESRCH { return nil }
            throw SSLService.Failure("This account cannot reload the running \(server.rawValue) process. Open MAMP from the account that started it.")
        }
        let binary = URL(fileURLWithPath: "\(root)/Library/\(server == .apache ? "bin/httpd" : "sbin/nginx")")
            .resolvingSymlinksInPath().path
        var executable = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &executable, UInt32(executable.count)) > 0,
              String(cString: executable) == binary else {
            throw SSLService.Failure("The running process could not be matched to MAMP \(server.rawValue).")
        }
        let command = try TLSProcess.run("/bin/ps", ["-ww", "-p", String(pid), "-o", "command="])
        let expected: Set<String> = server == .apache ? [
            "\(binary) -k start", "\(binary) -k graceful",
            "\(binary) -f \(root)/\(server.configurationPath) -k start"
        ] : [
            "nginx: master process \(binary)",
            "nginx: master process \(binary) -c \(root)/\(server.configurationPath)"
        ]
        guard expected.contains(command) else {
            throw SSLService.Failure("The running \(server.rawValue) process does not use the standard MAMP configuration.")
        }
        return pid
    }

    static func checkTarget(_ server: SSLWebServer, root: String) throws -> Bool {
        if try activePID(server, root: root) != nil { return true }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "de.appsolute.mamppro").isEmpty else {
            throw SSLService.Failure("MAMP PRO is open. Close it before starting the standard MAMP web server.")
        }
        return false
    }

    @discardableResult
    static func reload(_ server: SSLWebServer, root: String, startIfStopped: Bool = true) throws -> Bool {
        if let pid = try activePID(server, root: root) {
            let signal = server == .apache ? SIGUSR1 : SIGHUP
            guard kill(pid, signal) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return true
        }
        guard startIfStopped else { return false }
        _ = try checkTarget(server, root: root)
        let script = "\(root)/bin/\(server == .apache ? "startApache" : "startNginx").sh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script]
        process.environment = SetupProcess.childEnvironment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw SSLService.Failure("MAMP could not start \(server.rawValue). Inspect the MAMP web server log.")
        }
        return true
    }

    static func verifyListenerClosed(_ port: Int, attempts: Int = 8) throws {
        guard let value = UInt16(exactly: port), let endpoint = NWEndpoint.Port(rawValue: value) else {
            throw SSLService.Failure("The managed HTTPS port is invalid.")
        }
        for _ in 0..<attempts {
            if connectionRefused("127.0.0.1", port: endpoint), connectionRefused("::1", port: endpoint) { return }
            Thread.sleep(forTimeInterval: 0.35)
        }
        throw SSLService.Failure("The HTTPS listener on port \(port) remained open after reloading. Check the MAMP web server log.")
    }

    private static func connectionRefused(_ host: NWEndpoint.Host, port: NWEndpoint.Port) -> Bool {
        let queue = DispatchQueue(label: "dev.tyleraustin.mamp-media-setup.listener")
        let connection = NWConnection(host: host, port: port, using: .tcp)
        let outcome = OSAllocatedUnfairLock(initialState: false)
        let finished = DispatchSemaphore(value: 0)
        connection.stateUpdateHandler = { state in
            switch state {
            case .waiting(let error), .failed(let error):
                if case .posix(.ECONNREFUSED) = error { outcome.withLock { $0 = true } }
                finished.signal()
            case .ready, .cancelled:
                finished.signal()
            default:
                break
            }
        }
        connection.start(queue: queue)
        _ = finished.wait(timeout: .now() + 1)
        connection.cancel()
        return outcome.withLock { $0 }
    }

    static func verify(_ site: ManagedTLSSite, attempts: Int = 8) throws {
        let pem = try String(contentsOf: site.certificate.certificate, encoding: .utf8)
        let body = pem.components(separatedBy: .newlines).filter { !$0.hasPrefix("-----") }.joined()
        guard let der = Data(base64Encoded: body),
              let expected = SecCertificateCreateWithData(nil, der as CFData),
              let value = UInt16(exactly: site.port), let port = NWEndpoint.Port(rawValue: value) else {
            throw SSLService.Failure("Could not read the configured HTTPS certificate or port.")
        }
        let usesSystemTrust = SystemTLS.identifier(for: site.certificate) != nil
        for _ in 0..<attempts {
            if probe(host: site.host, port: port, certificate: expected, system: usesSystemTrust) { return }
            Thread.sleep(forTimeInterval: 0.35)
        }
        throw SSLService.Failure("HTTPS did not present the expected valid certificate at \(site.url?.absoluteString ?? site.host). Check the selected port and MAMP’s web server log.")
    }

    private static func probe(host: String, port: NWEndpoint.Port, certificate: SecCertificate, system: Bool) -> Bool {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let queue = DispatchQueue(label: "dev.tyleraustin.mamp-media-setup.tls")
        let expected = SecCertificateCopyData(certificate) as Data
        sec_protocol_options_set_tls_server_name(options, host)
        sec_protocol_options_set_verify_block(options, { _, nativeTrust, complete in
            let trust = sec_trust_copy_ref(nativeTrust).takeRetainedValue()
            SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString))
            if !system {
                SecTrustSetAnchorCertificates(trust, [certificate] as CFArray)
                SecTrustSetAnchorCertificatesOnly(trust, true)
            }
            let valid = SecTrustEvaluateWithError(trust, nil)
            let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate]
            let peer = chain?.first.map { SecCertificateCopyData($0) as Data }
            complete(valid && peer == expected)
        }, queue)
        let connection = NWConnection(host: "127.0.0.1", port: port, using: NWParameters(tls: tls))
        let outcome = OSAllocatedUnfairLock(initialState: false)
        let finished = DispatchSemaphore(value: 0)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                outcome.withLock { $0 = true }
                finished.signal()
            case .failed, .cancelled, .waiting:
                finished.signal()
            default:
                break
            }
        }
        connection.start(queue: queue)
        _ = finished.wait(timeout: .now() + 2)
        connection.cancel()
        return outcome.withLock { $0 }
    }
}

extension SSLService {
    func enableAndVerify(_ server: SSLWebServer, host: String, port: Int, system: Bool) throws -> (SSLConfigurationChange, String?) {
        let wasRunning = try MAMPWebTLS.checkTarget(server, root: mampRoot.path)
        let previous = try managedSite(server)
        let identity = try system ? SystemTLS.install(hostname: host) : nil
        let installed: SSLConfigurationChange
        do {
            installed = try configure(server, hostname: host, port: port, using: identity)
        } catch {
            throw cleanUpFailedIdentity(identity, reason: error)
        }
        do {
            try restartHTTPS(server)
        } catch {
            do {
                try rollBack(server, change: installed)
                try MAMPWebTLS.reload(server, root: mampRoot.path, startIfStopped: wasRunning)
            } catch let recovery {
                throw Failure("\(error.localizedDescription) The configuration backup is at \(installed.backup.path). \(recovery.localizedDescription)")
            }
            if identity == nil, let local = installed.certificate {
                try? FileManager.default.removeItem(at: local.folder)
            }
            throw cleanUpFailedIdentity(identity, reason: Failure("\(error.localizedDescription) The previous configuration was recovered."))
        }
        if let previous, let id = SystemTLS.identifier(for: previous.certificate) {
            do { try SystemTLS.remove(id: id) }
            catch { return (installed, "HTTPS is verified. The previous trust entry remains in System Keychain as MAMP Local TLS \(id.uuidString).") }
        }
        return (installed, nil)
    }

    func restartHTTPS(_ server: SSLWebServer) throws {
        guard let site = try managedSite(server) else {
            throw Failure("Install HTTPS with SSL Manager before using Restart and Verify.")
        }
        try MAMPWebTLS.reload(server, root: mampRoot.path)
        try MAMPWebTLS.verify(site)
    }

    func removeAndReload(_ server: SSLWebServer) throws -> (SSLConfigurationChange, String?) {
        let site = try managedSite(server)
        let change = try remove(server)
        do {
            let reloaded = try MAMPWebTLS.reload(server, root: mampRoot.path, startIfStopped: false)
            if reloaded, let site { try MAMPWebTLS.verifyListenerClosed(site.port) }
        } catch {
            do {
                try rollBack(server, change: change)
                try MAMPWebTLS.reload(server, root: mampRoot.path, startIfStopped: false)
            } catch let recovery {
                throw Failure("\(error.localizedDescription) The configuration backup is at \(change.backup.path). \(recovery.localizedDescription)")
            }
            throw Failure("\(error.localizedDescription) The previous configuration was restored and a reload was requested.")
        }
        if let site, let id = SystemTLS.identifier(for: site.certificate) {
            do { try SystemTLS.remove(id: id) }
            catch { return (change, "HTTPS was removed. The trust entry remains in System Keychain as MAMP Local TLS \(id.uuidString).") }
        }
        return (change, nil)
    }

    private func cleanUpFailedIdentity(_ certificate: SSLCertificate?, reason: Error) -> Error {
        guard let certificate, let id = SystemTLS.identifier(for: certificate) else { return reason }
        do {
            try SystemTLS.remove(id: id)
            return reason
        } catch {
            return Failure("\(reason.localizedDescription) The new trust entry remains in System Keychain as MAMP Local TLS \(id.uuidString).")
        }
    }
}
