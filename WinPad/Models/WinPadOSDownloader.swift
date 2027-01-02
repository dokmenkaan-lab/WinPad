import Foundation
import CryptoKit
import WebKit

struct WinPadDownloadableOS: Identifiable, Hashable {
    let id: String
    let osKind: WinPadOSKind
    let title: String
    let subtitle: String
    let badge: String
    let approxSizeText: String
    let defaultFileName: String
    let autoInstallDesktop: Bool
    let isRecommendedOneClick: Bool
    let usesInteractiveWebDownload: Bool
}

struct WinPadLocalISO: Identifiable, Hashable {
    var id: String { fileName }
    let fileName: String
    let url: URL
    let byteCount: Int64

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }
}

enum WinPadOSDownloadPhase: Equatable {
    case idle
    case resolving(String)
    case downloading(osID: String, fraction: Double, bytesWritten: Int64, expectedBytes: Int64, speedBytesPerSec: Double)
    case verifying(String)
    case ready(fileName: String, vmID: UUID?)
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .resolving, .downloading, .verifying:
            return true
        default:
            return false
        }
    }
}

@MainActor
final class WinPadOSDownloader: NSObject, ObservableObject {
    @Published private(set) var phase: WinPadOSDownloadPhase = .idle
    @Published private(set) var localISOs: [WinPadLocalISO] = []
    @Published var showMicrosoftWebDownloader = false
    @Published private(set) var webDownloadTargetVMID: UUID?

    static let catalog: [WinPadDownloadableOS] = [
        WinPadDownloadableOS(
            id: "alpine-desktop-arm64",
            osKind: .linuxAlpine,
            title: "Alpine Linux Desktop (Auto-XFCE)",
            subtitle: "1-click automatic desktop install: partitions NVMe UEFI, installs XFCE4 + Firefox + Terminal + SPICE clipboard/resize, and boots straight into the GUI desktop.",
            badge: "Recommended · Auto Desktop",
            approxSizeText: "~107 MB ISO",
            defaultFileName: "alpine-virt-3.25.1-aarch64.iso",
            autoInstallDesktop: true,
            isRecommendedOneClick: true,
            usesInteractiveWebDownload: false
        ),
        WinPadDownloadableOS(
            id: "alpine-virt-minimal-arm64",
            osKind: .linuxAlpine,
            title: "Alpine Linux Minimal (Console)",
            subtitle: "Clean official Alpine Virt ARM64 console ISO for custom manual setups or lightweight terminal workflows.",
            badge: "CLI · Custom",
            approxSizeText: "~107 MB",
            defaultFileName: "alpine-virt-3.25.1-aarch64.iso",
            autoInstallDesktop: false,
            isRecommendedOneClick: false,
            usesInteractiveWebDownload: false
        ),
        WinPadDownloadableOS(
            id: "ubuntu-desktop-arm64",
            osKind: .linuxUbuntu,
            title: "Ubuntu 24.04 LTS Desktop ARM64",
            subtitle: "Full GNOME desktop Linux environment for ARM64 UEFI. Best with Built-In JIT.",
            badge: "Desktop GUI",
            approxSizeText: "~3.4 GB",
            defaultFileName: "ubuntu-24.04.5-desktop-arm64.iso",
            autoInstallDesktop: false,
            isRecommendedOneClick: false,
            usesInteractiveWebDownload: false
        ),
        WinPadDownloadableOS(
            id: "debian-netinst-arm64",
            osKind: .linuxDebian,
            title: "Debian 13 ARM64 Netinst",
            subtitle: "Clean official ARM64 Debian installer with minimal footprint and full hardware compatibility.",
            badge: "Lightweight",
            approxSizeText: "~703 MB",
            defaultFileName: "debian-13.8.0-arm64-netinst.iso",
            autoInstallDesktop: false,
            isRecommendedOneClick: false,
            usesInteractiveWebDownload: false
        ),
        WinPadDownloadableOS(
            id: "ubuntu-server-arm64",
            osKind: .linuxUbuntu,
            title: "Ubuntu 24.04 LTS Server ARM64",
            subtitle: "Official ARM64 server live installer with console & SSH tools.",
            badge: "Server",
            approxSizeText: "~2.5 GB",
            defaultFileName: "ubuntu-24.04.5-live-server-arm64.iso",
            autoInstallDesktop: false,
            isRecommendedOneClick: false,
            usesInteractiveWebDownload: false
        ),
        WinPadDownloadableOS(
            id: "windows11-arm64",
            osKind: .windows11,
            title: "Windows 11 ARM64 (Official Microsoft)",
            subtitle: "Opens Microsoft's official ARM64 ISO page inside WinPad and captures the downloaded .iso directly into your VM.",
            badge: "Microsoft Official",
            approxSizeText: "~5.5 GB",
            defaultFileName: "Win11_ARM64.iso",
            autoInstallDesktop: false,
            isRecommendedOneClick: false,
            usesInteractiveWebDownload: true
        )
    ]

