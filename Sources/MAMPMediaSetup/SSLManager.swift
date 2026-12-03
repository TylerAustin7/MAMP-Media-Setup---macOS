import AppKit
import Observation
import SafariServices
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class SSLManagerModel {
    struct Result: Sendable {
        let message: String
        var certificate: SSLCertificate?
        var backup: URL?
        var site: URL?
    }

    let service = SSLService()
    private(set) var working = false
    private(set) var errorMessage: String?
    private(set) var result: Result?
    private(set) var proSites: [String]?

    func createCertificate(_ host: String, system: Bool) async {
        await perform { [service] in
            let certificate = try system ? SystemTLS.install(hostname: host) : service.createCertificate(for: host)
            return Result(message: system ? "Installed a local certificate identity for this Mac." : "Created a self-signed development certificate.",
                          certificate: certificate)
        }
    }

    func enable(_ server: SSLWebServer, host: String, port: Int, system: Bool) async {
        await perform { [service] in
            let (applied, notice) = try service.enableAndVerify(server, host: host, port: port, system: system)
            return Result(message: notice ?? "\(server.rawValue) reloaded and the HTTPS certificate was verified.",
                          certificate: applied.certificate, backup: applied.backup, site: applied.site)
        }
    }

    func restart(_ server: SSLWebServer) async {
        await perform { [service] in
            try service.restartHTTPS(server)
            return Result(message: "\(server.rawValue) reloaded and HTTPS was verified.",
                          site: try service.managedSite(server)?.url)
        }
    }

    func remove(_ server: SSLWebServer) async {
        await perform { [service] in
            let (removed, notice) = try service.removeAndReload(server)
            return Result(message: notice ?? "Managed HTTPS was removed from \(server.rawValue).", backup: removed.backup)
        }
    }

    func createProSite(_ host: String, documentRoot: URL, server: SSLWebServer) async {
        await perform {
            try MAMPProSSL.createSite(hostname: host, documentRoot: documentRoot)
            if MAMPProSSL.canRestartWebServer {
                do {
                    try MAMPProSSL.restartWebServer(server)
                    return Result(message: "MAMP PRO created the HTTPS site and reported \(server.rawValue) as running.")
                } catch {
                    return Result(message: "MAMP PRO created the HTTPS site. \(error.localizedDescription)")
                }
            }
            return Result(message: "MAMP PRO created the HTTPS site. Start or restart its servers in the MAMP PRO window.")
        }
    }

    func restartPro(_ server: SSLWebServer) async {
        await perform {
            try MAMPProSSL.restartWebServer(server)
            return Result(message: "MAMP PRO reported \(server.rawValue) as running.")
        }
    }

    func loadProSites() async {
        guard !working else { return }
        working = true
        errorMessage = nil
        defer { working = false }
        do {
            proSites = try await Task.detached(priority: .userInitiated) { try MAMPProSSL.siteNames() }.value
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func resetFeedback() {
        errorMessage = nil
        result = nil
    }

    private func perform(_ action: @escaping @Sendable () throws -> Result) async {
        guard !working else { return }
        resetFeedback()
        working = true
        defer { working = false }
        do {
            result = try await Task.detached(priority: .userInitiated, operation: action).value
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct SSLManagerSheet: View {
    private enum Mode: String, CaseIterable, Identifiable {
        case mamp = "MAMP"
        case pro = "MAMP PRO"
        case certificate = "Certificate Only"
        var id: Self { self }
    }

    private enum ProAction: String, CaseIterable, Identifiable {
        case newSite = "New HTTPS Site"
        case certificate = "Existing Site Certificate"
        var id: Self { self }
    }

    @Environment(\.dismiss) private var dismiss
    let manager: SSLManagerModel
    let installed: [Edition]

    @State private var mode = Mode.certificate
    @State private var proAction = ProAction.newSite
    @State private var server = SSLWebServer.apache
    @State private var host = "localhost"
    @State private var port = "8443"
    @State private var documentRoot: URL?
    @State private var chooseFolder = false
    @State private var confirmRemoval = false
    @State private var managedHTTPS = false
    @State private var restartAvailable = false
    @State private var systemTrust = true
    @State private var browserError: String?

    private var modes: [Mode] {
        installed.compactMap { edition in
            switch edition {
            case .mamp: .mamp
            case .pro: .pro
            case .both: nil
            }
        } + [.certificate]
    }

    private var validHostname: String? { try? SSLService.hostname(host) }
    private var validPort: Int? {
        guard let number = Int(port), (1024...65535).contains(number) else { return nil }
        return number
    }
    private var primaryTitle: String {
        switch mode {
        case .mamp: "Install and Verify HTTPS"
        case .pro: proAction == .newSite ? "Create HTTPS Site" : "Create Certificate"
        case .certificate: "Create Certificate"
        }
    }
    private var canSubmit: Bool {
        guard let validHostname else { return false }
        switch mode {
        case .mamp: return validPort != nil && (!systemTrust || (try? SystemTLS.localHostname(validHostname)) != nil)
        case .pro:
            return validHostname != "localhost" && (proAction == .newSite
                ? documentRoot != nil
                : !systemTrust || (try? SystemTLS.localHostname(validHostname)) != nil)
        case .certificate: return !systemTrust || (try? SystemTLS.localHostname(validHostname)) != nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Label("SSL Manager", systemImage: "lock.shield")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Picker("Target", selection: $mode) {
                ForEach(modes) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Form {
                if mode == .mamp {
                    Picker("Web Server", selection: $server) {
                        ForEach(SSLWebServer.allCases) { Text($0.rawValue).tag($0) }
                    }
                    TextField("HTTPS Port", text: $port)
                    Toggle("Trust for all Mac users", isOn: $systemTrust)
                    LabeledContent("Configuration", value: managedHTTPS ? "Managed HTTPS enabled" : "No managed HTTPS")
                }
                if mode == .pro {
                    Picker("Action", selection: $proAction) {
                        ForEach(ProAction.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if MAMPProSSL.canRestartWebServer {
                        Picker("Web Server to Restart", selection: $server) {
                            ForEach(SSLWebServer.allCases) { Text($0.rawValue).tag($0) }
                        }
                    }
                }
                if mode == .certificate || (mode == .pro && proAction == .certificate) {
                    Toggle("Trust for all Mac users", isOn: $systemTrust)
                }
                TextField("Host Name", text: $host, prompt: Text("mysite.test"))
                    .autocorrectionDisabled()
            }
            .formStyle(.columns)
            .disabled(manager.working)
            if mode == .pro {
                proFields.disabled(manager.working)
            }
            Text(details)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            feedback
            if let browserError {
                Text(browserError).foregroundStyle(.secondary).font(.caption)
            }
            HStack {
                Menu("Browser Extensions") {
                    Button("Open Safari Extension Settings", action: openSafariExtension)
                    Button("Show Edge Extension Folder", action: showEdgeExtension)
                }
                if mode == .mamp && restartAvailable {
                    Button("Restart and Verify HTTPS") {
                        let target = server
                        Task { await manager.restart(target) }
                    }
                } else if mode == .pro && MAMPProSSL.canRestartWebServer {
                    Button("Restart Web Server") {
                        let target = server
                        Task { await manager.restartPro(target) }
                    }
                }
                Spacer()
            }
            .disabled(manager.working)
            Divider()
            HStack {
                if mode == .mamp, managedHTTPS {
                    Button("Remove Managed HTTPS…") { confirmRemoval = true }
                }
                if mode != .certificate {
                    Button(mode == .mamp ? "Open MAMP" : "Open MAMP PRO") { openMAMP() }
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(primaryTitle, action: submit)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit || manager.working)
            }
            .disabled(manager.working)
        }
        .padding(24)
        .frame(width: 640)
        .interactiveDismissDisabled(manager.working)
        .onAppear { mode = modes.first ?? .certificate; refreshStandard(prefill: true) }
        .onChange(of: server) { _, _ in manager.resetFeedback(); refreshStandard(prefill: true) }
        .onChange(of: proAction) { _, _ in manager.resetFeedback() }
        .onChange(of: mode) { _, newMode in
            if newMode == .pro && host == "localhost" { host = "" }
            if newMode != .pro && host.isEmpty { host = "localhost" }
            manager.resetFeedback()
            if newMode == .mamp { refreshStandard(prefill: true) }
        }
        .fileImporter(isPresented: $chooseFolder, allowedContentTypes: [.folder]) { result in
            if case let .success(url) = result { documentRoot = url }
        }
        .confirmationDialog("Remove HTTPS configured by SSL Manager?", isPresented: $confirmRemoval,
                            titleVisibility: .visible) {
            Button("Remove Managed HTTPS", role: .destructive) {
                let selected = server
                Task { await manager.remove(selected); refreshStandard() }
            }
        } message: {
            Text("The app validates the change and saves a backup of the current web server configuration.")
        }
    }

    @ViewBuilder private var proFields: some View {
        if proAction == .newSite {
            HStack(spacing: 10) {
                Text("Document Root")
                Text(documentRoot?.lastPathComponent ?? "Choose a folder")
                    .foregroundStyle(.secondary)
                    .help(documentRoot?.path ?? "Select the site’s existing document root.")
                Button("Choose…") { chooseFolder = true }
                    .accessibilityLabel("Choose Document Root")
            }
        } else {
            HStack(spacing: 10) {
                Text("MAMP PRO Sites")
                if let sites = manager.proSites, !sites.isEmpty {
                    Menu("Choose Existing Site…") {
                        ForEach(sites.filter { $0.caseInsensitiveCompare("localhost") != .orderedSame }, id: \.self) { name in
                            Button(name) { host = name }
                        }
                        Divider()
                        Button("Refresh Site List") { Task { await manager.loadProSites() } }
                    }
                } else {
                    Button("Load Site Names") { Task { await manager.loadProSites() } }
                }
            }
        }
    }

    @ViewBuilder private var feedback: some View {
        if manager.working {
            ProgressView("Working…")
        }
        if let error = manager.errorMessage {
            ScrollView {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 95)
        }
        if let result = manager.result {
            VStack(alignment: .leading, spacing: 8) {
                Label(result.message, systemImage: "checkmark.circle")
                HStack(spacing: 14) {
                    if let site = result.site {
                        Button("Copy HTTPS URL") { copy(site.absoluteString) }
                        Button("Open HTTPS") { NSWorkspace.shared.open(site) }
                    }
                    if let certificate = result.certificate {
                        Button("Show Certificate Files") {
                            NSWorkspace.shared.activateFileViewerSelecting([certificate.certificate, certificate.privateKey])
                        }
                    }
                    if let backup = result.backup {
                        Button("Show Config Backup") { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
                    }
                }
                .buttonStyle(.link)
            }
        }
    }

    private var details: String {
        switch mode {
        case .mamp:
            systemTrust
                ? "Installs local TLS in System Keychain after macOS administrator approval. Use localhost or a local .localhost, .test, or .local name. The web server reloads and the app verifies HTTPS."
                : "Adds a loopback HTTPS listener and verifies the generated self-signed certificate after reloading MAMP. macOS trust is configured through the all-users option."
        case .pro:
            proAction == .newSite
                ? "MAMP PRO creates the site and its certificate using its own HTTPS settings. Open MAMP PRO first and approve macOS Automation if prompted."
                : "Install a system-trusted identity or create a self-signed certificate. Select those files under MAMP PRO Sites → SSL to attach them to an existing site."
        case .certificate:
            systemTrust
                ? "Installs a machine-wide trust entry after administrator approval and generates the certificate and server key in system storage."
                : "Generates a self-signed certificate and private key for local development."
        }
    }

    private func submit() {
        guard canSubmit, let name = validHostname else { return }
        switch mode {
        case .mamp:
            guard let port = validPort else { return }
            let selected = server
            let trust = systemTrust
            Task { await manager.enable(selected, host: name, port: port, system: trust); refreshStandard() }
        case .certificate:
            Task { await manager.createCertificate(name, system: systemTrust) }
        case .pro:
            if proAction == .newSite, let documentRoot {
                Task { await manager.createProSite(name, documentRoot: documentRoot, server: server) }
            } else if proAction == .certificate {
                Task { await manager.createCertificate(name, system: systemTrust) }
            }
        }
    }

    private func refreshStandard(prefill: Bool = false) {
        guard mode == .mamp else { return }
        managedHTTPS = manager.service.hasManagedHTTPS(on: server)
        let site = try? manager.service.managedSite(server)
        restartAvailable = site != nil
        if prefill, let site {
            host = site.host
            port = String(site.port)
        }
    }

    private func openSafariExtension() {
        browserError = nil
        SFSafariApplication.showPreferencesForExtension(withIdentifier: "dev.tyleraustin.mamp-media-setup.local-https") { error in
            guard let error else { return }
            let text = error.localizedDescription
            Task { @MainActor in browserError = "Open Safari Settings → Extensions to enable MAMP Local HTTPS. \(text)" }
        }
    }

    private func showEdgeExtension() {
        browserError = nil
        let bundle = Bundle.main
        guard let url = bundle.url(forResource: "BrowserExtension", withExtension: nil, subdirectory: "Resources") else {
            browserError = "The Edge extension folder is missing from this app build."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        browserError = "In Edge, open edge://extensions, enable Developer mode, and choose Load unpacked."
    }

    private func openMAMP() {
        let edition: Edition = mode == .mamp ? .mamp : .pro
        NSWorkspace.shared.open(URL(fileURLWithPath: edition.applicationPath))
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
