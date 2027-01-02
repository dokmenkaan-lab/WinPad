import Foundation
import QEMUKit
import QEMUKitInternal
import CocoaSpiceNoUsb

struct WinPadAlpineInstallProgress: Equatable {
    let percent: Int
    let message: String
    let isCompleted: Bool
    let errorMessage: String?
}

@MainActor
final class WinPadStore: ObservableObject {
    @Published private(set) var vms: [WinPadVMConfig] = []
    @Published var activeVMID: UUID?
    @Published var vmState: WinPadVMState = .stopped
    @Published private(set) var activeDisplay: CSDisplay?
    @Published private(set) var activeInput: CSInput?
    @Published private(set) var dynamicResolutionSupported: Bool = false
    @Published private(set) var vmConsoleLogs: [String] = []
    @Published private(set) var serialConsoleText: String = ""
    @Published private(set) var bootStartedAt: Date?
    @Published private(set) var activeSessionUsesTCI: Bool = false
    @Published private(set) var displayFrameCount: Int = 0
    @Published private(set) var displayResolutionText: String = "Idle"
    @Published private(set) var qmpExecutionStatus: String = "Idle"
    @Published private(set) var qemuRawOutputLines: [String] = []
    @Published var showWorkspace: Bool = false
    @Published private(set) var lastUnexpectedExitReport: String?
    @Published private(set) var runtimeAdjustmentNote: String?
    @Published private(set) var alpineInstallProgress: WinPadAlpineInstallProgress?

    private var serialLineBuffer: String = ""

    private weak var lastJITManager: WinPadJITManager?
    private var qemuVM: QEMUVirtualMachine?
    private var swtpmRunner: WinPadQEMURunner?
    private var spiceBridge: WinPadSpiceBridge?
    private var delegateProxy: VMDelegateProxy?
    private var qemuLogTailTask: Task<Void, Never>?
    private var qemuLogReadOffset: UInt64 = 0
    private var activeScopedURLs: [URL] = []
    private var activeSocketURLs: [URL] = []

