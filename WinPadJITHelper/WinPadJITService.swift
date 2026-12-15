import Foundation
import StikJIT

/// Out-of-process helper running `StikJIT` over the local RSD tunnel.
///
/// QEMU's `brk #0x69` trap suspends every thread in the host process when it fires,
/// so debugger attachment and page blessing must live in this separate extension process.
@objc(WinPadJITService)
final class WinPadJITService: NSObject, NSExtensionRequestHandling {
    private static let serialQueue = DispatchQueue(label: "com.winpad.app.jithelper.serial")

    private var ddiPaths: DDIPaths {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return DDIPaths.default(in: library.appendingPathComponent("StikJIT", isDirectory: true))
    }

    func beginRequest(with context: NSExtensionContext) {
        let inputItem = context.inputItems.first as? NSExtensionItem
        guard let request = WinPadJITIPC.Request(userInfo: inputItem?.userInfo) else {
            var reply = WinPadJITIPC.Reply()
            reply.detail = "Invalid JIT helper request payload."
            complete(context, reply: reply)
            return
        }

        Self.serialQueue.async {
            let reply = self.handle(request)
            self.complete(context, reply: reply)
        }
    }

    private func handle(_ request: WinPadJITIPC.Request) -> WinPadJITIPC.Reply {
        var reply = WinPadJITIPC.Reply()
        let appendLog: (String) -> Void = { line in
            reply.transcript.append(line)
        }

        switch request.operation {
        case .probeTXM:
            let txm = StikJIT.isTXMPresent
            reply.outcome = .succeeded
            reply.txmPresent = txm
            reply.detail = txm.map { $0 ? "TXM present (iOS 26/27)." : "TXM not present." } ?? "TXM status unknown."
            return reply

        case .resetDDI:
            do {
                try StikJIT.resetCachedDDI(at: ddiPaths)
                reply.outcome = .succeeded
                reply.ddiMounted = false
                reply.detail = "Developer Disk Image cache cleared."
                appendLog("DDI cache reset at \(ddiPaths.imagePath)")
            } catch {
                reply.outcome = .failed
                reply.detail = "Failed to reset DDI cache: \(error.localizedDescription)"
                appendLog(reply.detail)
            }
            return reply

        case .prepare:
            guard let pairingData = request.pairingData else {
                reply.outcome = .failed
                reply.detail = "Import a pairing file before preparing JIT."
                return reply
            }
            do {
                try withTemporaryPairingFile(pairingData) { pairingURL in
                    let readiness = StikJIT.prepareDevice(
                        pairingFile: pairingURL,
                        paths: ddiPaths
                    ) { stage in
                        appendLog(Self.describe(stage))
                    }

                    switch readiness {
                    case .ready(let state):
                        reply.outcome = .succeeded
                        reply.ddiMounted = true
                        reply.txmPresent = state.isTXMPresent
                        reply.detail = "Device ready for Built-In JIT."
                    case .unreachable(let reason):
                        reply.outcome = .unreachable
                        reply.ddiMounted = false
                        reply.detail = reason
                    case .preparationFailed(let reason):
                        reply.outcome = .failed
                        reply.ddiMounted = false
                        reply.detail = reason
                    @unknown default:
                        reply.outcome = .failed
                        reply.detail = "Unknown device preparation result."
                    }
                }
            } catch {
                reply.outcome = .failed
                reply.detail = error.localizedDescription
            }
            return reply

        case .enable:
            guard let pairingData = request.pairingData else {
                reply.outcome = .failed
                reply.detail = "No pairing file provided."
                return reply
            }
            guard let targetPID = request.targetPID else {
                reply.outcome = .failed
                reply.detail = "No host PID provided."
                return reply
            }
            reply.txmPresent = StikJIT.isTXMPresent
            do {
                try withTemporaryPairingFile(pairingData) { pairingURL in
                    appendLog("Running legacy.js (brk #0x69 TXM blessing)...")
                    try StikJIT.enableJIT(
                        targetPID: targetPID,
                        pairingFile: pairingURL,
                        ddiPaths: ddiPaths,
                        script: .legacy,
                        forceScript: request.forceScript,
                        preparationProgress: { stage in
                            appendLog(Self.describe(stage))
                        },
                        progress: { line in
                            appendLog(line)
                        }
                    )
                    reply.outcome = .succeeded
                    reply.ddiMounted = true
                    let txmText = reply.txmPresent == true ? "TXM present (legacy.js armed)" : "standard debugger attach"
                    reply.detail = "Built-in JIT enabled (\(txmText))."
                }
            } catch {
                reply.outcome = .failed
                reply.detail = error.localizedDescription
                appendLog("Error: \(error.localizedDescription)")
            }
            return reply
        }
    }

    private func withTemporaryPairingFile<T>(_ data: Data, _ body: (URL) throws -> T) throws -> T {
        let dir = FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent("winpad-pair-\(UUID().uuidString).plist")
        try data.write(to: url, options: .atomic)
        defer { try? FileManager.default.removeItem(at: url) }
        return try body(url)
    }

    private func complete(_ context: NSExtensionContext, reply: WinPadJITIPC.Reply) {
        let item = NSExtensionItem()
        item.userInfo = reply.userInfo
        context.completeRequest(returningItems: [item], completionHandler: nil)
    }

    private static func describe(_ stage: StikJIT.PreparationStage) -> String {
        switch stage {
        case .checkingReachability:
            return "Checking LocalDevVPN / RSD tunnel..."
        case .checkingDDI:
            return "Checking Developer Disk Image mount state..."
        case .downloadingDDI(let fraction, let status):
            let pct = Int((fraction * 100).rounded())
            return "Downloading DDI (\(pct)%): \(status)"
        case .mountingDDI(let fraction):
            let pct = Int((fraction * 100).rounded())
            return "Mounting DDI (\(pct)%)..."
        case .verifyingDDI:
            return "Verifying Developer Disk Image..."
        case .ready:
            return "Developer Disk Image mounted and verified."
        @unknown default:
            return "Preparing device..."
        }
    }
}
