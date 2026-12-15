import Foundation
import UIKit

/// Detects the current iPhone/iPad hardware profile, Jetsam entitlements, and safe Windows 11 VM defaults.
struct WinPadDeviceProfile: Equatable {
    let modelIdentifier: String
    let displayName: String
    let physicalMemoryGB: Int
    let hostCores: Int
    let hasIncreasedMemoryLimit: Bool
    let hasExtendedVirtualAddressing: Bool
    let availableMemoryMB: Int
    let recommendedRAMMB: Int
    let safeMaxRAMMB: Int
    let sliderMaxRAMMB: Int
    let recommendedTBSizeMB: Int
    let recommendedCores: Int
    let maxSliderCores: Int
    let recommendedDiskGB: Int
    let tuningNote: String

    static let current: WinPadDeviceProfile = {
        let model = readMachineIdentifier()
        let bytes = ProcessInfo.processInfo.physicalMemory
        let totalGB = max(4, Int((Double(bytes) / 1_073_741_824.0).rounded()))
        let hostCores = max(4, ProcessInfo.processInfo.processorCount)
        let hasMemLimit = winpad_has_increased_memory_limit()
        let hasExtVA = winpad_has_extended_virtual_addressing()
        let availMB = Int(winpad_available_memory_mb())

        let friendly = friendlyDeviceName(for: model, totalGB: totalGB)

        let recRAM: Int
        let safeMax: Int
        let sliderMax: Int
        let tbSize: Int
        let recCores: Int
        let recDisk: Int
        let note: String

        if totalGB >= 15 {
            // 16 GB M1/M2/M4/M5 iPad Pro
            recRAM = hasMemLimit ? 8192 : 6144
            safeMax = hasMemLimit ? 10240 : 7168
            sliderMax = hasMemLimit ? 12288 : 8192
            tbSize = 128
            recCores = min(6, hostCores)
            recDisk = 128
            note = hasMemLimit
                ? "16 GB iPad Pro detected with high-memory entitlement. 8192 MB RAM gives Windows 11 ample headroom."
                : "16 GB iPad Pro (AltStore free signing without high-memory entitlement): 6144 MB recommended (up to 7168 MB) to stay inside iPadOS Jetsam limits."
        } else if totalGB >= 11 {
            // 12 GB iPhone 17 Pro / Pro Max or newer
            recRAM = hasMemLimit ? 6144 : 4096
            safeMax = hasMemLimit ? 7168 : 5120
            sliderMax = hasMemLimit ? 8192 : 6144
            tbSize = 128
            recCores = min(6, hostCores)
            recDisk = 64
            note = hasMemLimit
                ? "12 GB device detected. 6144 MB RAM runs Windows 11 smoothly."
                : "12 GB device (AltStore free signing): 4096 MB recommended (5120 MB max) to prevent iOS Jetsam kills."
        } else if totalGB >= 7 {
            // 8 GB M1-M5 iPad Air/Pro, iPhone 17 / 17 Air
            recRAM = hasMemLimit ? 4096 : 3072
            safeMax = hasMemLimit ? 5120 : 3584
            sliderMax = hasMemLimit ? 6144 : 4608
            tbSize = hasMemLimit ? 128 : 96
            recCores = 4
            recDisk = 64
            note = hasMemLimit
                ? "8 GB device detected. 4096 MB is optimal (up to 5120 MB safe max)."
                : "8 GB device (AltStore free signing without high-memory entitlement): 3072 MB recommended so iOS/iPadOS does not terminate Windows."
        } else {
            // 6 GB A16 iPad or 4-6 GB devices: Free Apple IDs strip increased-memory-limit (~2.0-2.3 GB total Jetsam limit).
            // iPadOS 27.2 also stalls UEFI GOP init when TCG tb-size is oversized alongside mirror JIT allocation.
            recRAM = hasMemLimit ? 3584 : 1536
            safeMax = hasMemLimit ? 4096 : 2048
            sliderMax = hasMemLimit ? 4608 : 3072
            tbSize = hasMemLimit ? 128 : 32
            recCores = hasMemLimit ? 4 : 2
            recDisk = 64
            note = hasMemLimit
                ? "6 GB device (e.g. A16 iPad) with high-memory entitlement. 3584 MB is optimal."
                : "6 GB device (e.g. A16 iPad) on Free AltStore signing: 1536 MB RAM + 32 MB JIT cache (2048 MB max) keeps Free-ID Jetsam headroom safe during UEFI & Windows 11 boot."
        }

        return WinPadDeviceProfile(
            modelIdentifier: model,
            displayName: friendly,
            physicalMemoryGB: totalGB,
            hostCores: hostCores,
            hasIncreasedMemoryLimit: hasMemLimit,
            hasExtendedVirtualAddressing: hasExtVA,
            availableMemoryMB: availMB,
            recommendedRAMMB: recRAM,
            safeMaxRAMMB: safeMax,
            sliderMaxRAMMB: sliderMax,
            recommendedTBSizeMB: tbSize,
            recommendedCores: recCores,
            maxSliderCores: min(8, hostCores),
            recommendedDiskGB: recDisk,
            tuningNote: note
        )
    }()

    /// Dynamically clamps guest RAM for unentitled AltStore installs so saved high-RAM configs don't hit Jetsam.
    func safeRuntimeRAM(requestedMB: Int, tbSizeMB: Int, splitWX: Bool = true) -> (effectiveMB: Int, adjustmentReason: String?) {
        let hasEnt = winpad_has_increased_memory_limit()
        if hasEnt {
            return (requestedMB, nil)
        }
        let liveAvail = Int(winpad_available_memory_mb())
        // Mirror split-wx uses 2x tb-size (1x under TCI) plus ~448 MB overhead for QEMU/SPICE/swtpm/Metal/SwiftUI.
        let runtimeOverheadMB = (tbSizeMB * (splitWX ? 2 : 1)) + 448
        var safeCeiling = safeMaxRAMMB
        if liveAvail > 1024 {
            let jetsamAligned = ((liveAvail - runtimeOverheadMB) / 256) * 256
            safeCeiling = min(safeCeiling, max(1024, jetsamAligned))
        }
        if requestedMB > safeCeiling {
            let reason = "Free AltStore signing lacks increased-memory-limit (iPadOS Jetsam headroom \(liveAvail > 0 ? "\(liveAvail) MB" : "limited")). Scaled VM RAM from \(requestedMB) MB to \(safeCeiling) MB so iPadOS does not kill WinPad."
            return (safeCeiling, reason)
        }
        return (requestedMB, nil)
    }

    private static func readMachineIdentifier() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        return withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
    }

    private static func friendlyDeviceName(for id: String, totalGB: Int) -> String {
        if id.hasPrefix("iPhone") {
            return "iPhone (\(totalGB) GB RAM)"
        }
        if id.hasPrefix("iPad") {
            return "iPad (\(totalGB) GB RAM)"
        }
        return "\(UIDevice.current.model) (\(totalGB) GB RAM)"
    }
}
