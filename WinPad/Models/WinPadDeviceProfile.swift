import Foundation
import UIKit

/// Detects the current iPhone/iPad hardware profile and computes safe Windows 11 VM defaults.
struct WinPadDeviceProfile: Equatable {
    let modelIdentifier: String
    let displayName: String
    let physicalMemoryGB: Int
    let hostCores: Int
    let recommendedRAMMB: Int
    let safeMaxRAMMB: Int
    let sliderMaxRAMMB: Int
    let recommendedCores: Int
    let maxSliderCores: Int
    let recommendedDiskGB: Int
    let tuningNote: String

    static let current: WinPadDeviceProfile = {
        let model = readMachineIdentifier()
        let bytes = ProcessInfo.processInfo.physicalMemory
        let totalGB = max(4, Int((Double(bytes) / 1_073_741_824.0).rounded()))
        let hostCores = max(4, ProcessInfo.processInfo.processorCount)

        let friendly = friendlyDeviceName(for: model, totalGB: totalGB)

        let recRAM: Int
        let safeMax: Int
        let sliderMax: Int
        let recCores: Int
        let recDisk: Int
        let note: String

        if totalGB >= 15 {
            // 16 GB M1/M2/M4/M5 iPad Pro
            recRAM = 8192
            safeMax = 10240
            sliderMax = 12288
            recCores = min(6, hostCores)
            recDisk = 128
            note = "16 GB Apple Silicon iPad detected. 8192 MB RAM gives Windows 11 plenty of headroom while keeping iPadOS stable."
        } else if totalGB >= 11 {
            // 12 GB iPhone 17 Pro / Pro Max or newer
            recRAM = 6144
            safeMax = 7168
            sliderMax = 8192
            recCores = min(6, hostCores)
            recDisk = 64
            note = "12 GB device detected. 6144 MB RAM runs Windows 11 smoothly without pushing iOS jetsam limits."
        } else if totalGB >= 7 {
            // 8 GB M1–M5 iPad Air/Pro, iPhone 17 / 17 Air
            recRAM = 4096
            safeMax = 5120
            sliderMax = 6144
            recCores = 4
            recDisk = 64
            note = "8 GB device detected. 4096 MB is optimal (up to 5120 MB safe max) for stable multitasking."
        } else {
            // 6 GB iPad (A16) or 4–6 GB older devices
            recRAM = 4096
            safeMax = 4096
            sliderMax = 4608
            recCores = 4
            recDisk = 64
            note = "6 GB device detected (e.g. A16 iPad). Keep RAM at or below 4096 MB so iPadOS does not close the VM."
        }

        return WinPadDeviceProfile(
            modelIdentifier: model,
            displayName: friendly,
            physicalMemoryGB: totalGB,
            hostCores: hostCores,
            recommendedRAMMB: recRAM,
            safeMaxRAMMB: safeMax,
            sliderMaxRAMMB: sliderMax,
            recommendedCores: recCores,
            maxSliderCores: min(8, hostCores),
            recommendedDiskGB: recDisk,
            tuningNote: note
        )
    }()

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