    private var urlSession: URLSession?
    private var activeDownloadTask: URLSessionDownloadTask?
    private var activeWKDownload: WKDownload?
    private var downloadContinuation: CheckedContinuation<URL, Error>?
    private var lastSampleTime = Date()
    private var lastSampleBytes: Int64 = 0
    private var activeOSID: String = ""
    private var activeISODir: URL?

    func refreshLocalISOs(in directory: URL) {
        activeISODir = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            localISOs = []
            return
        }
        let items: [WinPadLocalISO] = urls.compactMap { url in
            guard url.pathExtension.lowercased() == "iso" else { return nil }
            let attrs = try? url.resourceValues(forKeys: [.fileSizeKey])
            let size = Int64(attrs?.fileSize ?? 0)
            guard size > 0 else { return nil }
            return WinPadLocalISO(fileName: url.lastPathComponent, url: url, byteCount: size)
        }
        localISOs = items.sorted { $0.fileName < $1.fileName }
    }

    func deleteLocalISO(_ iso: WinPadLocalISO) {
        try? FileManager.default.removeItem(at: iso.url)
        if let dir = activeISODir {
            refreshLocalISOs(in: dir)
        }
    }

    func cancelActiveDownload() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        activeWKDownload?.cancel { _ in }
        activeWKDownload = nil
        downloadContinuation?.resume(throwing: CancellationError())
        downloadContinuation = nil
        phase = .idle
    }

    func startOneClickDownload(
        os item: WinPadDownloadableOS,
        attachToVMID: UUID?,
        store: WinPadStore,
        jitManager: WinPadJITManager
    ) async -> WinPadVMConfig? {
        guard !phase.isBusy else { return nil }

        if item.usesInteractiveWebDownload {
            webDownloadTargetVMID = attachToVMID
            showMicrosoftWebDownloader = true
            return nil
        }

        let targetDir = store.isosDirectory
        try? FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        do {
            phase = .resolving("Fetching latest \(item.title) mirror & SHA-256...")
            let resolved = try await resolveDownloadURLAndHash(for: item)

            let destURL = targetDir.appendingPathComponent(resolved.fileName)
            if FileManager.default.fileExists(atPath: destURL.path) {
                if let expectedSHA = resolved.sha256 {
                    phase = .verifying("Verifying existing \(resolved.fileName)...")
                    let actual = try await Self.computeSHA256(for: destURL)
                    if actual.lowercased() == expectedSHA.lowercased() {
                        refreshLocalISOs(in: targetDir)
                        return try finalizeProvisioning(
                            item: item,
                            fileName: resolved.fileName,
                            attachToVMID: attachToVMID,
                            store: store,
                            jitManager: jitManager
                        )
                    }
                    try? FileManager.default.removeItem(at: destURL)
                } else {
                    refreshLocalISOs(in: targetDir)
                    return try finalizeProvisioning(
                        item: item,
                        fileName: resolved.fileName,
                        attachToVMID: attachToVMID,
                        store: store,
                        jitManager: jitManager
                    )
                }
            }

            activeOSID = item.id
            lastSampleTime = Date()
            lastSampleBytes = 0
            phase = .downloading(osID: item.id, fraction: 0, bytesWritten: 0, expectedBytes: 0, speedBytesPerSec: 0)

            let downloadedTmp = try await downloadFile(from: resolved.url)
            defer { try? FileManager.default.removeItem(at: downloadedTmp) }

            if let expectedSHA = resolved.sha256 {
                phase = .verifying("Verifying SHA-256 checksum...")
                let actual = try await Self.computeSHA256(for: downloadedTmp)
                guard actual.lowercased() == expectedSHA.lowercased() else {
                    throw NSError(domain: "com.winpad.app.download", code: 2, userInfo: [
                        NSLocalizedDescriptionKey: "Downloaded ISO checksum mismatch. Retry download."
                    ])
                }
            }

            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.moveItem(at: downloadedTmp, to: destURL)
            refreshLocalISOs(in: targetDir)

            return try finalizeProvisioning(
                item: item,
                fileName: resolved.fileName,
                attachToVMID: attachToVMID,
                store: store,
                jitManager: jitManager
            )
        } catch is CancellationError {
            phase = .idle
            return nil
        } catch {
            phase = .failed(error.localizedDescription)
            return nil
        }
    }

    func handleCapturedMicrosoftISO(
        tempURL: URL,
        suggestedFilename: String,
        store: WinPadStore,
        jitManager: WinPadJITManager
    ) {
        let dir = store.isosDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeName = suggestedFilename.lowercased().hasSuffix(".iso") ? suggestedFilename : "Win11_ARM64.iso"
        let dest = dir.appendingPathComponent(safeName)
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: tempURL, to: dest)
            refreshLocalISOs(in: dir)
            let winItem = Self.catalog.first(where: { $0.osKind == .windows11 })!
            _ = try finalizeProvisioning(
                item: winItem,
                fileName: safeName,
                attachToVMID: webDownloadTargetVMID,
                store: store,
                jitManager: jitManager
            )
        } catch {
            phase = .failed("Failed saving Microsoft ISO: \(error.localizedDescription)")
        }
    }

    func beginWebDownload(fileName: String) {
        activeOSID = "windows11-arm64"
        lastSampleTime = Date()
        lastSampleBytes = 0
        phase = .downloading(osID: "windows11-arm64", fraction: 0, bytesWritten: 0, expectedBytes: 0, speedBytesPerSec: 0)
    }

    func updateWebDownloadProgress(bytesWritten: Int64, expectedBytes: Int64) {
        updateTransferProgress(bytesWritten: bytesWritten, expectedBytes: expectedBytes)
    }

    func failWebDownload(_ message: String) {
        phase = .failed(message)
    }

    private func finalizeProvisioning(
        item: WinPadDownloadableOS,
        fileName: String,
        attachToVMID: UUID?,
        store: WinPadStore,
        jitManager: WinPadJITManager
    ) throws -> WinPadVMConfig {
        if let attachToVMID {
            try store.attachLocalISO(
                fileName: fileName,
                to: attachToVMID,
                enableAlpineAutoDesktop: item.osKind == .linuxAlpine ? item.autoInstallDesktop : nil
            )
            phase = .ready(fileName: fileName, vmID: attachToVMID)
            return store.vms.first(where: { $0.id == attachToVMID }) ?? WinPadVMConfig.defaultWindows11()
        }
        // Prefer Safe TCI automatically for lightweight Linux when no JIT pairing file exists yet so first boot works zero-config.
        let useSafeTCI = (item.osKind != .windows11) && (!jitManager.hasPairingFile && !jitManager.isJITCurrentlyActive)
        let vm = try store.createVMWithLocalISO(
            osKind: item.osKind,
            name: item.title,
            localISOFileName: fileName,
            preferSafeTCI: useSafeTCI,
            autoInstallDesktop: item.autoInstallDesktop
        )
        phase = .ready(fileName: fileName, vmID: vm.id)
        return vm
    }

    // MARK: - Live Official Mirror Resolution

    private struct ResolvedMirror {
        let url: URL
        let fileName: String
        let sha256: String?
    }

    private func resolveDownloadURLAndHash(for item: WinPadDownloadableOS) async throws -> ResolvedMirror {
        switch item.id {
        case "alpine-desktop-arm64", "alpine-virt-minimal-arm64":
            return try await resolveAlpineVirt()
        case "ubuntu-desktop-arm64":
            return try await resolveUbuntu(suffix: "-desktop-arm64.iso")
        case "ubuntu-server-arm64":
            return try await resolveUbuntu(suffix: "-live-server-arm64.iso")
        case "debian-netinst-arm64":
            return try await resolveDebianNetinst()
        default:
            throw NSError(domain: "com.winpad.app.download", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Unsupported direct download preset."
            ])
        }
    }

    private func fetchSmallText(from urlString: String) async throws -> String {
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("WinPad/1.0 (iPadOS)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "com.winpad.app.download", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Mirror index unavailable at \(url.host ?? urlString)."
            ])
        }
        return text
    }

    private func resolveAlpineVirt() async throws -> ResolvedMirror {
        let base = "https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/aarch64/"
        if let yaml = try? await fetchSmallText(from: base + "latest-releases.yaml") {
            let blocks = yaml.components(separatedBy: "\n-")
            for block in blocks where block.contains("flavor: alpine-virt") {
                var isoName: String?
                var sha256: String?
                for rawLine in block.components(separatedBy: .newlines) {
                    let line = rawLine.trimmingCharacters(in: .whitespaces)
                    if line.hasPrefix("iso:") {
                        isoName = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
                    } else if line.hasPrefix("sha256:") {
                        sha256 = line.dropFirst(7).trimmingCharacters(in: .whitespaces)
                    }
                }
                if let isoName, isoName.hasSuffix(".iso"), let url = URL(string: base + isoName) {
                    return ResolvedMirror(url: url, fileName: isoName, sha256: sha256)
                }
            }
        }
        let fallbackName = "alpine-virt-3.25.1-aarch64.iso"
        return ResolvedMirror(url: URL(string: base + fallbackName)!, fileName: fallbackName, sha256: nil)
    }

    private func resolveUbuntu(suffix: String) async throws -> ResolvedMirror {
        let base = "https://cdimage.ubuntu.com/ubuntu/releases/24.04/release/"
        let sums = try await fetchSmallText(from: base + "SHA256SUMS")
        var matches: [(hash: String, name: String)] = []
        for rawLine in sums.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
            guard parts.count == 2 else { continue }
            let hash = String(parts[0])
            let name = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "* "))
            if name.hasSuffix(suffix) {
                matches.append((hash, name))
            }
        }
        guard let latest = matches.sorted(by: { $0.name < $1.name }).last,
              let url = URL(string: base + latest.name) else {
            throw NSError(domain: "com.winpad.app.download", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Could not find Ubuntu 24.04 ARM64 ISO on official mirror."
            ])
        }
        return ResolvedMirror(url: url, fileName: latest.name, sha256: latest.hash)
    }

    private func resolveDebianNetinst() async throws -> ResolvedMirror {
        let base = "https://cdimage.debian.org/debian-cd/current/arm64/iso-cd/"
        let sums = try await fetchSmallText(from: base + "SHA256SUMS")
        for rawLine in sums.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            let parts = line.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
            guard parts.count == 2 else { continue }
            let hash = String(parts[0])
            let name = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "* "))
            if name.hasSuffix("-arm64-netinst.iso"), let url = URL(string: base + name) {
                return ResolvedMirror(url: url, fileName: name, sha256: hash)
            }
        }
        throw NSError(domain: "com.winpad.app.download", code: 5, userInfo: [
            NSLocalizedDescriptionKey: "Could not locate Debian ARM64 netinst ISO on cdimage.debian.org."
        ])
    }

    // MARK: - Download Execution

    private func downloadFile(from url: URL) async throws -> URL {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.urlSession = session

        return try await withCheckedThrowingContinuation { continuation in
            self.downloadContinuation = continuation
            let task = session.downloadTask(with: url)
            self.activeDownloadTask = task
            task.resume()
        }
    }

    private func updateTransferProgress(bytesWritten: Int64, expectedBytes: Int64) {
        let now = Date()
        let elapsed = now.timeIntervalSince(lastSampleTime)
        var speed: Double = 0
        if elapsed >= 0.4 {
            speed = Double(max(0, bytesWritten - lastSampleBytes)) / elapsed
            lastSampleTime = now
            lastSampleBytes = bytesWritten
        } else if case .downloading(_, _, _, _, let prevSpeed) = phase {
            speed = prevSpeed
        }
        let fraction: Double
        if expectedBytes > 0 {
            fraction = min(max(Double(bytesWritten) / Double(expectedBytes), 0), 1)
        } else {
            fraction = 0
        }
        phase = .downloading(
            osID: activeOSID,
            fraction: fraction,
            bytesWritten: bytesWritten,
            expectedBytes: expectedBytes,
            speedBytesPerSec: speed
        )
    }

    private static func computeSHA256(for fileURL: URL) async throws -> String {
        try await Task.detached(priority: .utility) {
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            var hasher = SHA256()
            while true {
                let chunk = try handle.read(upToCount: 65_536) ?? Data()
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }
}

extension WinPadOSDownloader: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        Task { @MainActor in
            self.updateTransferProgress(bytesWritten: totalBytesWritten, expectedBytes: totalBytesExpectedToWrite)
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let stableTemp = FileManager.default.temporaryDirectory
            .appendingPathComponent("winpad-iso-\(UUID().uuidString).tmp")
        do {
            if FileManager.default.fileExists(atPath: stableTemp.path) {
                try FileManager.default.removeItem(at: stableTemp)
            }
            try FileManager.default.moveItem(at: location, to: stableTemp)
            Task { @MainActor in
                self.activeDownloadTask = nil
                self.urlSession?.finishTasksAndInvalidate()
                self.urlSession = nil
                self.downloadContinuation?.resume(returning: stableTemp)
                self.downloadContinuation = nil
            }
        } catch {
            Task { @MainActor in
                self.activeDownloadTask = nil
                self.urlSession?.finishTasksAndInvalidate()
                self.urlSession = nil
                self.downloadContinuation?.resume(throwing: error)
                self.downloadContinuation = nil
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        Task { @MainActor in
            self.activeDownloadTask = nil
            self.urlSession?.finishTasksAndInvalidate()
            self.urlSession = nil
            self.downloadContinuation?.resume(throwing: error)
            self.downloadContinuation = nil
        }
    }
}
