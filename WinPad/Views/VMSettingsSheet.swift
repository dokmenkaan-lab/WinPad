import SwiftUI
import UniformTypeIdentifiers

struct VMSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: WinPadStore
    @EnvironmentObject private var osDownloader: WinPadOSDownloader
    @EnvironmentObject private var jitManager: WinPadJITManager

    @State var vm: WinPadVMConfig
    @State private var showISOPicker = false
    @State private var showOSDownloader = false
    @State private var showDeleteConfirm = false
    @State private var alertMessage: String?

    private let profile = WinPadDeviceProfile.current

    var body: some View {
        NavigationStack {
            Form {
                Section("Identity") {
                    TextField("PC Name", text: $vm.name)
                    HStack {
                        Text("Virtual Disk")
                        Spacer()
                        Text("\(store.diskUsedDescription(for: vm.id)) / \(vm.diskSizeGB) GB")
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Hardware") {
                    Button {
                        vm.ramMB = profile.recommendedRAMMB
                        vm.cpuCores = profile.recommendedCores
                        vm.displayAdapter = .virtioRamfb
                    } label: {
                        Label(
                            "Use Recommended for \(profile.displayName) (\(profile.recommendedRAMMB) MB · \(profile.recommendedCores) Cores)",
                            systemImage: "wand.and.stars"
                        )
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            Text("RAM")
                            Spacer()
                            Text("\(vm.ramMB) MB")
                                .foregroundStyle(vm.ramMB > profile.safeMaxRAMMB ? WinPadTheme.warning : .primary)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(vm.ramMB) },
                                set: { vm.ramMB = Int($0) }
                            ),
                            in: 512...Double(max(profile.sliderMaxRAMMB, vm.ramMB)),
                            step: 256
                        )
                        if vm.ramMB > profile.safeMaxRAMMB {
                            Text("Above \(profile.safeMaxRAMMB) MB safe limit on \(profile.physicalMemoryGB) GB device.")
                                .font(.caption)
                                .foregroundStyle(WinPadTheme.warning)
                        }
                    }
                    Stepper("CPU Cores: \(vm.cpuCores)", value: $vm.cpuCores, in: 2...profile.maxSliderCores)
                    Picker("Display Adapter", selection: $vm.displayAdapter) {
                        ForEach(WinPadDisplayAdapter.allCases) { adapter in
                            Text(adapter.title).tag(adapter)
                        }
                    }
                    Text(vm.displayAdapter.shortNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("Safe TCI Engine (Bypass JIT)", isOn: $vm.useSafeTCIEngine)
                    Toggle("TPM 2.0 (swtpm)", isOn: $vm.tpmEnabled)
                    Toggle("UEFI Secure Boot", isOn: $vm.secureBootEnabled)
                    Toggle("Audio (SPICE HDA)", isOn: $vm.audioEnabled)
                    Toggle("Clipboard Sharing", isOn: $vm.clipboardEnabled)
                }

                Section("ISO Drive (USB)") {
                    Button {
                        showOSDownloader = true
                    } label: {
                        Label("1-Click Download & Attach OS", systemImage: "arrow.down.circle.fill")
                    }
                    Button {
                        showISOPicker = true
                    } label: {
                        Label(vm.isoFileName ?? "Attach ISO from Files", systemImage: "opticaldisc")
                    }
                    if vm.isoFileName != nil {
                        Button("Eject ISO", role: .destructive) {
                            vm.localISOFileName = nil
                            vm.isoFileName = nil
                            vm.isoBookmarkData = nil
                        }
                    }
                }

                if vm.osKind == .linuxAlpine {
                    Section("Alpine Desktop Automation") {
                        Toggle("Auto-Install XFCE Desktop", isOn: $vm.alpineAutoInstallDesktop)
                        HStack {
                            Text("Desktop State")
                            Spacer()
                            Text(
                                vm.alpineInstallCompleted ? "Installed (Boots Direct NVMe)"
                                    : (vm.alpineAutoInstallDesktop ? "Will Auto-Install on Boot" : "Console / Manual")
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        if vm.alpineInstallCompleted || !vm.alpineAutoInstallDesktop {
                            Button("Reinstall XFCE Desktop on Next Boot") {
                                do {
                                    try store.save(vm)
                                    try store.resetAlpineAutoInstall(for: vm.id)
                                    if let updated = store.vms.first(where: { $0.id == vm.id }) {
                                        vm = updated
                                    }
                                    alertMessage = "Auto-desktop installer armed cleanly for the next boot."
                                } catch {
                                    alertMessage = error.localizedDescription
                                }
                            }
                        }
                    }
                }

                Section("Maintenance") {
                    Button("Reset UEFI NVRAM Variables") {
                        do {
                            try store.resetUEFIVariables(for: vm)
                            alertMessage = "UEFI NVRAM variables reset."
                        } catch {
                            alertMessage = error.localizedDescription
                        }
                    }
                    Button("Delete VM", role: .destructive) {
                        showDeleteConfirm = true
                    }
                }

                if let alertMessage {
                    Section {
                        Text(alertMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("PC Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        try? store.save(vm)
                        dismiss()
                    }
                }
            }
            .fileImporter(
                isPresented: $showISOPicker,
                allowedContentTypes: [UTType(filenameExtension: "iso") ?? .diskImage, .data],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    let accessing = url.startAccessingSecurityScopedResource()
                    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                    if let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                        vm.localISOFileName = nil
                        vm.isoFileName = url.lastPathComponent
                        vm.isoBookmarkData = bookmark
                    }
                }
            }
            .sheet(isPresented: $showOSDownloader) {
                OSDownloadSheet(attachToVMID: vm.id)
                    .environmentObject(osDownloader)
                    .environmentObject(store)
                    .environmentObject(jitManager)
            }
            .onChange(of: store.vms) { _, updatedList in
                if let synced = updatedList.first(where: { $0.id == vm.id }) {
                    vm.localISOFileName = synced.localISOFileName
                    vm.isoFileName = synced.isoFileName
                    vm.isoBookmarkData = synced.isoBookmarkData
                    vm.alpineAutoInstallDesktop = synced.alpineAutoInstallDesktop
                    vm.alpineInstallCompleted = synced.alpineInstallCompleted
                }
            }
            .confirmationDialog("Delete \(vm.name)?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("Delete Virtual Disk & Config", role: .destructive) {
                    store.deleteVM(vm.id)
                    dismiss()
                }
            }
        }
    }
}
