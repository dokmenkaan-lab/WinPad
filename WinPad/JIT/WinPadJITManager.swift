import Foundation
import Darwin
import Network
import UIKit

enum WinPadJITMethod: String, CaseIterable, Codable, Identifiable {
    case builtIn = "built_in"
    case stikDebug = "stikdebug"
    case none = "none"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .builtIn: return "Built-In WinPad JIT (StikJIT)"
        case .stikDebug: return "External StikDebug App"
        case .none: return "Safe TCI Engine (No JIT)"
        }
    }

    var subtitle: String {
        switch self {
        case .builtIn: return "Uses WinPad's embedded helper + imported pairing file + LocalDevVPN."
        case .stikDebug: return "Hands off to external StikDebug app with legacy.js TXM script."
        case .none: return "Uses qemu-aarch64-tci threaded interpreter — boots without LocalDevVPN, pairing files, or TXM JIT."
        }
    }
}

enum WinPadTunnelStatus: Equatable {
    case unknown
    case checking
    case reachable
    case unreachable(String)
}

@MainActor
final class WinPadJITManager: ObservableObject {
    @Published var method: WinPadJITMethod {
        didSet { UserDefaults.standard.set(method.rawValue, forKey: Self.methodKey) }
    }
    @Published var forceScript: Bool {
        didSet { UserDefaults.standard.set(forceScript, forKey: Self.forceScriptKey) }
    }
    @Published private(set) var hasPairingFile: Bool = false
    @Published private(set) var hasGetTaskAllow: Bool = false
    @Published private(set) var isJITCurrentlyActive: Bool = false
    @Published private(set) var lastSessionBlessedJIT: Bool = false
    @Published private(set) var lastBackgroundJITError: String?
    @Published private(set) var isRunningInLiveContainer: Bool = false
    @Published private(set) var ddiMounted: Bool?
    @Published private(set) var txmPresent: Bool?
    @Published private(set) var tunnelStatus: WinPadTunnelStatus = .unknown
    @Published private(set) var isWorking: Bool = false
    @Published private(set) var lastStatusMessage: String = "Ready to check environment."
    @Published private(set) var logs: [String] = []

    private static let methodKey = "WinPad.JITMethod"
    private static let forceScriptKey = "WinPad.ForceJITScript"

