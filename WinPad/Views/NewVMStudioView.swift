import SwiftUI
import UniformTypeIdentifiers

private enum WinPadStudioPreset: String, CaseIterable, Identifiable {
    case alpineDesktop = "Alpine Desktop"
    case windows11 = "Windows 11"
    case alpineMinimal = "Alpine CLI"
    var id: String { rawValue }
}

struct NewVMStudioView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: WinPadStore
    @EnvironmentObject private var osDownloader: WinPadOSDownloader
    @EnvironmentObject private var jitManager: WinPadJITManager

    private let profile = WinPadDeviceProfile.current

    @State private var preset: WinPadStudioPreset = .alpineDesktop
    @State private var name: String = "Alpine Desktop ARM64"
    @State private var ramMB: Double = Double(min(WinPadDeviceProfile.current.recommendedRAMMB, WinPadDeviceProfile.current.hasIncreasedMemoryLimit ? 2048 : 1536))
    @State private var cpuCores: Int = WinPadDeviceProfile.current.recommendedCores
    @State private var diskSizeGB: Double = 24
    @State private var tpmEnabled: Bool = false
    @State private var secureBootEnabled: Bool = false
    @State private var audioEnabled: Bool = true
    @State private var displayAdapter: WinPadDisplayAdapter = .virtioRamfb
    @State private var useSafeTCIEngine: Bool = false
    @State private var alpineAutoInstallDesktop: Bool = true
    @State private var isoURL: URL?
    @State private var showISOPicker = false
    @State private var showOSDownloader = false
    @State private var errorMessage: String?

    private var ramWarning: String? {
        if Int(ramMB) > profile.safeMaxRAMMB {
            return "Above \(profile.safeMaxRAMMB) MB risks iOS/iPadOS closing the VM on your \(profile.physicalMemoryGB) GB device."
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Detected Device & Recommendation") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(profile.displayName, systemImage: profile.modelIdentifier.hasPrefix("iPhone") ? "iphone" : "ipad")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(profile.hostCores) Host Cores")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(profile.tuningNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        ramMB = Double(profile.recommendedRAMMB)
                        cpuCores = profile.recommendedCores
                        diskSizeGB = Double(profile.recommendedDiskGB)
                    } label: {
                        Label(
                            "Apply Recommended (\(profile.recommendedRAMMB) MB RAM · \(profile.recommendedCores) Cores · \(profile.recommendedDiskGB) GB)",
                            systemImage: "wand.and.stars"
                        )
                    }
                }

                Section("Workstation Profile") {
                    Picker("OS Preset", selection: $preset) {
                        ForEach(WinPadStudioPreset.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: preset) { _, next in
                        applyPreset(next)
                    }
                    TextField("PC Name", text: $name)
                    if preset == .alpineDesktop {
                        Toggle("Auto-Install XFCE4 Desktop + Firefox on First Boot", isOn: $alpineAutoInstallDesktop)
                    }
                    HStack {
                        Text("Architecture")
                        Spacer()
                        Text("ARM64 (aarch64 virt)")
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Operating System ISO") {
                    Button {
                        showOSDownloader = true
                    } label: {
                        Label("1-Click Download Alpine Desktop / OS", systemImage: "arrow.down.circle.fill")
                            .foregroundStyle(WinPadTheme.accent)
                    }
                    Button {
                        showISOPicker = true
                    } label: {
                        HStack {
                            Image(systemName: "opticaldisc.fill")
                                .foregroundStyle(WinPadTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(isoURL?.lastPathComponent ?? "Choose ISO from Files")
                                    .foregroundStyle(.primary)
                                Text(isoURL == nil ? "Optional now — can be attached later" : "Ready to boot via USB 3.0")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "folder")
                        }
                    }
                    if isoURL != nil {
                        Button("Clear ISO", role: .destructive) {
                            isoURL = nil
                        }
                    }
                }

                Section("Hardware Allocation") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Memory (RAM)")
                            Spacer()
                            Text("\(Int(ramMB)) MB")
                                .fontWeight(.semibold)
                                .foregroundStyle(ramWarning == nil ? WinPadTheme.accent : WinPadTheme.warning)
                        }
                        Slider(value: $ramMB, in: 512...Double(profile.sliderMaxRAMMB), step: 256)
                        if let ramWarning {
                            Text(ramWarning)
                                .font(.caption)
                                .foregroundStyle(WinPadTheme.warning)
                        } else {
                            Text("Recommended: \(profile.recommendedRAMMB) MB (safe max \(profile.safeMaxRAMMB) MB).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Stepper("CPU Cores: \(cpuCores)", value: $cpuCores, in: 2...profile.maxSliderCores)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("NVMe Virtual Disk (Sparse)")
                            Spacer()
                            Text("\(Int(diskSizeGB)) GB")
                                .fontWeight(.semibold)
                        }
                        Slider(value: $diskSizeGB, in: 16...256, step: 8)
                        Text("Uses disk space only as the guest OS writes data.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Firmware, Security & Peripherals") {
                    Picker("Display Adapter", selection: $displayAdapter) {
                        ForEach(WinPadDisplayAdapter.allCases) { adapter in
                            Text(adapter.title).tag(adapter)
                        }
                    }
                    Toggle("Safe TCI Engine (Bypass JIT)", isOn: $useSafeTCIEngine)
                    Toggle("Emulated TPM 2.0 (swtpm)", isOn: $tpmEnabled)
                    Toggle("UEFI Secure Boot", isOn: $secureBootEnabled)
                    Toggle("Audio Output (SPICE HDA)", isOn: $audioEnabled)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(WinPadTheme.danger)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("New ARM64 VM")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        createPC()
                    }
                    .fontWeight(.semibold)
                }
            }
            .fileImporter(
                isPresented: $showISOPicker,
                allowedContentTypes: [UTType(filenameExtension: "iso") ?? .diskImage, .data],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result {
                    isoURL = urls.first
                }
            }
            .sheet(isPresented: $showOSDownloader) {
                OSDownloadSheet(attachToVMID: nil)
                    .environmentObject(osDownloader)
                    .environmentObject(store)
                    .environmentObject(jitManager)
            }
            .onChange(of: store.vms.count) { oldCount, newCount in
                if showOSDownloader && newCount > oldCount {
                    showOSDownloader = false
                    dismiss()
                }
            }
            .onAppear {
                osDownloader.refreshLocalISOs(in: store.isosDirectory)
                applyPreset(preset)
            }
        }
    }

    private func applyPreset(_ chosen: WinPadStudioPreset) {
        switch chosen {
        case .alpineDesktop:
            name = "Alpine Desktop ARM64"
            ramMB = Double(min(profile.recommendedRAMMB, profile.hasIncreasedMemoryLimit ? 2048 : 1536))
            cpuCores = profile.recommendedCores
            diskSizeGB = 24
            tpmEnabled = false
            secureBootEnabled = false
            alpineAutoInstallDesktop = true
            useSafeTCIEngine = !jitManager.hasPairingFile && !jitManager.isJITCurrentlyActive
        case .windows11:
            name = "Windows 11 ARM64"
            ramMB = Double(profile.recommendedRAMMB)
            cpuCores = profile.recommendedCores
            diskSizeGB = Double(profile.recommendedDiskGB)
            tpmEnabled = true
            secureBootEnabled = true
            alpineAutoInstallDesktop = false
            useSafeTCIEngine = false
        case .alpineMinimal:
            name = "Alpine Minimal ARM64"
            ramMB = Double(min(profile.recommendedRAMMB, 1024))
            cpuCores = profile.recommendedCores
            diskSizeGB = 16
            tpmEnabled = false
            secureBootEnabled = false
            alpineAutoInstallDesktop = false
            useSafeTCIEngine = !jitManager.hasPairingFile && !jitManager.isJITCurrentlyActive
        }
    }

    private func createPC() {
        var cfg: WinPadVMConfig
        if preset == .windows11 {
            cfg = WinPadVMConfig.defaultWindows11(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Windows 11 ARM64" : name,
                profile: profile
            )
        } else {
            let fallbackName = preset == .alpineDesktop ? "Alpine Desktop ARM64" : "Alpine Minimal ARM64"
            cfg = WinPadVMConfig.defaultLinux(
                osKind: .linuxAlpine,
                name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallbackName : name,
                localISOFileName: nil,
                preferSafeTCI: useSafeTCIEngine,
                autoInstallDesktop: preset == .alpineDesktop ? alpineAutoInstallDesktop : false,
                profile: profile
            )
        }
        cfg.ramMB = Int(ramMB)
        cfg.cpuCores = cpuCores
        cfg.diskSizeGB = Int(diskSizeGB)
        cfg.tpmEnabled = tpmEnabled
        cfg.secureBootEnabled = secureBootEnabled
        cfg.audioEnabled = audioEnabled
        cfg.displayAdapter = displayAdapter
        cfg.useSafeTCIEngine = useSafeTCIEngine

        if let isoURL {
            let accessing = isoURL.startAccessingSecurityScopedResource()
            defer { if accessing { isoURL.stopAccessingSecurityScopedResource() } }
            if let bookmark = try? isoURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                cfg.isoFileName = isoURL.lastPathComponent
                cfg.isoBookmarkData = bookmark
            }
        } else if cfg.osKind == .linuxAlpine {
            let downloaderISOs = osDownloader.localISOs
            if let localAlpine = downloaderISOs.first(where: { $0.fileName.lowercased().contains("alpine") }) {
                cfg.localISOFileName = localAlpine.fileName
                cfg.isoFileName = localAlpine.fileName
            }
        }

        do {
            try store.createVM(config: cfg)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