    var rootDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("WinPadVMs", isDirectory: true)
    }

    var bootLogURL: URL {
        rootDirectory.appendingPathComponent("last-boot.log")
    }

    var isosDirectory: URL {
        rootDirectory.appendingPathComponent("ISOs", isDirectory: true)
    }

    func localISOURL(for fileName: String) -> URL {
        isosDirectory.appendingPathComponent(fileName)
    }

    func alpineSeedISOURL(for id: UUID) -> URL {
        vmDirectory(for: id).appendingPathComponent(WinPadAlpineSeedBuilder.seedISOName)
    }

    var qemuOutputLogURL: URL {
        rootDirectory.appendingPathComponent("last-qemu.log")
    }

    private var bootActiveMarkerURL: URL {
        rootDirectory.appendingPathComponent(".boot-active")
    }

    init() {
        try? FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: isosDirectory, withIntermediateDirectories: true)
        loadAll()
        if FileManager.default.fileExists(atPath: bootActiveMarkerURL.path) {
            try? FileManager.default.removeItem(at: bootActiveMarkerURL)
            let tail = Self.readTailSnippet(bootURL: bootLogURL, qemuURL: qemuOutputLogURL, maxLines: 6)
            lastUnexpectedExitReport = tail.isEmpty
                ? "WinPad closed unexpectedly during the previous VM session. Open Boot Log for details."
                : tail
        }
    }

    func vmDirectory(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func diskURL(for id: UUID) -> URL {
        vmDirectory(for: id).appendingPathComponent("disk.qcow2")
    }

    func efiVarsURL(for id: UUID) -> URL {
        vmDirectory(for: id).appendingPathComponent("efi_vars.fd")
    }

    func efiVarsFlavorURL(for id: UUID) -> URL {
        vmDirectory(for: id).appendingPathComponent(".efi-vars-flavor")
    }

    var activeConfig: WinPadVMConfig? {
        guard let activeVMID else { return nil }
        return vms.first(where: { $0.id == activeVMID })
    }

    func tpmDataURL(for id: UUID) -> URL {
        vmDirectory(for: id).appendingPathComponent("tpm-state.bin")
    }

    func loadAll() {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            vms = []
            return
        }
        var loaded: [WinPadVMConfig] = []
        let decoder = JSONDecoder()
        for dir in dirs {
            let cfgURL = dir.appendingPathComponent("config.json")
            if let data = try? Data(contentsOf: cfgURL),
               let cfg = try? decoder.decode(WinPadVMConfig.self, from: data) {
                loaded.append(cfg)
            }
        }
        vms = loaded.sorted { $0.createdAt > $1.createdAt }
    }

    func save(_ config: WinPadVMConfig) throws {
        let dir = vmDirectory(for: config.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(config)
        try data.write(to: dir.appendingPathComponent("config.json"), options: .atomic)
        if let idx = vms.firstIndex(where: { $0.id == config.id }) {
            vms[idx] = config
        } else {
            vms.insert(config, at: 0)
        }
    }

    func createVM(config: WinPadVMConfig) throws {
        let dir = vmDirectory(for: config.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let disk = diskURL(for: config.id)
        let sizeMiB = config.diskSizeGB * 1024
        guard QEMUGenerateDefaultQcow2File(disk as CFURL, sizeMiB) else {
            throw NSError(domain: "com.winpad.app.vm", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Failed to allocate sparse QCOW2 virtual disk."
            ])
        }

        try ensureEFIVars(for: config)
        try save(config)
    }

    func deleteVM(_ id: UUID) {
        if activeVMID == id && vmState == .running {
            return
        }
        try? FileManager.default.removeItem(at: vmDirectory(for: id))
        vms.removeAll { $0.id == id }
    }

    func resetUEFIVariables(for config: WinPadVMConfig) throws {
        let vars = efiVarsURL(for: config.id)
        if FileManager.default.fileExists(atPath: vars.path) {
            try FileManager.default.removeItem(at: vars)
        }
        let flavor = efiVarsFlavorURL(for: config.id)
        if FileManager.default.fileExists(atPath: flavor.path) {
            try FileManager.default.removeItem(at: flavor)
        }
        try ensureEFIVars(for: config)
    }

    func attachISO(url: URL, to configID: UUID) throws {
        guard var cfg = vms.first(where: { $0.id == configID }) else { return }
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        cfg.localISOFileName = nil
        cfg.isoFileName = url.lastPathComponent
        cfg.isoBookmarkData = bookmark
        try save(cfg)
    }

    func attachLocalISO(fileName: String, to configID: UUID, enableAlpineAutoDesktop: Bool? = nil) throws {
        guard var cfg = vms.first(where: { $0.id == configID }) else { return }
        cfg.localISOFileName = fileName
        cfg.isoFileName = fileName
        cfg.isoBookmarkData = nil
        if let enableAlpineAutoDesktop, cfg.osKind == .linuxAlpine {
            cfg.alpineAutoInstallDesktop = enableAlpineAutoDesktop
            if enableAlpineAutoDesktop {
                cfg.alpineInstallCompleted = false
            }
        }
        try save(cfg)
    }

    func resetAlpineAutoInstall(for configID: UUID) throws {
        guard var cfg = vms.first(where: { $0.id == configID }) else { return }
        cfg.alpineAutoInstallDesktop = true
        cfg.alpineInstallCompleted = false
        if cfg.isoFileName == nil {
            if let urls = try? FileManager.default.contentsOfDirectory(at: isosDirectory, includingPropertiesForKeys: nil),
               let alpineISO = urls.first(where: { $0.lastPathComponent.lowercased().contains("alpine") && $0.pathExtension.lowercased() == "iso" }) {
                cfg.localISOFileName = alpineISO.lastPathComponent
                cfg.isoFileName = alpineISO.lastPathComponent
            }
        }
        try resetUEFIVariables(for: cfg)
        try save(cfg)
    }

    @discardableResult
    func createVMWithLocalISO(
        osKind: WinPadOSKind,
        name: String,
        localISOFileName: String,
        preferSafeTCI: Bool,
        autoInstallDesktop: Bool = false
    ) throws -> WinPadVMConfig {
        let profile = WinPadDeviceProfile.current
        let cfg: WinPadVMConfig
        if osKind == .windows11 {
            var win = WinPadVMConfig.defaultWindows11(name: name, profile: profile)
            win.localISOFileName = localISOFileName
            win.isoFileName = localISOFileName
            win.useSafeTCIEngine = preferSafeTCI
            cfg = win
        } else {
            cfg = WinPadVMConfig.defaultLinux(
                osKind: osKind,
                name: name,
                localISOFileName: localISOFileName,
                preferSafeTCI: preferSafeTCI,
                autoInstallDesktop: autoInstallDesktop,
                profile: profile
            )
        }
        try createVM(config: cfg)
        return cfg
    }

    func detachISO(from configID: UUID) throws {
        guard var cfg = vms.first(where: { $0.id == configID }) else { return }
        cfg.localISOFileName = nil
        cfg.isoFileName = nil
        cfg.isoBookmarkData = nil
        try save(cfg)
    }

    func diskUsedDescription(for id: UUID) -> String {
        let url = diskURL(for: id)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let bytes = attrs[.size] as? Int64 else {
            return "0 MB"
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: - Boot & Lifecycle

    func boot(config: WinPadVMConfig, jitManager: WinPadJITManager) async {
        switch vmState {
        case .stopped, .error:
            vmState = .stopped
        default:
            return
        }

        lastJITManager = jitManager
        activeVMID = config.id
        vmConsoleLogs.removeAll()
        qemuRawOutputLines.removeAll()
        serialConsoleText = ""
        serialLineBuffer = ""
        bootStartedAt = Date()
        displayFrameCount = 0
        displayResolutionText = "Waiting for SPICE..."
        qmpExecutionStatus = "Preparing..."
        lastUnexpectedExitReport = nil
        runtimeAdjustmentNote = nil
        alpineInstallProgress = nil
        startBootLog(for: config)
        vmState = .preparing("Checking memory & files...")

        do {
            let diskPath = diskURL(for: config.id).path
            guard FileManager.default.fileExists(atPath: diskPath) else {
                throw NSError(domain: "com.winpad.app.vm", code: 10, userInfo: [
                    NSLocalizedDescriptionKey: "Virtual disk image is missing at \(diskPath)."
                ])
            }

            let useTCI = config.useSafeTCIEngine || (jitManager.method == .none)
            activeSessionUsesTCI = useTCI

            let profile = WinPadDeviceProfile.current
            let tbSizeMB = useTCI ? min(profile.recommendedTBSizeMB, 32) : profile.recommendedTBSizeMB
            let (effectiveRAM, ramNote) = profile.safeRuntimeRAM(
                requestedMB: config.ramMB,
                tbSizeMB: tbSizeMB,
                splitWX: !useTCI
            )
            runtimeAdjustmentNote = ramNote
            appendBootLog("Device: \(profile.displayName) (\(profile.modelIdentifier)), entMem=\(profile.hasIncreasedMemoryLimit), avail=\(winpad_available_memory_mb()) MB")
            appendBootLog("Engine: \(useTCI ? "Safe TCI (No JIT)" : "TCG JIT"), display=\(config.displayAdapter.rawValue), RAM=\(effectiveRAM) MB (req=\(config.ramMB)), tb-size=\(tbSizeMB) MB, cores=\(config.cpuCores)")
            if let ramNote {
                appendBootLog("Memory Guard: \(ramNote)")
            }

            appendBootLog("Preparing UEFI NVRAM variables...")
            try ensureEFIVars(for: config)

            var workingConfig = config
            if workingConfig.isAlpineDesktopPendingInstall && workingConfig.localISOFileName == nil && workingConfig.isoBookmarkData == nil {
                if let urls = try? FileManager.default.contentsOfDirectory(at: isosDirectory, includingPropertiesForKeys: nil),
                   let alpineISO = urls.first(where: { $0.lastPathComponent.lowercased().contains("alpine") && $0.pathExtension.lowercased() == "iso" }) {
                    workingConfig.localISOFileName = alpineISO.lastPathComponent
                    workingConfig.isoFileName = alpineISO.lastPathComponent
                    try? save(workingConfig)
                }
            }

            let isoURL: URL? = workingConfig.isAlpineDesktopReady ? nil : try resolveISOURL(for: workingConfig)
            if workingConfig.isAlpineDesktopPendingInstall && isoURL == nil {
                throw NSError(domain: "com.winpad.app.vm", code: 13, userInfo: [
                    NSLocalizedDescriptionKey: "Alpine Auto-Desktop requires an attached Alpine Virt ISO. Tap Get OS to download it in 1 click."
                ])
            }
            let sharedURL = try resolveBookmark(config.sharedFolderBookmarkData, verifyExists: false)
            if let isoURL {
                appendBootLog("ISO attached: \(isoURL.lastPathComponent)")
            }

            var seedISOURL: URL? = nil
            if config.isAlpineDesktopPendingInstall {
                let targetSeed = alpineSeedISOURL(for: config.id)
                try WinPadAlpineSeedBuilder.writeDesktopInstallerSeedISO(to: targetSeed)
                seedISOURL = targetSeed
                alpineInstallProgress = WinPadAlpineInstallProgress(
                    percent: 2,
                    message: "Booting Alpine live installer...",
                    isCompleted: false,
                    errorMessage: nil
                )
                appendBootLog("Generated Alpine Auto-Desktop seed ISO: \(targetSeed.lastPathComponent)")
            }

            if useTCI {
                jitManager.markSessionStopped()
                appendBootLog("Bypassed JIT: using Safe TCI Engine (qemu-aarch64-tci).")
            } else {
                appendBootLog("Acquiring JIT (\(jitManager.method.rawValue))...")
                vmState = .preparing("Initializing JIT...")
                try await jitManager.acquireJITBeforeQEMUBoot { [weak self] msg in
                    self?.vmState = .preparing(msg)
                    self?.appendBootLog("JIT: \(msg)")
                }
                for line in jitManager.logs.suffix(12) {
                    appendBootLog("  [JIT] \(line)")
                }
                appendBootLog("JIT acquisition phase completed (traced=\(winpad_is_traced()), cs_debugged=\(winpad_is_cs_debugged())).")
            }

            let sockDir = FileManager.default.temporaryDirectory
            let spiceSocket = sockDir.appendingPathComponent("winpad-spice-\(config.id.uuidString.prefix(8)).sock")
            let swtpmSocket = sockDir.appendingPathComponent("winpad-tpm-\(config.id.uuidString.prefix(8)).sock")
            try? FileManager.default.removeItem(at: spiceSocket)
            try? FileManager.default.removeItem(at: swtpmSocket)
            activeSocketURLs = [spiceSocket, swtpmSocket]

            if config.tpmEnabled {
                appendBootLog("Starting TPM 2.0 (swtpm)...")
                vmState = .preparing("Starting TPM 2.0 (swtpm)...")
                try await startSWTPM(socket: swtpmSocket, dataURL: tpmDataURL(for: config.id), workingDir: sockDir)
                appendBootLog("swtpm socket ready: \(swtpmSocket.lastPathComponent)")
            }

            vmState = .preparing("Booting QEMU ARM64...")
            appendBootLog("Locating QEMU UEFI firmware directory...")

            guard let qemuResourceDir = qemuShareURL() else {
                throw NSError(domain: "com.winpad.app.vm", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Bundled QEMU UEFI firmware resources were not found."
                ])
            }

            let argv = buildQEMUArguments(
                config: config,
                effectiveRAMMB: effectiveRAM,
                tbSizeMB: tbSizeMB,
                useTCI: useTCI,
                qemuResourceDir: qemuResourceDir,
                spiceSocketName: spiceSocket.lastPathComponent,
                swtpmSocketName: swtpmSocket.lastPathComponent,
                isoURL: isoURL,
                seedISOURL: seedISOURL
            )
            appendBootLog("QEMU argv count=\(argv.count): \(argv.joined(separator: " "))")

            appendBootLog("Preparing SPICE client bridge...")
            let bridge = WinPadSpiceBridge(
                socketURL: spiceSocket,
                audioEnabled: config.audioEnabled,
                clipboardEnabled: config.clipboardEnabled
            )
            try bridge.prepareClient()

            let proxy = VMDelegateProxy(store: self)
            bridge.displayDelegate = proxy

            let runner = WinPadQEMURunner(
                kind: useTCI ? .qemuAarch64TCI : .qemuAarch64,
                arguments: argv,
                workingDirectory: sockDir,
                environment: [
                    "ANGLE_DEFAULT_PLATFORM": "metal",
                    "TMPDIR": sockDir.path
                ]
            )

            let qemu = QEMUVirtualMachine()
            await qemu.setDelegate(proxy)
            await qemu.setRedirectLog(url: qemuOutputLogURL)

            self.spiceBridge = bridge
            self.delegateProxy = proxy
            self.qemuVM = qemu

            startQEMULogTailer()
            qmpExecutionStatus = "Launching QEMU..."
            appendBootLog("Starting QEMUVirtualMachine...")
            try await qemu.start(launcher: runner, interface: bridge)
            appendBootLog("QMP connected cleanly.")
            qmpExecutionStatus = "QMP Connected"
            if let sharedURL {
                bridge.setSharedDirectoryURL(sharedURL, readOnly: false)
            }
            if let monitor = await qemu.monitor {
                appendBootLog("Sending QMP cont to start guest execution...")
                try await monitor.continueBoot()
                qmpExecutionStatus = "Running (cont sent)"
            }

            var updated = config
            updated.lastBootedAt = Date()
            try? save(updated)

            appendBootLog("\(config.name) VM is running.")
            vmState = .running
            showWorkspace = true
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard let self, self.vmState == .running, let qemu = self.qemuVM else { return }
                if !self.qmpExecutionStatus.contains("RESUME"), let monitor = await qemu.monitor {
                    try? await monitor.qemuResume()
                }
            }
        } catch {
            pollQEMULogFile()
            appendBootLog("Boot error: \(error.localizedDescription)")
            let extra = qemuRawOutputLines.suffix(3).joined(separator: " | ")
            cleanupSession()
            clearBootActiveMarker()
            vmState = .error(extra.isEmpty ? error.localizedDescription : "\(error.localizedDescription)\n[\(extra)]")
        }
    }

    func powerDown() async {
        guard vmState == .running, let qemuVM else { return }
        vmState = .stopping
        if let monitor = await qemuVM.monitor {
            try? await monitor.qemuPowerDown()
        }
    }

    func resetVM() async {
        guard vmState == .running, let qemuVM else { return }
        if let monitor = await qemuVM.monitor {
            appendBootLog("Sending QMP system_reset...")
            try? await monitor.qemuReset()
        }
    }

    func recordDisplayUpdate(_ display: CSDisplay) {
        displayFrameCount += 1
        let size = display.displaySize
        if size.width > 0 && size.height > 0 {
            let text = "\(Int(size.width))x\(Int(size.height))"
            if displayResolutionText != text {
                displayResolutionText = text
                appendBootLog("Display geometry updated: \(text)")
            }
        }
    }

    func sendSerialInput(_ text: String) {
        guard !text.isEmpty, let data = text.data(using: .utf8) else { return }
        spiceBridge?.sendSerialData(data)
    }

    func appendSerialText(_ rawChunk: String) {
        let cleaned = rawChunk.replacingOccurrences(
            of: "\u{001B}\\[[0-9;?]*[ -/]*[@-~]",
            with: "",
            options: .regularExpression
        )
        guard !cleaned.isEmpty else { return }
        serialConsoleText.append(cleaned)
        if serialConsoleText.count > 32_000 {
            serialConsoleText.removeFirst(serialConsoleText.count - 32_000)
        }
        parseAlpineSerialTelemetry(cleaned)
    }

    private func parseAlpineSerialTelemetry(_ chunk: String) {
        serialLineBuffer.append(chunk.replacingOccurrences(of: "\r", with: ""))
        while let newlineIdx = serialLineBuffer.firstIndex(of: "\n") {
            let line = String(serialLineBuffer[..<newlineIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            serialLineBuffer.removeSubrange(...newlineIdx)
            guard line.hasPrefix("[WINPAD_ALPINE] ") else { continue }
            let payload = String(line.dropFirst("[WINPAD_ALPINE] ".count))
            if payload.hasPrefix("PROGRESS ") {
                let rest = String(payload.dropFirst("PROGRESS ".count))
                let parts = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                if parts.count == 2, let pct = Int(parts[0]) {
                    let msg = String(parts[1])
                    alpineInstallProgress = WinPadAlpineInstallProgress(
                        percent: min(max(pct, 0), 100),
                        message: msg,
                        isCompleted: false,
                        errorMessage: nil
                    )
                    appendBootLog("Alpine Auto-Desktop (\(pct)%): \(msg)")
                }
            } else if payload.hasPrefix("ERROR ") {
                let errMsg = String(payload.dropFirst("ERROR ".count))
                alpineInstallProgress = WinPadAlpineInstallProgress(
                    percent: alpineInstallProgress?.percent ?? 0,
                    message: "Installation stopped",
                    isCompleted: false,
                    errorMessage: errMsg
                )
                appendBootLog("Alpine Auto-Desktop Error: \(errMsg)")
            } else if payload == "READY_FOR_DESKTOP" {
                alpineInstallProgress = WinPadAlpineInstallProgress(
                    percent: 100,
                    message: "XFCE Desktop ready — rebooting from NVMe...",
                    isCompleted: true,
                    errorMessage: nil
                )
                appendBootLog("Alpine Auto-Desktop ready! Switching VM boot directly to NVMe disk.")
                if var cfg = activeConfig {
                    cfg.alpineInstallCompleted = true
                    cfg.localISOFileName = nil
                    cfg.isoFileName = nil
                    cfg.isoBookmarkData = nil
                    try? save(cfg)
                }
                Task { @MainActor [weak self] in
                    guard let self, let monitor = await self.qemuVM?.monitor else { return }
                    try? monitor.ejectDrive("drive_seed", force: true)
                    try? monitor.ejectDrive("drive_iso", force: true)
                }
            }
        }
        if serialLineBuffer.count > 4096 {
            serialLineBuffer.removeFirst(serialLineBuffer.count - 4096)
        }
    }

    func relaunchActiveVM(jitManager: WinPadJITManager, transform: (inout WinPadVMConfig) -> Void) async {
        guard var cfg = activeConfig ?? vms.first else { return }
        transform(&cfg)
        try? save(cfg)
        if vmState == .running || qemuVM != nil {
            await forceStop()
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        await boot(config: cfg, jitManager: jitManager)
    }

    func forceStop() async {
        vmState = .stopping
        appendBootLog("Force stop requested by user.")
        if let monitor = await qemuVM?.monitor {
            try? await monitor.qemuQuit()
        }
        cleanupSession()
        lastJITManager?.markSessionStopped()
        clearBootActiveMarker()
        vmState = .stopped
        showWorkspace = false
    }

    func handleQEMUStopped(error: Error?) {
        stopQEMULogTailer()
        if let error {
            appendBootLog("QEMU stopped with error: \(error.localizedDescription)")
            let extra = qemuRawOutputLines.suffix(4).joined(separator: " | ")
            let detail = extra.isEmpty ? error.localizedDescription : "\(error.localizedDescription)\n[\(extra)]"
            vmState = .error(detail)
        } else {
            appendBootLog("QEMU exited cleanly.")
            vmState = .stopped
        }
        cleanupSession()
        lastJITManager?.markSessionStopped()
        clearBootActiveMarker()
        showWorkspace = false
    }

    func dismissUnexpectedExitReport() {
        lastUnexpectedExitReport = nil
    }

    func loadCombinedBootLog() -> String {
        var sections: [String] = []
        if let bootText = try? String(contentsOf: bootLogURL, encoding: .utf8), !bootText.isEmpty {
            sections.append("=== WinPad Boot Milestones ===\n\(bootText)")
        }
        if let qemuText = try? String(contentsOf: qemuOutputLogURL, encoding: .utf8), !qemuText.isEmpty {
            let clipped = qemuText.count > 24_000 ? String(qemuText.suffix(24_000)) : qemuText
            sections.append("=== QEMU / SPICE / swtpm Output ===\n\(clipped)")
        }
        return sections.isEmpty ? "No boot log recorded yet." : sections.joined(separator: "\n\n")
    }

    // MARK: - Helpers

    private func startQEMULogTailer() {
        qemuLogTailTask?.cancel()
        qemuLogReadOffset = 0
        qemuLogTailTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.pollQEMULogFile()
                try? await Task.sleep(nanoseconds: 900_000_000)
            }
        }
    }

    private func stopQEMULogTailer() {
        qemuLogTailTask?.cancel()
        qemuLogTailTask = nil
        pollQEMULogFile()
    }

    private func pollQEMULogFile() {
        guard let handle = try? FileHandle(forReadingFrom: qemuOutputLogURL) else { return }
        defer { try? handle.close() }
        do {
            let endOffset = try handle.seekToEnd()
            guard endOffset > qemuLogReadOffset else { return }
            try handle.seek(toOffset: qemuLogReadOffset)
            let data = try handle.readToEnd() ?? Data()
            qemuLogReadOffset = endOffset
            guard let chunk = String(data: data, encoding: .utf8), !chunk.isEmpty else { return }
            let lines = chunk
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { return }
            for line in lines {
                if line.contains("event = RESUME") || line.contains("\"RESUME\"") {
                    qmpExecutionStatus = "Running (QMP RESUME)"
                } else if line.contains("event = STOP") {
                    qmpExecutionStatus = "Paused (QMP STOP)"
                } else if line.contains("event = RESET") {
                    qmpExecutionStatus = "Guest Resetting"
                } else if line.localizedCaseInsensitiveContains("qemu_init returned 0") {
                    qmpExecutionStatus = "QEMU Initialized"
                } else if line.localizedCaseInsensitiveContains("error")
                    || line.localizedCaseInsensitiveContains("fatal")
                    || line.localizedCaseInsensitiveContains("mprotect") {
                    appendBootLog("QEMU: \(line)")
                }
            }
            qemuRawOutputLines.append(contentsOf: lines)
            if qemuRawOutputLines.count > 200 {
                qemuRawOutputLines.removeFirst(qemuRawOutputLines.count - 200)
            }
        } catch {
            // Ignore transient file read errors while QEMULogging writes.
        }
    }

    private func cleanupSession() {
        stopQEMULogTailer()
        spiceBridge?.disconnect()
        spiceBridge = nil
        qemuVM = nil
        swtpmRunner = nil
        activeDisplay = nil
        activeInput = nil
        dynamicResolutionSupported = false
        bootStartedAt = nil
        activeSessionUsesTCI = false
        displayFrameCount = 0
        displayResolutionText = "Idle"
        qmpExecutionStatus = "Stopped"
        alpineInstallProgress = nil
        serialLineBuffer = ""
        for sock in activeSocketURLs {
            try? FileManager.default.removeItem(at: sock)
        }
        activeSocketURLs.removeAll()
        for url in activeScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        activeScopedURLs.removeAll()
    }

    private func startBootLog(for config: WinPadVMConfig) {
        try? FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let header = "[\(ISO8601DateFormatter().string(from: Date()))] Starting VM '\(config.name)' (\(config.id.uuidString))\n"
        try? header.data(using: .utf8)?.write(to: bootLogURL, options: .atomic)
        try? Data().write(to: qemuOutputLogURL, options: .atomic)
        try? header.data(using: .utf8)?.write(to: bootActiveMarkerURL, options: .atomic)
    }

    private func appendBootLog(_ line: String) {
        let entry = "[\(ISO8601DateFormatter().string(from: Date()))] \(line)\n"
        vmConsoleLogs.append(line)
        if vmConsoleLogs.count > 300 {
            vmConsoleLogs.removeFirst(vmConsoleLogs.count - 300)
        }
        guard let data = entry.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: bootLogURL.path),
           let handle = try? FileHandle(forWritingTo: bootLogURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.synchronize()
            try? handle.close()
        } else {
            try? data.write(to: bootLogURL, options: .atomic)
        }
    }

    private func clearBootActiveMarker() {
        try? FileManager.default.removeItem(at: bootActiveMarkerURL)
    }

    private static func readTailSnippet(bootURL: URL, qemuURL: URL, maxLines: Int) -> String {
        var lines: [String] = []
        if let txt = try? String(contentsOf: bootURL, encoding: .utf8) {
            lines.append(contentsOf: txt.split(separator: "\n").suffix(maxLines).map(String.init))
        }
        if let qtxt = try? String(contentsOf: qemuURL, encoding: .utf8) {
            let qLines = qtxt.split(separator: "\n").suffix(3).map(String.init)
            if !qLines.isEmpty {
                lines.append("QEMU: " + qLines.joined(separator: " | "))
            }
        }
        return lines.joined(separator: "\n")
    }

    private func resolveISOURL(for config: WinPadVMConfig) throws -> URL? {
        if let localName = config.localISOFileName, !localName.isEmpty {
            let localURL = localISOURL(for: localName)
            guard FileManager.default.fileExists(atPath: localURL.path) else {
                throw NSError(domain: "com.winpad.app.vm", code: 12, userInfo: [
                    NSLocalizedDescriptionKey: "Downloaded ISO '\(localName)' was not found. Re-download it from Get OS."
                ])
            }
            return localURL
        }
        return try resolveBookmark(config.isoBookmarkData, verifyExists: true)
    }

    private func resolveBookmark(_ data: Data?, verifyExists: Bool) throws -> URL? {
        guard let data else { return nil }
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        if url.startAccessingSecurityScopedResource() {
            activeScopedURLs.append(url)
        }
        if verifyExists && !FileManager.default.fileExists(atPath: url.path) {
            throw NSError(domain: "com.winpad.app.vm", code: 11, userInfo: [
                NSLocalizedDescriptionKey: "Attached ISO file could not be read at '\(url.lastPathComponent)'. Re-select it in PC Settings."
            ])
        }
        return url
    }

    private func qemuShareURL() -> URL? {
        Bundle.main.url(forResource: "qemu", withExtension: nil)
    }

    private func ensureEFIVars(for config: WinPadVMConfig) throws {
        let dest = efiVarsURL(for: config.id)
        let flavorURL = efiVarsFlavorURL(for: config.id)
        let expectedFlavor = config.secureBootEnabled ? "secure" : "standard"
        let fm = FileManager.default

        if fm.fileExists(atPath: dest.path) {
            let existingFlavor = try? String(contentsOf: flavorURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.isValidQCOW2(at: dest) {
                if existingFlavor == expectedFlavor {
                    return
                }
                if existingFlavor == nil && config.lastBootedAt != nil {
                    try? expectedFlavor.data(using: .utf8)?.write(to: flavorURL, options: .atomic)
                    return
                }
                appendBootLog("Refreshing NVRAM vars template for '\(expectedFlavor)' Secure Boot profile.")
            } else {
                appendBootLog("Detected damaged NVRAM template (non-QCOW2 header); restoring clean UEFI vars.")
            }
            try? fm.removeItem(at: dest)
        }

        guard let share = qemuShareURL() else {
            throw NSError(domain: "com.winpad.app.vm", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Missing QEMU UEFI firmware folder in app bundle."
            ])
        }
        let secureVars = share.appendingPathComponent("edk2-arm-secure-vars.fd")
        let stdVars = share.appendingPathComponent("edk2-arm-vars.fd")
        let template = (config.secureBootEnabled && fm.fileExists(atPath: secureVars.path))
            ? secureVars : stdVars
        guard fm.fileExists(atPath: template.path) else {
            throw NSError(domain: "com.winpad.app.vm", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Missing \(template.lastPathComponent) in QEMU resources."
            ])
        }
        try fm.copyItem(at: template, to: dest)
        try? expectedFlavor.data(using: .utf8)?.write(to: flavorURL, options: .atomic)
    }

    private static func isValidQCOW2(at url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              size.intValue >= 65536,
              let fh = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? fh.close() }
        let header = (try? fh.read(upToCount: 4)) ?? Data()
        return header == Data([0x51, 0x46, 0x49, 0xFB])
    }

    private func startSWTPM(socket: URL, dataURL: URL, workingDir: URL) async throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: dataURL.path) {
            fm.createFile(atPath: dataURL.path, contents: nil)
        }
        let runner = WinPadQEMURunner(
            kind: .swtpm,
            arguments: [
                "--ctrl", "type=unixio,path=\(socket.lastPathComponent),terminate",
                "--tpmstate", "backend-uri=file://\(dataURL.path)",
                "--tpm2"
            ],
            workingDirectory: workingDir,
            environment: [:]
        )
        self.swtpmRunner = runner

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            runner.startStandalone { err in
                if let err {
                    cont.resume(throwing: err)
                } else {
                    cont.resume()
                }
            }
        }

        for _ in 0..<25 {
            if runner.hasExited {
                throw NSError(domain: "com.winpad.app.tpm", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: runner.lastErrorLine ?? "swtpm exited unexpectedly."
                ])
            }
            if fm.fileExists(atPath: socket.path) {
                return
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        throw NSError(domain: "com.winpad.app.tpm", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "Timed out waiting for TPM 2.0 socket."
        ])
    }

    private func sanitizedVMName(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(.whitespaces)
        let cleaned = raw.components(separatedBy: allowed.inverted).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "WinPadVM" : cleaned
    }

    private func buildQEMUArguments(
        config: WinPadVMConfig,
        effectiveRAMMB: Int,
        tbSizeMB: Int,
        useTCI: Bool,
        qemuResourceDir: URL,
        spiceSocketName: String,
        swtpmSocketName: String,
        isoURL: URL?,
        seedISOURL: URL?
    ) -> [String] {
        let secureCode = qemuResourceDir.appendingPathComponent("edk2-aarch64-secure-code.fd")
        let stdCode = qemuResourceDir.appendingPathComponent("edk2-aarch64-code.fd")
        let uefiCode = (config.secureBootEnabled && FileManager.default.fileExists(atPath: secureCode.path))
            ? secureCode : stdCode

        let preferNVMeFirst = (config.osKind == .linuxAlpine && config.alpineAutoInstallDesktop)
        let nvmeBootIndex = preferNVMeFirst ? 0 : 1
        let isoBootIndex = preferNVMeFirst ? 1 : 0

        var args: [String] = [
            "-L", qemuResourceDir.path,
            "-S",
            "-spice", "unix=on,addr=\(spiceSocketName),disable-ticketing=on,image-compression=off,playback-compression=off,streaming-video=off,gl=off",
            "-chardev", "spiceport,name=org.qemu.monitor.qmp.0,id=org.qemu.monitor.qmp",
            "-mon", "chardev=org.qemu.monitor.qmp,mode=control",
            "-nodefaults",
            "-vga", "none",
            "-device", config.displayAdapter.rawValue,
            "-cpu", "cortex-a72",
            "-smp", "cpus=\(config.cpuCores),sockets=1,cores=\(config.cpuCores),threads=1",
            "-machine", "virt,virtualization=on,gic-version=3",
            "-accel", useTCI ? "tcg,tb-size=\(tbSizeMB)" : "tcg,tb-size=\(tbSizeMB),split-wx=on",
            "-drive", "if=pflash,format=raw,unit=0,file.filename=\(uefiCode.path),file.locking=off,readonly=on",
            "-drive", "if=pflash,unit=1,file.filename=\(efiVarsURL(for: config.id).path),file.locking=off",
            "-m", "\(effectiveRAMMB)",
            "-chardev", "spiceport,id=term0,name=com.utmapp.terminal.0",
            "-serial", "chardev:term0",
            "-device", "nec-usb-xhci,id=usb-bus",
            "-device", "usb-tablet,bus=usb-bus.0",
            "-device", "usb-mouse,bus=usb-bus.0",
            "-device", "usb-kbd,bus=usb-bus.0",
            "-device", "virtio-net-pci,netdev=net0",
            "-netdev", "user,id=net0",
            "-device", "nvme,drive=drive_sys,serial=WINPAD01,bootindex=\(nvmeBootIndex)",
            "-drive", "if=none,media=disk,id=drive_sys,file.filename=\(diskURL(for: config.id).path),file.locking=off",
            "-device", "virtio-serial",
            "-device", "virtserialport,chardev=org.qemu.guest_agent,name=org.qemu.guest_agent.0",
            "-chardev", "spiceport,name=org.qemu.guest_agent.0,id=org.qemu.guest_agent",
            "-device", "virtserialport,chardev=vdagent,name=com.redhat.spice.0",
            "-chardev", "spicevmc,id=vdagent,debug=0,name=vdagent",
            "-device", "virtserialport,chardev=charchannel1,id=channel1,name=org.spice-space.webdav.0",
            "-chardev", "spiceport,name=org.spice-space.webdav.0,id=charchannel1",
            "-name", sanitizedVMName(config.name),
            "-uuid", config.id.uuidString,
            "-rtc", "base=localtime",
            "-device", "virtio-rng-pci"
        ]

        if config.audioEnabled {
            args += [
                "-audiodev", "spice,id=audio0",
                "-device", "intel-hda",
                "-device", "hda-duplex,audiodev=audio0"
            ]
        } else {
            args += ["-audio", "none"]
        }

        if let isoURL {
            args += [
                "-device", "usb-storage,drive=drive_iso,removable=true,bootindex=\(isoBootIndex),bus=usb-bus.0",
                "-drive", "if=none,media=cdrom,id=drive_iso,file.filename=\(isoURL.path),file.locking=off,readonly=on"
            ]
        }

        if let seedISOURL {
            args += [
                "-device", "usb-storage,drive=drive_seed,removable=true,bus=usb-bus.0",
                "-drive", "if=none,media=cdrom,id=drive_seed,file.filename=\(seedISOURL.path),file.locking=off,readonly=on"
            ]
        }

        if config.tpmEnabled {
            args += [
                "-chardev", "socket,id=chrtpm0,path=\(swtpmSocketName)",
                "-tpmdev", "emulator,id=tpm0,chardev=chrtpm0",
                "-device", "tpm-crb-device,tpmdev=tpm0"
            ]
        }

        return args
    }

    // MARK: - Delegate Proxy

    private final class VMDelegateProxy: NSObject, QEMUVirtualMachineDelegate, WinPadSpiceDisplayDelegate {
        weak var store: WinPadStore?
        init(store: WinPadStore) { self.store = store }

        func qemuVMDidStart(_ qemuVM: QEMUVirtualMachine) {}
        func qemuVMWillStop(_ qemuVM: QEMUVirtualMachine) {}
        func qemuVM(_ qemuVM: QEMUVirtualMachine, didCreatePttyDevice path: String, label: String) {}

        func qemuVMDidStop(_ qemuVM: QEMUVirtualMachine) {
            Task { @MainActor in
                store?.handleQEMUStopped(error: nil)
            }
        }

        func qemuVM(_ qemuVM: QEMUVirtualMachine, didError error: any Error) {
            Task { @MainActor in
                store?.handleQEMUStopped(error: error)
            }
        }

        func spiceBridgeDidCreateDisplay(_ display: CSDisplay) {
            Task { @MainActor in
                store?.activeDisplay = display
                store?.recordDisplayUpdate(display)
            }
        }

        func spiceBridgeDidUpdateDisplay(_ display: CSDisplay) {
            Task { @MainActor in
                store?.recordDisplayUpdate(display)
            }
        }

        func spiceBridgeDidDestroyDisplay(_ display: CSDisplay) {
            Task { @MainActor in
                if store?.activeDisplay === display { store?.activeDisplay = nil }
            }
        }

        func spiceBridgeDidCreateInput(_ input: CSInput) {
            Task { @MainActor in store?.activeInput = input }
        }

        func spiceBridgeDidDestroyInput(_ input: CSInput) {
            Task { @MainActor in
                if store?.activeInput === input { store?.activeInput = nil }
            }
        }

        func spiceBridgeDidChangeDynamicResolution(_ supported: Bool) {
            Task { @MainActor in store?.dynamicResolutionSupported = supported }
        }

        func spiceBridgeDidReceiveSerialText(_ text: String) {
            Task { @MainActor in store?.appendSerialText(text) }
        }

        func spiceBridgeDidDisconnect() {
            Task { @MainActor in
                if store?.vmState == .running {
                    store?.handleQEMUStopped(error: nil)
                }
            }
        }
    }
}
