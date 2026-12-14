import Foundation

/// IPC contract passed across `NSExtensionItem.userInfo` between WinPad and WinPadJITHelper.
enum WinPadJITIPC {
    enum Operation: String {
        case probeTXM
        case prepare
        case enable
        case resetDDI
    }

    enum Outcome: String {
        case succeeded
        case unreachable
        case failed
    }

    struct Request {
        var operation: Operation
        var pairingData: Data?
        var targetPID: pid_t?
        var forceScript: Bool

        init(operation: Operation,
             pairingData: Data? = nil,
             targetPID: pid_t? = nil,
             forceScript: Bool = false) {
            self.operation = operation
            self.pairingData = pairingData
            self.targetPID = targetPID
            self.forceScript = forceScript
        }

        var userInfo: [String: Any] {
            var dict: [String: Any] = [
                Key.operation: operation.rawValue,
                Key.forceScript: forceScript
            ]
            if let pairingData { dict[Key.pairingData] = pairingData }
            if let targetPID { dict[Key.targetPID] = Int(targetPID) }
            return dict
        }

        init?(userInfo: [AnyHashable: Any]?) {
            guard let opRaw = userInfo?[Key.operation] as? String,
                  let op = Operation(rawValue: opRaw) else {
                return nil
            }
            self.operation = op
            self.pairingData = userInfo?[Key.pairingData] as? Data
            self.targetPID = (userInfo?[Key.targetPID] as? Int).map(pid_t.init)
            self.forceScript = (userInfo?[Key.forceScript] as? Bool) ?? false
        }

        private enum Key {
            static let operation = "winpad_jit_op"
            static let pairingData = "winpad_jit_pairing"
            static let targetPID = "winpad_jit_pid"
            static let forceScript = "winpad_jit_force_script"
        }
    }

    struct Reply {
        var outcome: Outcome = .failed
        var detail: String = ""
        var transcript: [String] = []
        var txmPresent: Bool?
        var ddiMounted: Bool?

        init() {}

        var userInfo: [String: Any] {
            var dict: [String: Any] = [
                Key.outcome: outcome.rawValue,
                Key.detail: detail,
                Key.transcript: transcript
            ]
            if let txmPresent { dict[Key.txmPresent] = txmPresent }
            if let ddiMounted { dict[Key.ddiMounted] = ddiMounted }
            return dict
        }

        init?(replyItems: [Any]?) {
            guard let item = replyItems?.first as? NSExtensionItem,
                  let info = item.userInfo,
                  let outcomeRaw = info[Key.outcome] as? String,
                  let outcome = Outcome(rawValue: outcomeRaw) else {
                return nil
            }
            self.outcome = outcome
            self.detail = info[Key.detail] as? String ?? ""
            self.transcript = info[Key.transcript] as? [String] ?? []
            self.txmPresent = info[Key.txmPresent] as? Bool
            self.ddiMounted = info[Key.ddiMounted] as? Bool
        }

        private enum Key {
            static let outcome = "winpad_jit_outcome"
            static let detail = "winpad_jit_detail"
            static let transcript = "winpad_jit_transcript"
            static let txmPresent = "winpad_jit_txm"
            static let ddiMounted = "winpad_jit_ddi"
        }
    }
}
