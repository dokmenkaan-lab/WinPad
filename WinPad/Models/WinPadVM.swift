import Foundation

struct WinPadVMConfig: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var ramMB: Int
    var cpuCores: Int
    var diskSizeGB: Int
    var tpmEnabled: Bool
    var secureBootEnabled: Bool
    var audioEnabled: Bool
    var clipboardEnabled: Bool
    var isoFileName: String?
    var isoBookmarkData: Data?
    var sharedFolderName: String?
    var sharedFolderBookmarkData: Data?
    var bootFromISOFirsTime: Bool
    var createdAt: Date
    var lastBootedAt: Date?

    static func defaultWindows11(
        name: String = "Windows 11 ARM64",
        profile: WinPadDeviceProfile = .current
    ) -> WinPadVMConfig {
        WinPadVMConfig(
            id: UUID(),
            name: name,
            ramMB: profile.recommendedRAMMB,
            cpuCores: profile.recommendedCores,
            diskSizeGB: profile.recommendedDiskGB,
            tpmEnabled: true,
            secureBootEnabled: true,
            audioEnabled: true,
            clipboardEnabled: true,
            isoFileName: nil,
            isoBookmarkData: nil,
            sharedFolderName: nil,
            sharedFolderBookmarkData: nil,
            bootFromISOFirsTime: true,
            createdAt: Date(),
            lastBootedAt: nil
        )
    }
}

enum WinPadVMState: Equatable {
    case stopped
    case preparing(String)
    case running
    case stopping
    case error(String)

    var isBusy: Bool {
        switch self {
        case .preparing, .stopping:
            return true
        case .stopped, .running, .error:
            return false
        }
    }
}
