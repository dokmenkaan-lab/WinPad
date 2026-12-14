import Foundation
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
        case .none: return "Interpreter Only (Very Slow)"
        }
    }

    var subtitle: String {
        switch self {
        case .builtIn: return "Uses WinPad's embedded helper + imported pairing file + LocalDevVPN."
        case .stikDebug: return "Hands off to external StikDebug app via URL scheme."
        case .none: return "Skips JIT entirely; Windows 11 boot is generally impractical."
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
    @Published private(set) var hasGetTaskAllow: Bool = false
    @Published private(set) var hasPairingFile: Bool = false
    @Published private(set) var isJITCurrentlyActive: Bool = false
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
        self.forceScript = UserDefaults.standard.bool(forKey: Self.forceScriptKey)
        refreshStatus()
    }

    func refreshStatus() {
        hasGetTaskAllow = winpad_has_get_task_allow()
        hasPairingFile = FileManager.default.fileExists(atPath: pairingFileURL.path)
        isJITCurrentlyActive = winpad_is_cs_debugged() || winpad_is_traced()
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

    func checkLoopbackTunnel() async {
        tunnelStatus = .checking
        let ok = await Self.probeTCP(host: "10.7.0.1", port: 49152, timeout: 1.5)
        if ok {
            tunnelStatus = .reachable
            appendLog("Loopback RSD endpoint 10.7.0.1:49152 reachable.")
        } else {
            tunnelStatus = .unreachable("10.7.0.1:49152 not responding — turn on LocalDevVPN.")
            appendLog("Loopback RSD endpoint 10.7.0.1:49152 unreachable (is LocalDevVPN ON?).")
        }
    }

    func prepareDevice() async {
        refreshStatus()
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

    /// Ensures debugger is attached (`P_TRACED == true`) right before `qemu_init` allocates TCG buffers.
    ///
    /// Returns `true` when JIT is ready (or intentionally skipped if user chose interpreter mode).
    func acquireJITBeforeQEMUBoot(onProgress: @escaping (String) -> Void) async throws {
        refreshStatus()

        if isJITCurrentlyActive {
            appendLog("JIT already active (CS_DEBUGGED/P_TRACED).")
            return
        }

        switch method {
        case .none:
            appendLog("Interpreter mode selected — skipping JIT.")
            return

        case .stikDebug:
            guard let bundleId = Bundle.main.bundleIdentifier else {
                throw NSError(domain: "com.winpad.app.jit", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Missing bundle identifier."
                ])
            }
            var comps = URLComponents()
            comps.scheme = "stikdebug"
            comps.host = "enable-jit"
            comps.queryItems = [
                URLQueryItem(name: "bundle-id", value: bundleId),
                URLQueryItem(name: "pid", value: String(getpid())),
                URLQueryItem(name: "script-name", value: "legacy.js")
            ]
            guard let url = comps.url else { return }
            onProgress("Opening StikDebug to attach JIT...")
            let opened = await UIApplication.shared.open(url)
            if !opened {
                throw NSError(domain: "com.winpad.app.jit", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "Could not open StikDebug. Switch JIT Method to Built-In WinPad JIT or install StikDebug."
                ])
            }
            // Wait up to 20s for StikDebug to attach
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline {
                if winpad_is_traced() || winpad_is_cs_debugged() {
                    refreshStatus()
                    return
                }
                try await Task.sleep(nanoseconds: 80_000_000)
            }
            throw NSError(domain: "com.winpad.app.jit", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Timed out waiting for StikDebug to attach."
            ])

        case .builtIn:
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

            onProgress("Attaching Built-In JIT Engine...")
            appendLog("Launching WinPadJITHelper for PID \(getpid())...")

            var helperReply: WinPadJITIPC.Reply?
            var helperFinished = false

            let req = WinPadJITIPC.Request(
                operation: .enable,
                pairingData: pairingData,
                targetPID: getpid(),
                forceScript: forceScript
            )

            // Launch helper out-of-process; it blocks until QEMU hits `brk #0x69` and detaches.
            Task.detached { [weak self] in
                guard let self else { return }
                let reply = await self.invokeHelper(request: req, timeout: 150)
                await MainActor.run {
                    helperReply = reply
                    helperFinished = true
                    if let reply {
                        reply.transcript.forEach { self.appendLog($0) }
                        self.lastStatusMessage = reply.detail
                        if let ddi = reply.ddiMounted { self.ddiMounted = ddi }
                        if let txm = reply.txmPresent { self.txmPresent = txm }
                    }
                }
            }

            // Wait up to 45s (allows first-time DDI download/mount) for P_TRACED or CS_DEBUGGED
            let deadline = Date().addingTimeInterval(45)
            while Date() < deadline {
                if winpad_is_traced() || winpad_is_cs_debugged() {
                    refreshStatus()
                    appendLog("Debugger attached — starting QEMU with JIT blessing.")
                    return
                }
                if helperFinished {
                    if let reply = helperReply, reply.outcome == .succeeded {
                        refreshStatus()
                        return
                    }
                    let msg = helperReply?.detail ?? "Built-In JIT helper exited before attaching. Check LocalDevVPN and pairing file."
                    throw NSError(domain: "com.winpad.app.jit", code: 7, userInfo: [
                        NSLocalizedDescriptionKey: msg
                    ])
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
            var done = false
            let lock = NSLock()

            func finish(_ ok: Bool) {
                lock.lock()
                defer { lock.unlock() }
                guard !done else { return }
                done = true
                conn.cancel()
                continuation.resume(returning: ok)
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(true)
                case .failed, .cancelled:
                    finish(false)
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                finish(false)
            }
        }
    }
}
