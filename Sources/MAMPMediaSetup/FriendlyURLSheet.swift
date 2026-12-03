import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class FriendlyURLModel {
    private(set) var working = false
    private(set) var errorMessage: String?
    private(set) var result: FriendlyURLChange?
    private(set) var serverMessage: String?
    private let service = FriendlyURLService()

    func apply(site: URL, edition: Edition) async {
        guard !working else { return }
        reset()
        working = true
        defer { working = false }
        do {
            let service = service
            let (change, message) = try await Task.detached(priority: .userInitiated) {
                let scoped = site.startAccessingSecurityScopedResource()
                defer { if scoped { site.stopAccessingSecurityScopedResource() } }
                let change = try service.apply(site: site, edition: edition)
                if edition == .pro {
                    return (change, "Restart Apache in MAMP PRO to regenerate its HTTP and HTTPS configurations.")
                }
                do {
                    let root = service.mampRoot.path
                    if try MAMPWebTLS.checkTarget(.apache, root: root) {
                        try MAMPWebTLS.reload(.apache, root: root, startIfStopped: false)
                        return (change, "Apache configuration validated and reload requested.")
                    }
                    return (change, "Apache configuration validated. Start Apache in MAMP.")
                } catch {
                    return (change, "Apache configuration saved. Reload Apache from MAMP. \(error.localizedDescription)")
                }
            }.value
            result = change
            serverMessage = message
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reset() {
        errorMessage = nil
        result = nil
        serverMessage = nil
    }
}

struct FriendlyURLSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: FriendlyURLModel
    let editions: [Edition]
    @State private var edition = Edition.mamp
    @State private var site: URL?
    @State private var website = ""
    @State private var chooseFolder = false
    @State private var pickerError: String?

    private var seoOptions: URL? {
        guard var url = URLComponents(string: website.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        if !url.path.hasSuffix("/") { url.path += "/" }
        url.path += "admin.php"
        url.percentEncodedQuery = "options/groups/seo/"
        return url.url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("XenForo Friendly URLs", systemImage: "link")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 11) {
                Picker("Apache Installation", selection: $edition) {
                    ForEach(editions) { Text($0.title).tag($0) }
                }
                HStack {
                    Button("Choose XenForo Folder…") { chooseFolder = true }
                    Text(site?.path ?? "Select the folder containing XenForo’s index.php.")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                TextField("Site URL (optional)", text: $website, prompt: Text("http://localhost:8888/forums/"))
                    .autocorrectionDisabled()
            }
            .disabled(model.working)
            if let message = pickerError ?? model.errorMessage {
                Text(message).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } else if let result = model.result {
                VStack(alignment: .leading, spacing: 6) {
                    Label(result.action, systemImage: "checkmark.circle")
                    if let message = model.serverMessage { Text(message).foregroundStyle(.secondary) }
                    HStack {
                        Button("Show .htaccess") { NSWorkspace.shared.activateFileViewerSelecting([result.htaccess]) }
                        if let backup = result.backup {
                            Button("Show Backups") { NSWorkspace.shared.open(backup) }
                        }
                    }
                    .buttonStyle(.link)
                }
            }
            Text("In XenForo Admin CP, open Setup → Options → Search engine optimization (SEO) and enable Use full friendly URLs after confirming that Apache can serve a friendly URL.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                if model.working { ProgressView().controlSize(.small) }
                Link("XenForo Apache and Nginx Guide",
                     destination: URL(string: "https://docs.xenforo.com/manual/configuration/friendly-urls/")!)
                if let seoOptions {
                    Button("Open XenForo SEO Options") { NSWorkspace.shared.open(seoOptions) }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Configure Apache") {
                    guard let site else { return }
                    let edition = edition
                    Task { await model.apply(site: site, edition: edition) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(site == nil || !editions.contains(edition))
            }
            .disabled(model.working)
        }
        .padding(24)
        .frame(width: 670)
        .interactiveDismissDisabled(model.working)
        .onAppear { edition = editions.first ?? .mamp }
        .onChange(of: edition) { _, _ in model.reset() }
        .fileImporter(isPresented: $chooseFolder, allowedContentTypes: [.folder]) { selection in
            model.reset()
            switch selection {
            case let .success(url): site = url; pickerError = nil
            case let .failure(error): pickerError = error.localizedDescription
            }
        }
    }
}
