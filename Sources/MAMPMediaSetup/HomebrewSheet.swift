import SwiftUI

struct HomebrewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: HomebrewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(.orange)
                    .frame(width: 50)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Homebrew Updates").font(.title2.bold())
                    Text(status).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 8) {
                LabeledContent("Installed", value: model.installedVersion ?? (model.didScan ? "Not installed" : "Checking…"))
                LabeledContent("Latest", value: model.latestVersion ?? "—")
            }
            .padding(12)
            .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 9))
            progress
            if !HomebrewModel.supportsPackage {
                Text("The official Homebrew .pkg requires Apple silicon. Use the Homebrew installation guide on Intel Macs.")
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 9) {
                Link("Homebrew Installation Guide", destination: HomebrewModel.installationGuide)
                Spacer()
                buttons
            }
        }
        .padding(22)
        .frame(width: 530)
        .interactiveDismissDisabled(model.phase.working)
        .task { await model.check() }
        .onDisappear { model.discardPackage() }
    }

    private var status: String {
        switch model.phase {
        case .checking: return "Checking the official Homebrew GitHub releases…"
        case .downloading: return "Downloading the official Homebrew installer…"
        case .verifying: return "Verifying the download and Apple installer signature…"
        case .ready: return "The verified installer is ready to open."
        case .handedOff: return "Complete the installation in Installer, then check again."
        case let .failed(message): return message
        case .idle:
            if model.updateAvailable { return "A Homebrew update is available." }
            if model.installedVersion == nil { return "Homebrew is required for PHP and media setup." }
            return "Homebrew is up to date."
        }
    }

    @ViewBuilder private var progress: some View {
        switch model.phase {
        case .checking, .verifying:
            ProgressView().accessibilityLabel(status)
        case .downloading:
            if let bytes = model.installerBytes {
                ProgressView(value: Double(min(model.receivedBytes, bytes)), total: Double(bytes)) {
                    Text("\(ByteCountFormatter.string(fromByteCount: model.receivedBytes, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
                }
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder private var buttons: some View {
        if model.phase == .downloading {
            Button("Cancel Download", action: model.cancelDownload)
        } else if !model.phase.working {
            Button("Done") { dismiss() }
            if model.phase == .ready {
                Button("Open Installer", action: model.openInstaller)
                    .keyboardShortcut(.defaultAction)
            } else if model.canDownload && model.phase != .handedOff {
                Button("Download Installer…", action: model.downloadInstaller)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Check Again") { Task { await model.check() } }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
