import SwiftUI
import UniformTypeIdentifiers

struct NewVMStudioView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: WinPadStore

    @State private var name: String = "Windows 11 ARM64"
    @State private var ramMB: Double = 4096
    @State private var cpuCores: Int = 4
    @State private var diskSizeGB: Double = 64
    @State private var tpmEnabled: Bool = true
    @State private var secureBootEnabled: Bool = true
    @State private var audioEnabled: Bool = true
    @State private var isoURL: URL?
    @State private var showISOPicker = false
    @State private var errorMessage: String?

    private var ramWarning: String? {
        if ramMB > 4096 {
            return "Above 4096 MB risks iPadOS jetsam killing the VM on a 6 GB A16 iPad."
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Workstation Profile") {
                    TextField("PC Name", text: $name)
                    HStack {
                        Text("Architecture")
                        Spacer()
                        Text("ARM64 (aarch64 virt)")
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Windows 11 ARM64 Installer ISO") {
                    Button {
                        showISOPicker = true
                    } label: {
                        HStack {
                            Image(systemName: "opticaldisc.fill")
                                .foregroundStyle(WinPadTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(isoURL?.lastPathComponent ?? "Choose Windows 11 ARM64 ISO")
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

                Section("A16 iPad Hardware Tuning") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Memory (RAM)")
                            Spacer()
                            Text("\(Int(ramMB)) MB")
                                .fontWeight(.semibold)
                                .foregroundStyle(ramWarning == nil ? WinPadTheme.accent : WinPadTheme.warning)
                        }
                        Slider(value: $ramMB, in: 2048...4608, step: 512)
                        if let ramWarning {
                            Text(ramWarning)
                                .font(.caption)
                                .foregroundStyle(WinPadTheme.warning)
                        } else {
                            Text("Recommended: 4096 MB for Windows 11 on a 6 GB A16 iPad.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Stepper("CPU Cores: \(cpuCores)", value: $cpuCores, in: 2...6)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("NVMe Virtual Disk (Sparse)")
                            Spacer()
                            Text("\(Int(diskSizeGB)) GB")
                                .fontWeight(.semibold)
                        }
                        Slider(value: $diskSizeGB, in: 32...128, step: 8)
                        Text("Uses disk space only as Windows writes data.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Windows 11 Security & Peripherals") {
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
            .navigationTitle("New Windows 11 PC")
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
        }
    }

    private func createPC() {
        var cfg = WinPadVMConfig.defaultWindows11(name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Windows 11 ARM64" : name)
        cfg.ramMB = Int(ramMB)
        cfg.cpuCores = cpuCores
        cfg.diskSizeGB = Int(diskSizeGB)
        cfg.tpmEnabled = tpmEnabled
        cfg.secureBootEnabled = secureBootEnabled
        cfg.audioEnabled = audioEnabled

        if let isoURL {
            let accessing = isoURL.startAccessingSecurityScopedResource()
            defer { if accessing { isoURL.stopAccessingSecurityScopedResource() } }
            if let bookmark = try? isoURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                cfg.isoFileName = isoURL.lastPathComponent
                cfg.isoBookmarkData = bookmark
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