    var pairingFileURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("StikJIT", isDirectory: true)
            .appendingPathComponent("pairingFile.plist")
    }

    init() {
        let savedMethod = UserDefaults.standard.string(forKey: Self.methodKey)
            .flatMap(WinPadJITMethod.init(rawValue:)) ?? .builtIn
        self.method = savedMethod
        if UserDefaults.standard.object(forKey: Self.forceScriptKey) != nil {
            self.forceScript = UserDefaults.standard.bool(forKey: Self.forceScriptKey)
        } else {
            self.forceScript = Self.detectHardwareTXM() == true
        }
        self.txmPresent = Self.detectHardwareTXM()
        refreshStatus()
    }

    func markSessionStopped() {
        lastSessionBlessedJIT = false
        lastBackgroundJITError = nil
        refreshStatus()
    }

    func refreshStatus() {
        hasGetTaskAllow = winpad_has_get_task_allow()
        hasPairingFile = FileManager.default.fileExists(atPath: pairingFileURL.path)
        isRunningInLiveContainer = getenv("LC_HOME_PATH") != nil
        if winpad_is_traced() || lastSessionBlessedJIT {
            isJITCurrentlyActive = true
        } else if txmPresent == false && !forceScript {
            isJITCurrentlyActive = winpad_is_cs_debugged()
        } else {
            isJITCurrentlyActive = false
        }
    }

    static func detectHardwareTXM() -> Bool? {
        #if targetEnvironment(simulator)
        return false
        #else
        var systemInfo = utsname()
        guard uname(&systemInfo) == 0 else { return nil }
        let machineSize = MemoryLayout.size(ofValue: systemInfo.machine)
        let hardware = withUnsafePointer(to: &systemInfo.machine) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: machineSize) {
                String(cString: $0)
            }
        }
        let osVersion = ProcessInfo.processInfo.operatingSystemVersion
        if osVersion.majorVersion >= 27 {
            if hardware == "iPad8,11" || hardware == "iPad8,12" {
                return false
            }
            if hardware.hasPrefix("iPad") || hardware.hasPrefix("iPhone") {
                return true
            }
        } else if osVersion.majorVersion == 26 {
            func parsePair(_ prefix: String) -> (Int, Int)? {
                guard hardware.hasPrefix(prefix) else { return nil }
                let parts = hardware.dropFirst(prefix.count).split(separator: ",")
                guard parts.count == 2, let major = Int(parts[0]), let minor = Int(parts[1]) else { return nil }
                return (major, minor)
            }
            if let pair = parsePair("iPad"), pair >= (14, 5) { return true }
            if let pair = parsePair("iPhone"), pair >= (14, 2) { return true }
        }
        return nil
        #endif
    }

    func appendLog(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        logs.append(trimmed)
        if logs.count > 200 {
            logs.removeFirst(logs.count - 200)
        }
    }

    func clearLogs() {
        logs.removeAll()
    }

    func importPairingFile(from pickedURL: URL) throws {
        let accessing = pickedURL.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                pickedURL.stopAccessingSecurityScopedResource()
            }
        }
        let data = try Data(contentsOf: pickedURL)
        guard !data.isEmpty else {
            throw NSError(domain: "com.winpad.app.jit", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Selected pairing file is empty."
            ])
        }
        let dir = pairingFileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: pairingFileURL, options: .atomic)
        refreshStatus()
        ddiMounted = nil
        lastStatusMessage = "Pairing file imported."
        appendLog("Imported pairing file (\(data.count) bytes).")
    }

    private final class ProbeGate: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private let onFinish: (Bool) -> Void

        init(_ onFinish: @escaping (Bool) -> Void) {
            self.onFinish = onFinish
        }

        func resolve(_ ok: Bool) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            lock.unlock()
            onFinish(ok)
        }
    }

    func checkLoopbackTunnel() async {
        tunnelStatus = .checking
        async let tcpOK = Self.probeTCP(host: "10.7.0.1", port: 49152, timeout: 1.5)
        async let bonjourOK = Self.probeRemotePairingBonjour(timeout: 1.5)
        let (tcpReachable, bonjourReachable) = await (tcpOK, bonjourOK)
        if tcpReachable || bonjourReachable {
            tunnelStatus = .reachable
            appendLog("LocalDevVPN / Remote Pairing endpoint reachable.")
        } else {
            tunnelStatus = .unreachable("LocalDevVPN endpoint not detected — turn on LocalDevVPN before booting.")
            appendLog("Remote Pairing not detected on 10.7.0.1:49152 or Bonjour (is LocalDevVPN ON?).")
        }
    }

    private static func probeRemotePairingBonjour(timeout: TimeInterval) async -> Bool {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "com.winpad.app.bonjourprobe")
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let browser = NWBrowser(for: .bonjour(type: "_remotepairing._tcp", domain: "local."), using: params)
            let gate = ProbeGate { ok in
                browser.cancel()
                continuation.resume(returning: ok)
            }

            browser.browseResultsChangedHandler = { results, _ in
                if !results.isEmpty {
                    gate.resolve(true)
                }
            }
            browser.stateUpdateHandler = { state in
                if case .failed = state {
                    gate.resolve(false)
                }
            }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                gate.resolve(false)
            }
        }
    }

    func probeTXMIfNeeded() async {
        if txmPresent == nil, let hw = Self.detectHardwareTXM() {
            txmPresent = hw
            refreshStatus()
            return
        }
        guard txmPresent == nil, !isRunningInLiveContainer else { return }
        let req = WinPadJITIPC.Request(operation: .probeTXM)
        if let reply = await invokeHelper(request: req, timeout: 10) {
            if let txm = reply.txmPresent {
                txmPresent = txm
                refreshStatus()
            }
        }
    }

    func prepareDevice() async {
        refreshStatus()
        guard !isRunningInLiveContainer else {
            lastStatusMessage = "Built-In JIT is unavailable inside LiveContainer. Switch JIT Method to External StikDebug."
            appendLog(lastStatusMessage)
            return
        }
        guard hasGetTaskAllow else {
            lastStatusMessage = "Missing get-task-allow entitlement. Reinstall via AltStore."
            appendLog(lastStatusMessage)
            return
        }
        guard let pairingData = try? Data(contentsOf: pairingFileURL) else {
            lastStatusMessage = "Import a pairing file first."
            appendLog(lastStatusMessage)
            return
        }

        isWorking = true
        lastStatusMessage = "Preparing DDI and checking device..."
        appendLog("Starting Built-In JIT device preparation...")

        let request = WinPadJITIPC.Request(
            operation: .prepare,
            pairingData: pairingData,
            targetPID: nil,
            forceScript: forceScript
        )

        let reply = await invokeHelper(request: request, timeout: 180)
        isWorking = false

        if let reply {
            reply.transcript.forEach { appendLog($0) }
            if let ddi = reply.ddiMounted { ddiMounted = ddi }
            if let txm = reply.txmPresent { txmPresent = txm }
            lastStatusMessage = reply.detail
            if reply.outcome == .succeeded {
                tunnelStatus = .reachable
            } else if reply.outcome == .unreachable {
                tunnelStatus = .unreachable(reply.detail)
            }
        }
    }

    func resetDDICache() async {
        isWorking = true
        lastStatusMessage = "Clearing cached DDI..."
        let request = WinPadJITIPC.Request(operation: .resetDDI)
        let reply = await invokeHelper(request: request, timeout: 20)
        isWorking = false
        if let reply {
            reply.transcript.forEach { appendLog($0) }
            ddiMounted = reply.ddiMounted
            lastStatusMessage = reply.detail
        }
    }

    @MainActor
    private final class HelperRunState {
        var reply: WinPadJITIPC.Reply?
        var finished: Bool = false
    }

    /// Ensures debugger / JIT state is ready right before `qemu_init` allocates TCG buffers.
    func acquireJITBeforeQEMUBoot(onProgress: @escaping (String) -> Void) async throws {
        lastBackgroundJITError = nil
        refreshStatus()

        if isJITCurrentlyActive {
            appendLog("JIT already active for this boot.")
            return
        }

        switch method {
        case .none:
            appendLog("Safe TCI Engine selected — running without JIT.")
            lastSessionBlessedJIT = false
            return

        case .stikDebug:
            await probeTXMIfNeeded()
            guard let bundleId = Bundle.main.bundleIdentifier else {
                throw NSError(domain: "com.winpad.app.jit", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Missing bundle identifier."
                ])
            }
            var comps = URLComponents()
            comps.scheme = "stikdebug"
            comps.host = "enable-jit"
            var items = [
                URLQueryItem(name: "bundle-id", value: bundleId),
                URLQueryItem(name: "pid", value: String(getpid()))
            ]
            if txmPresent != false || forceScript {
                items.append(URLQueryItem(name: "script-name", value: "legacy.js"))
            }
            comps.queryItems = items
            guard let url = comps.url else { return }
            onProgress("Opening StikDebug to attach JIT...")
            let opened = await UIApplication.shared.open(url)
            if !opened {
                throw NSError(domain: "com.winpad.app.jit", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "Could not open StikDebug. Switch JIT Method to Built-In WinPad JIT or Safe TCI Engine."
                ])
            }
            let expectsScript = (txmPresent != false || forceScript)
            let deadline = Date().addingTimeInterval(25)
            while Date() < deadline {
                if winpad_is_traced() {
                    if !expectsScript {
                        // Allow quick attach+detach without script to finish cleanly before QEMU starts.
                        try await Task.sleep(nanoseconds: 250_000_000)
                        if !winpad_is_traced() && winpad_is_cs_debugged() {
                            refreshStatus()
                            return
                        }
                    } else {
                        lastSessionBlessedJIT = true
                        refreshStatus()
                        return
                    }
                } else if !expectsScript && winpad_is_cs_debugged() {
                    refreshStatus()
                    return
                }
                try await Task.sleep(nanoseconds: 80_000_000)
            }
            throw NSError(domain: "com.winpad.app.jit", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Timed out waiting for StikDebug to attach."
            ])

        case .builtIn:
            guard !isRunningInLiveContainer else {
                throw NSError(domain: "com.winpad.app.jit", code: 9, userInfo: [
                    NSLocalizedDescriptionKey: "Built-In WinPad JIT cannot run inside LiveContainer. Switch JIT Method to External StikDebug in JIT Center."
                ])
            }
            guard hasGetTaskAllow else {
                throw NSError(domain: "com.winpad.app.jit", code: 5, userInfo: [
                    NSLocalizedDescriptionKey: "WinPad lacks get-task-allow. Sideload with AltStore so debugging is permitted."
                ])
            }
            guard let pairingData = try? Data(contentsOf: pairingFileURL) else {
                throw NSError(domain: "com.winpad.app.jit", code: 6, userInfo: [
                    NSLocalizedDescriptionKey: "No pairing file imported. Open Built-In JIT Center and import your .mobiledevicepairing file."
                ])
            }

            onProgress("Detecting device TXM & attaching Built-In JIT...")
            await probeTXMIfNeeded()
            refreshStatus()
            if isJITCurrentlyActive {
                appendLog("JIT already active (non-TXM CS_DEBUGGED).")
                return
            }

            appendLog("Launching WinPadJITHelper for PID \(getpid()) (txm=\(txmPresent.map { String($0) } ?? "unknown"), force=\(forceScript))...")

            let helperState = HelperRunState()
            let req = WinPadJITIPC.Request(
                operation: .enable,
                pairingData: pairingData,
                targetPID: getpid(),
                forceScript: forceScript
            )

            Task { @MainActor [weak self] in
                guard let self else { return }
                let reply = await self.invokeHelper(request: req, timeout: 150)
                helperState.reply = reply
                helperState.finished = true
                if let reply {
                    reply.transcript.forEach { self.appendLog($0) }
                    self.lastStatusMessage = reply.detail
                    if let ddi = reply.ddiMounted { self.ddiMounted = ddi }
                    if let txm = reply.txmPresent { self.txmPresent = txm }
                    if reply.outcome == .succeeded {
                        self.lastSessionBlessedJIT = true
                        self.lastBackgroundJITError = nil
                    } else {
                        self.lastBackgroundJITError = reply.detail
                        self.appendLog("Helper failed during/after attach: \(reply.detail)")
                    }
                    self.refreshStatus()
                }
            }

            let expectsScriptWait = (txmPresent == true) || forceScript
            let deadline = Date().addingTimeInterval(60)
            while Date() < deadline {
                if helperState.finished {
                    if let reply = helperState.reply, reply.outcome == .succeeded {
                        lastSessionBlessedJIT = true
                        refreshStatus()
                        if !winpad_is_traced() && !winpad_is_cs_debugged() && txmPresent != true {
                            throw NSError(domain: "com.winpad.app.jit", code: 10, userInfo: [
                                NSLocalizedDescriptionKey: "JIT helper returned success, but neither P_TRACED nor CS_DEBUGGED is active."
                            ])
                        }
                        appendLog("Built-In JIT attached/blessed cleanly — booting QEMU.")
                        return
                    }
                    let msg = helperState.reply?.detail ?? "Built-In JIT helper exited before attaching. Check LocalDevVPN and pairing file."
                    throw NSError(domain: "com.winpad.app.jit", code: 7, userInfo: [
                        NSLocalizedDescriptionKey: msg
                    ])
                }

                if expectsScriptWait && winpad_is_traced() {
                    // Wait briefly to be certain helper isn't immediately detaching in non-script mode.
                    try await Task.sleep(nanoseconds: 150_000_000)
                    if helperState.finished {
                        continue
                    }
                    if winpad_is_traced() {
                        lastSessionBlessedJIT = true
                        refreshStatus()
                        appendLog("Debugger attached — starting QEMU for brk #0x69 blessing.")
                        return
                    }
                } else if !expectsScriptWait && txmPresent == nil && winpad_is_traced() {
                    // Unknown TXM: wait 350ms to distinguish quick detach (non-TXM) from legacy.js waiting for brk #0x69.
                    try await Task.sleep(nanoseconds: 350_000_000)
                    if helperState.finished {
                        continue
                    }
                    if winpad_is_traced() {
                        refreshStatus()
                        appendLog("Debugger holding attach — starting QEMU for brk #0x69 blessing.")
                        return
                    }
                }

                try await Task.sleep(nanoseconds: 50_000_000)
            }

            throw NSError(domain: "com.winpad.app.jit", code: 8, userInfo: [
                NSLocalizedDescriptionKey: "Timed out waiting for Built-In JIT attach. Ensure LocalDevVPN is ON and tap Prepare Device in JIT Center."
            ])
        }
    }

    private func invokeHelper(request: WinPadJITIPC.Request, timeout: TimeInterval) async -> WinPadJITIPC.Reply? {
        await withCheckedContinuation { continuation in
            WinPadJITLauncher.launch(withPayload: request.userInfo, timeout: timeout) { _, replyItems, error in
                if let error {
                    var fail = WinPadJITIPC.Reply()
                    fail.outcome = .failed
                    fail.detail = error.localizedDescription
                    fail.transcript = [error.localizedDescription]
                    continuation.resume(returning: fail)
                    return
                }
                guard let parsed = WinPadJITIPC.Reply(replyItems: replyItems) else {
                    var fail = WinPadJITIPC.Reply()
                    fail.outcome = .failed
                    fail.detail = "Helper returned an unreadable response."
                    continuation.resume(returning: fail)
                    return
                }
                continuation.resume(returning: parsed)
            }
        }
    }

    private static func probeTCP(host: String, port: UInt16, timeout: TimeInterval) async -> Bool {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "com.winpad.app.tunnelprobe")
            let nwHost = NWEndpoint.Host(host)
            guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                continuation.resume(returning: false)
                return
            }
            let conn = NWConnection(host: nwHost, port: nwPort, using: .tcp)
            let gate = ProbeGate { ok in
                conn.cancel()
                continuation.resume(returning: ok)
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    gate.resolve(true)
                case .failed, .cancelled:
                    gate.resolve(false)
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                gate.resolve(false)
            }
        }
    }
}
