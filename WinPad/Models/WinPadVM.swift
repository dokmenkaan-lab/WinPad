import Foundation

enum WinPadOSKind: String, Codable, CaseIterable, Identifiable {
    case windows11 = "windows11"
    case linuxAlpine = "linuxAlpine"
    case linuxUbuntu = "linuxUbuntu"
    case linuxDebian = "linuxDebian"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .windows11: return "Windows 11 ARM64"
        case .linuxAlpine: return "Alpine Linux ARM64"
        case .linuxUbuntu: return "Ubuntu 24.04 ARM64"
        case .linuxDebian: return "Debian 13 ARM64"
        }
    }
}

enum WinPadDisplayAdapter: String, Codable, CaseIterable, Identifiable {
    case virtioRamfb = "virtio-ramfb"
    case ramfb = "ramfb"
    case virtioGpuPci = "virtio-gpu-pci"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .virtioRamfb: return "VirtIO + RamFB (Default)"
        case .ramfb: return "RamFB Safe Display (No VirtIO)"
        case .virtioGpuPci: return "VirtIO GPU PCI"
        }
    }

    var shortNote: String {
        switch self {
        case .virtioRamfb: return "Best overall Windows 11 UEFI + driver compatibility."
        case .ramfb: return "Bypass mode if display stalls at QEMU initialization."
        case .virtioGpuPci: return "PCI-only GPU when ramfb pre-boot conflicts occur."
        }
    }
}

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
    var displayAdapter: WinPadDisplayAdapter
    var useSafeTCIEngine: Bool
    var osKind: WinPadOSKind
    var alpineAutoInstallDesktop: Bool
    var alpineInstallCompleted: Bool
    var localISOFileName: String?
    var isoFileName: String?
    var isoBookmarkData: Data?
    var sharedFolderName: String?
    var sharedFolderBookmarkData: Data?
    var bootFromISOFirsTime: Bool
    var createdAt: Date
    var lastBootedAt: Date?

    var isAlpineDesktopPendingInstall: Bool {
        osKind == .linuxAlpine && alpineAutoInstallDesktop && !alpineInstallCompleted
    }

    var isAlpineDesktopReady: Bool {
        osKind == .linuxAlpine && alpineAutoInstallDesktop && alpineInstallCompleted
    }

    init(
        id: UUID,
        name: String,
        ramMB: Int,
        cpuCores: Int,
        diskSizeGB: Int,
        tpmEnabled: Bool,
        secureBootEnabled: Bool,
        audioEnabled: Bool,
        clipboardEnabled: Bool,
        displayAdapter: WinPadDisplayAdapter = .virtioRamfb,
        useSafeTCIEngine: Bool = false,
        osKind: WinPadOSKind = .windows11,
        alpineAutoInstallDesktop: Bool = false,
        alpineInstallCompleted: Bool = false,
        localISOFileName: String? = nil,
        isoFileName: String?,
        isoBookmarkData: Data?,
        sharedFolderName: String?,
        sharedFolderBookmarkData: Data?,
        bootFromISOFirsTime: Bool,
        createdAt: Date,
        lastBootedAt: Date?
    ) {
        self.id = id
        self.name = name
        self.ramMB = ramMB
        self.cpuCores = cpuCores
        self.diskSizeGB = diskSizeGB
        self.tpmEnabled = tpmEnabled
        self.secureBootEnabled = secureBootEnabled
        self.audioEnabled = audioEnabled
        self.clipboardEnabled = clipboardEnabled
        self.displayAdapter = displayAdapter
        self.useSafeTCIEngine = useSafeTCIEngine
        self.osKind = osKind
        self.alpineAutoInstallDesktop = alpineAutoInstallDesktop
        self.alpineInstallCompleted = alpineInstallCompleted
        self.localISOFileName = localISOFileName
        self.isoFileName = isoFileName
        self.isoBookmarkData = isoBookmarkData
        self.sharedFolderName = sharedFolderName
        self.sharedFolderBookmarkData = sharedFolderBookmarkData
        self.bootFromISOFirsTime = bootFromISOFirsTime
        self.createdAt = createdAt
        self.lastBootedAt = lastBootedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        ramMB = try container.decode(Int.self, forKey: .ramMB)
        cpuCores = try container.decode(Int.self, forKey: .cpuCores)
        diskSizeGB = try container.decode(Int.self, forKey: .diskSizeGB)
        tpmEnabled = try container.decode(Bool.self, forKey: .tpmEnabled)
        secureBootEnabled = try container.decode(Bool.self, forKey: .secureBootEnabled)
        audioEnabled = try container.decode(Bool.self, forKey: .audioEnabled)
        clipboardEnabled = try container.decode(Bool.self, forKey: .clipboardEnabled)
        displayAdapter = try container.decodeIfPresent(WinPadDisplayAdapter.self, forKey: .displayAdapter) ?? .virtioRamfb
        useSafeTCIEngine = try container.decodeIfPresent(Bool.self, forKey: .useSafeTCIEngine) ?? false
        osKind = try container.decodeIfPresent(WinPadOSKind.self, forKey: .osKind) ?? .windows11
        alpineAutoInstallDesktop = try container.decodeIfPresent(Bool.self, forKey: .alpineAutoInstallDesktop) ?? false
        alpineInstallCompleted = try container.decodeIfPresent(Bool.self, forKey: .alpineInstallCompleted) ?? false
        localISOFileName = try container.decodeIfPresent(String.self, forKey: .localISOFileName)
        isoFileName = try container.decodeIfPresent(String.self, forKey: .isoFileName)
        isoBookmarkData = try container.decodeIfPresent(Data.self, forKey: .isoBookmarkData)
        sharedFolderName = try container.decodeIfPresent(String.self, forKey: .sharedFolderName)
        sharedFolderBookmarkData = try container.decodeIfPresent(Data.self, forKey: .sharedFolderBookmarkData)
        bootFromISOFirsTime = try container.decode(Bool.self, forKey: .bootFromISOFirsTime)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        lastBootedAt = try container.decodeIfPresent(Date.self, forKey: .lastBootedAt)
    }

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
            displayAdapter: .virtioRamfb,
            useSafeTCIEngine: false,
            osKind: .windows11,
            localISOFileName: nil,
            isoFileName: nil,
            isoBookmarkData: nil,
            sharedFolderName: nil,
            sharedFolderBookmarkData: nil,
            bootFromISOFirsTime: true,
            createdAt: Date(),
            lastBootedAt: nil
        )
    }

    static func defaultLinux(
        osKind: WinPadOSKind,
        name: String,
        localISOFileName: String?,
        preferSafeTCI: Bool,
        autoInstallDesktop: Bool = false,
        profile: WinPadDeviceProfile = .current
    ) -> WinPadVMConfig {
        let isLightweight = (osKind == .linuxAlpine)
        let ram: Int
        let disk: Int
        if isLightweight && autoInstallDesktop {
            ram = min(profile.recommendedRAMMB, profile.hasIncreasedMemoryLimit ? 2048 : 1536)
            disk = 24
        } else if isLightweight {
            ram = min(profile.recommendedRAMMB, 1024)
            disk = 16
        } else {
            ram = min(profile.recommendedRAMMB, profile.hasIncreasedMemoryLimit ? 3072 : 1536)
            disk = 32
        }
        return WinPadVMConfig(
            id: UUID(),
            name: name,
            ramMB: ram,
            cpuCores: profile.recommendedCores,
            diskSizeGB: disk,
            tpmEnabled: false,
            secureBootEnabled: false,
            audioEnabled: true,
            clipboardEnabled: true,
            displayAdapter: .virtioRamfb,
            useSafeTCIEngine: preferSafeTCI,
            osKind: osKind,
            alpineAutoInstallDesktop: osKind == .linuxAlpine ? autoInstallDesktop : false,
            alpineInstallCompleted: false,
            localISOFileName: localISOFileName,
            isoFileName: localISOFileName,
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
