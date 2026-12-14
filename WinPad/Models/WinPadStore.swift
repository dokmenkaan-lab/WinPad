import Foundation
import QEMUKit
import QEMUKitInternal
import CocoaSpiceNoUsb

@MainActor
final class WinPadStore: ObservableObject {
    @Published private(set) var vms: [WinPadVMConfig] = []
    @Published var activeVMID: UUID?
    @Published var vmState: WinPadVMState = .stopped
    @Published private(set) var activeDisplay: CSDisplay?
    @Published private(set) var activeInput: CSInput?
    @Published private(set) var dynamicResolutionSupported: Bool = false
    @Published private(set) var vmConsoleLogs: [String] = []
    @Published var showWorkspace: Bool = false

    private var qemuVM: QEMUVirtualMachine?
    private var swtpmRunner: WinPadQEMURunner?
    private var spiceBridge: WinPadSpiceBridge?
    private var delegateProxy: VMDelegateProxy?
    private var activeScopedURLs: [URL] = []

    var rootDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("WinPadVMs", isDirectory: true)
    }

    init() {
        try? FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        loadAll()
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
        let sizeMiB = UInt(config.diskSizeGB) * 1024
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
        try ensureEFIVars(for: config)
    }

    func attachISO(url: URL, to configID: UUID) throws {
        guard var cfg = vms.first(where: { $0.id == configID }) else { return }
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        cfg.isoFileName = url.lastPathComponent
        cfg.isoBookmarkData = bookmark
        try save(cfg)
    }

    func detachISO(from configID: UUID) throws {
        guard var cfg = vms.first(where: { $0.id == configID }) else { return }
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
        guard case .stopped = vmState else {
            if case .error = vmState {
                vmState = .stopped
            } else {
                return
            }
        }

        activeVMID = config.id
        vmConsoleLogs.removeAll()
        vmState = .preparing("Initializing JIT...")

        do {
            try ensureEFIVars(for: config)
            try await jitManager.acquireJITBeforeQEMUBoot { [weak self] msg in
                self?.vmState = .preparing(msg)
            }

            let sockDir = FileManager.default.temporaryDirectory
            let spiceSocket = sockDir.appendingPathComponent("winpad-spice-\(config.id.uuidString.prefix(8)).sock")
            let swtpmSocket = sockDir.appendingPathComponent("winpad-tpm-\(config.id.uuidString.prefix(8)).sock")
            try? FileManager.default.removeItem(at: spiceSocket)
            try? FileManager.default.removeItem(at: swtpmSocket)

            if config.tpmEnabled {
                vmState = .preparing("Starting TPM 2.0 (swtpm)...")
                try await startSWTPM(socket: swtpmSocket, dataURL: tpmDataURL(for: config.id), workingDir: sockDir)
            }

            vmState = .preparing("Booting QEMU ARM64...")

            let isoURL = try resolveBookmark(config.isoBookmarkData)
            let sharedURL = try resolveBookmark(config.sharedFolderBookmarkData)

            guard let qemuResourceDir = qemuShareURL() else {
                throw NSError(domain: "com.winpad.app.vm", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Bundled QEMU UEFI firmware resources were not found."
                ])
            }

            let argv = buildQEMUArguments(
                config: config,
                qemuResourceDir: qemuResourceDir,
                spiceSocketName: spiceSocket.lastPathComponent,
                swtpmSocketName: swtpmSocket.lastPathComponent,
                isoURL: isoURL
            )

            let bridge = WinPadSpiceBridge(
                socketURL: spiceSocket,
                audioEnabled: config.audioEnabled,
                clipboardEnabled: config.clipboardEnabled
            )
            try bridge.prepareClient()

            let proxy = VMDelegateProxy(store: self)
            bridge.displayDelegate = proxy

            let runner = WinPadQEMURunner(
                kind: .qemuAarch64,
                arguments: argv,
                workingDirectory: sockDir,
                environment: ["ANGLE_DEFAULT_PLATFORM": "metal"]
            )

            let qemu = QEMUVirtualMachine()
            await qemu.setDelegate(proxy)

            self.spiceBridge = bridge
            self.delegateProxy = proxy
            self.qemuVM = qemu

            try await qemu.start(launcher: runner, interface: bridge)
            if let sharedURL {
                bridge.setSharedDirectoryURL(sharedURL, readOnly: false)
            }
            if let monitor = await qemu.monitor {
                try await monitor.continueBoot()
            }

            var updated = config
            updated.lastBootedAt = Date()
            try? save(updated)

            vmState = .running
            showWorkspace = true
        } catch {
            cleanupSession()
            vmState = .error(error.localizedDescription)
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
            try? await monitor.qemuReset()
        }
    }

    func forceStop() async {
        vmState = .stopping
        if let monitor = await qemuVM?.monitor {
            try? await monitor.qemuQuit()
        }
        cleanupSession()
        vmState = .stopped
        showWorkspace = false
    }

    func handleQEMUStopped(error: Error?) {
        cleanupSession()
        if let error {
            vmState = .error(error.localizedDescription)
        } else {
            vmState = .stopped
        }
        showWorkspace = false
    }

    // MARK: - Helpers

    private func cleanupSession() {
        spiceBridge?.disconnect()
        spiceBridge = nil
        qemuVM = nil
        swtpmRunner = nil
        activeDisplay = nil
        activeInput = nil
        dynamicResolutionSupported = false
        for url in activeScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        activeScopedURLs.removeAll()
    }

    private func resolveBookmark(_ data: Data?) throws -> URL? {
        guard let data else { return nil }
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        if url.startAccessingSecurityScopedResource() {
            activeScopedURLs.append(url)
        }
        return url
    }

    private func qemuShareURL() -> URL? {
        Bundle.main.url(forResource: "qemu", withExtension: nil)
    }

    private func ensureEFIVars(for config: WinPadVMConfig) throws {
        let dest = efiVarsURL(for: config.id)
        if FileManager.default.fileExists(atPath: dest.path) {
            return
        }
        guard let share = qemuShareURL() else {
            throw NSError(domain: "com.winpad.app.vm", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Missing QEMU UEFI firmware folder in app bundle."
            ])
        }
        let template = share.appendingPathComponent("edk2-arm-vars.fd")
        guard FileManager.default.fileExists(atPath: template.path) else {
            throw NSError(domain: "com.winpad.app.vm", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Missing edk2-arm-vars.fd in QEMU resources."
            ])
        }
        try FileManager.default.copyItem(at: template, to: dest)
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

    private func buildQEMUArguments(
        config: WinPadVMConfig,
        qemuResourceDir: URL,
        spiceSocketName: String,
        swtpmSocketName: String,
        isoURL: URL?
    ) -> [String] {
        let secureCode = qemuResourceDir.appendingPathComponent("edk2-aarch64-secure-code.fd")
        let stdCode = qemuResourceDir.appendingPathComponent("edk2-aarch64-code.fd")
        let uefiCode = (config.secureBootEnabled && FileManager.default.fileExists(atPath: secureCode.path))
            ? secureCode : stdCode

        var args: [String] = [
            "-L", qemuResourceDir.path,
            "-S",
            "-spice", "unix=on,addr=\(spiceSocketName),disable-ticketing=on,image-compression=off,playback-compression=off,streaming-video=off,gl=off",
            "-chardev", "spiceport,name=org.qemu.monitor.qmp.0,id=org.qemu.monitor.qmp",
            "-mon", "chardev=org.qemu.monitor.qmp,mode=control",
            "-nodefaults",
            "-vga", "none",
            "-device", "virtio-ramfb",
            "-cpu", "cortex-a72",
            "-smp", "cpus=\(config.cpuCores),sockets=1,cores=\(config.cpuCores),threads=1",
            "-machine", "virt,virtualization=on,gic-version=3",
            "-accel", "tcg,tb-size=128,split-wx=on",
            "-drive", "if=pflash,format=raw,unit=0,file.filename=\(uefiCode.path),file.locking=off,readonly=on",
            "-drive", "if=pflash,unit=1,file.filename=\(efiVarsURL(for: config.id).path),file.locking=off",
            "-m", "\(config.ramMB)",
            "-device", "nec-usb-xhci,id=usb-bus",
            "-device", "usb-tablet,bus=usb-bus.0",
            "-device", "usb-mouse,bus=usb-bus.0",
            "-device", "usb-kbd,bus=usb-bus.0",
            "-device", "virtio-net-pci,netdev=net0",
            "-netdev", "user,id=net0",
            "-device", "nvme,drive=drive_sys,serial=WINPAD01,bootindex=1",
            "-drive", "if=none,media=disk,id=drive_sys,file.filename=\(diskURL(for: config.id).path),discard=unmap,detect-zeroes=unmap,file.locking=off",
            "-device", "virtio-serial",
            "-device", "virtserialport,chardev=vdagent,name=com.redhat.spice.0",
            "-chardev", "spicevmc,id=vdagent,debug=0,name=vdagent",
            "-device", "virtserialport,chardev=charchannel1,id=channel1,name=org.spice-space.webdav.0",
            "-chardev", "spiceport,name=org.spice-space.webdav.0,id=charchannel1",
            "-name", config.name.isEmpty ? "WinPadVM" : config.name,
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
        }

        if let isoURL {
            args += [
                "-device", "usb-storage,drive=drive_iso,removable=true,bootindex=0,bus=usb-bus.0",
                "-drive", "if=none,media=cdrom,id=drive_iso,file.filename=\(isoURL.path),file.locking=off,readonly=on"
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
            Task { @MainActor in store?.activeDisplay = display }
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

        func spiceBridgeDidDisconnect() {
            Task { @MainActor in
                if store?.vmState == .running {
                    store?.handleQEMUStopped(error: nil)
                }
            }
        }
    }
}
