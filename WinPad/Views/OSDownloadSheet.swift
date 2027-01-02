import SwiftUI
import WebKit

struct OSDownloadSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var downloader: WinPadOSDownloader
    @EnvironmentObject private var store: WinPadStore
    @EnvironmentObject private var jitManager: WinPadJITManager

    var attachToVMID: UUID? = nil

    var body: some View {
        NavigationStack {
            List {
                recommendedHeroSection

                if downloader.phase != .idle {
                    activeTransferSection
                }

                Section("All Direct & Official ARM64 Downloads") {
                    ForEach(WinPadOSDownloader.catalog) { item in
                        catalogRow(item)
                    }
                }

                if !downloader.localISOs.isEmpty {
                    Section("Downloaded ISOs in WinPad") {
                        ForEach(downloader.localISOs) { iso in
                            HStack(spacing: 12) {
                                Image(systemName: "opticaldisc.fill")
                                    .foregroundStyle(WinPadTheme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(iso.fileName)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    Text(iso.formattedSize)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let attachToVMID {
                                    Button("Attach") {
                                        try? store.attachLocalISO(fileName: iso.fileName, to: attachToVMID)
                                        dismiss()
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                } else if iso.fileName.lowercased().contains("alpine") {
                                    HStack(spacing: 6) {
                                        Button("Auto-Desktop") {
                                            let preferTCI = !jitManager.hasPairingFile && !jitManager.isJITCurrentlyActive
                                            _ = try? store.createVMWithLocalISO(
                                                osKind: .linuxAlpine,
                                                name: "Alpine Desktop ARM64",
                                                localISOFileName: iso.fileName,
                                                preferSafeTCI: preferTCI,
                                                autoInstallDesktop: true
                                            )
                                            dismiss()
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)

                                        Button("Minimal") {
                                            let preferTCI = !jitManager.hasPairingFile && !jitManager.isJITCurrentlyActive
                                            _ = try? store.createVMWithLocalISO(
                                                osKind: .linuxAlpine,
                                                name: "Alpine Minimal ARM64",
                                                localISOFileName: iso.fileName,
                                                preferSafeTCI: preferTCI,
                                                autoInstallDesktop: false
                                            )
                                            dismiss()
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }
                                } else {
                                    Button("Create VM") {
                                        let lower = iso.fileName.lowercased()
                                        let kind: WinPadOSKind = lower.contains("ubuntu") ? .linuxUbuntu
                                            : lower.contains("debian") ? .linuxDebian
                                            : .windows11
                                        let preferTCI = (kind != .windows11) && (!jitManager.hasPairingFile && !jitManager.isJITCurrentlyActive)
                                        _ = try? store.createVMWithLocalISO(
                                            osKind: kind,
                                            name: kind.label,
                                            localISOFileName: iso.fileName,
                                            preferSafeTCI: preferTCI
                                        )
                                        dismiss()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                            .swipeActions {
                                Button("Delete", role: .destructive) {
                                    downloader.deleteLocalISO(iso)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("One-Click OS Downloads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $downloader.showMicrosoftWebDownloader) {
                MicrosoftISOWebCaptureSheet()
                    .environmentObject(downloader)
                    .environmentObject(store)
                    .environmentObject(jitManager)
            }
            .onAppear {
                downloader.refreshLocalISOs(in: store.isosDirectory)
            }
        }
    }

    @ViewBuilder
    private var recommendedHeroSection: some View {
        if let rec = WinPadOSDownloader.catalog.first(where: { $0.isRecommendedOneClick }) {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Label("Recommended · Auto-Desktop", systemImage: "desktopcomputer")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(WinPadTheme.accent)
                        Spacer()
                        Text(rec.approxSizeText)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    Text(rec.title)
                        .font(.headline)
                    Text("1. Downloads Alpine Virt ARM64 & checks SHA-256\n2. Auto-formats NVMe & installs XFCE4 + Firefox + SPICE tools\n3. Reboots straight into XFCE Desktop (user: alpine · auto-login)")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button {
                        Task {
                            if let readyVM = await downloader.startOneClickDownload(
                                os: rec,
                                attachToVMID: attachToVMID,
                                store: store,
                                jitManager: jitManager
                            ) {
                                dismiss()
                                await store.boot(config: readyVM, jitManager: jitManager)
                            }
                        }
                    } label: {
                        Label("1-Click Download & Auto-Install Desktop", systemImage: "arrow.down.circle.fill")
                            .frame(maxWidth: .infinity)
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(downloader.phase.isBusy)
                }
                .padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder
    private var activeTransferSection: some View {
        Section("Download Status") {
            switch downloader.phase {
            case .idle:
                EmptyView()
            case .resolving(let msg), .verifying(let msg):
                HStack(spacing: 10) {
                    ProgressView()
                    Text(msg)
                        .font(.caption)
                    Spacer()
                    Button("Cancel", role: .destructive) {
                        downloader.cancelActiveDownload()
                    }
                    .font(.caption)
                }
            case .downloading(_, let fraction, let written, let expected, let speed):
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(expected > 0
                            ? "\(ByteCountFormatter.string(fromByteCount: written, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: expected, countStyle: .file))"
                            : "\(ByteCountFormatter.string(fromByteCount: written, countStyle: .file)) downloaded")
                            .font(.caption.monospacedDigit().weight(.semibold))
                        Spacer()
                        if speed > 0 {
                            Text("\(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file))/s")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    ProgressView(value: fraction)
                    Button("Cancel Download", role: .destructive) {
                        downloader.cancelActiveDownload()
                    }
                    .font(.caption)
                }
            case .ready(let fileName, let vmID):
                VStack(alignment: .leading, spacing: 8) {
                    Label("Ready: \(fileName)", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(WinPadTheme.success)
                        .font(.subheadline.weight(.semibold))
                    if let vmID, let vm = store.vms.first(where: { $0.id == vmID }) {
                        Button {
                            dismiss()
                            Task {
                                await store.boot(config: vm, jitManager: jitManager)
                            }
                        } label: {
                            Label("Boot \(vm.name)", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            case .failed(let message):
                Text("Download failed: \(message)")
                    .font(.caption)
                    .foregroundStyle(WinPadTheme.danger)
            }
        }
    }

    private func catalogRow(_ item: WinPadDownloadableOS) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(item.approxSizeText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text(item.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Text(item.badge)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WinPadTheme.accent)
                Spacer()
                Button(item.usesInteractiveWebDownload ? "Open Official Portal" : "1-Click Download") {
                    Task {
                        _ = await downloader.startOneClickDownload(
                            os: item,
                            attachToVMID: attachToVMID,
                            store: store,
                            jitManager: jitManager
                        )
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(downloader.phase.isBusy)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct MicrosoftISOWebCaptureSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var downloader: WinPadOSDownloader
    @EnvironmentObject private var store: WinPadStore
    @EnvironmentObject private var jitManager: WinPadJITManager

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(WinPadTheme.accent)
                    Text("Pick Multi-edition ISO ARM64 + Language on Microsoft's page; WinPad saves the ISO automatically.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.secondary.opacity(0.12))

                MicrosoftISOWebView(
                    url: URL(string: "https://www.microsoft.com/en-us/software-download/windows11arm64")!,
                    downloader: downloader,
                    store: store,
                    jitManager: jitManager,
                    onCaptured: { dismiss() }
                )
            }
            .navigationTitle("Microsoft Windows 11 ARM64")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
}

private struct MicrosoftISOWebView: UIViewRepresentable {
    let url: URL
    let downloader: WinPadOSDownloader
    let store: WinPadStore
    let jitManager: WinPadJITManager
    let onCaptured: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(downloader: downloader, store: store, jitManager: jitManager, onCaptured: onCaptured)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKDownloadDelegate {
        private let downloader: WinPadOSDownloader
        private let store: WinPadStore
        private let jitManager: WinPadJITManager
        private let onCaptured: () -> Void

        private var activeDownload: WKDownload?
        private var tempDestURL: URL?
        private var suggestedName: String = "Win11_ARM64.iso"
        private var progressObservation: NSKeyValueObservation?

        init(
            downloader: WinPadOSDownloader,
            store: WinPadStore,
            jitManager: WinPadJITManager,
            onCaptured: @escaping () -> Void
        ) {
            self.downloader = downloader
            self.store = store
            self.jitManager = jitManager
            self.onCaptured = onCaptured
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            let fileName = navigationResponse.response.suggestedFilename?.lowercased() ?? ""
            if fileName.hasSuffix(".iso") || !navigationResponse.canShowMIMEType {
                decisionHandler(.download)
            } else {
                decisionHandler(.allow)
            }
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            download.delegate = self
            activeDownload = download
        }

        func download(
            _ download: WKDownload,
            decideDestinationUsing response: URLResponse,
            suggestedFilename: String,
            completionHandler: @escaping (URL?) -> Void
        ) {
            self.suggestedName = suggestedFilename
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("winpad-ms-\(UUID().uuidString).tmp")
            self.tempDestURL = temp
            Task { @MainActor in
                downloader.beginWebDownload(fileName: suggestedFilename)
            }
            progressObservation = download.progress.observe(\.fractionCompleted, options: [.new]) { [weak self] prog, _ in
                Task { @MainActor [weak self] in
                    self?.downloader.updateWebDownloadProgress(
                        bytesWritten: prog.completedUnitCount,
                        expectedBytes: prog.totalUnitCount
                    )
                }
            }
            completionHandler(temp)
        }

        func downloadDidFinish(_ download: WKDownload) {
            progressObservation?.invalidate()
            progressObservation = nil
            activeDownload = nil
            guard let tempDestURL else { return }
            let name = suggestedName
            Task { @MainActor in
                downloader.handleCapturedMicrosoftISO(
                    tempURL: tempDestURL,
                    suggestedFilename: name,
                    store: store,
                    jitManager: jitManager
                )
                onCaptured()
            }
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            progressObservation?.invalidate()
            progressObservation = nil
            activeDownload = nil
            Task { @MainActor in
                downloader.failWebDownload(error.localizedDescription)
            }
        }
    }
}
