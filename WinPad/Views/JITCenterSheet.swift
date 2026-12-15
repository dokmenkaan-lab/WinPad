import SwiftUI
import UniformTypeIdentifiers

struct JITCenterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var jitManager: WinPadJITManager
    @EnvironmentObject private var store: WinPadStore

    @State private var showPairingImporter = false
    @State private var showBootLog = false
    @State private var importError: String?
    private let profile = WinPadDeviceProfile.current

    var body: some View {
        NavigationStack {
            List {
                Section("Acquisition Method") {
                    Picker("JIT Method", selection: $jitManager.method) {
                        ForEach(WinPadJITMethod.allCases) { m in
                            Text(m.title).tag(m)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()

                    if jitManager.method == .stikDebug {
                        Text("Open external StikDebug manually only if you want StikDebug to manage pairing outside WinPad. TXM devices receive script-name=legacy.js automatically.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if jitManager.method == .none {
                        Text("Safe TCI Mode runs qemu-aarch64-tci (Threaded Interpreter) built without dynamic WX codegen. No VPN, no pairing file, and no TXM JIT script are required.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Environment Diagnostics") {
                    statusRow(
                        label: "get-task-allow Entitlement",
                        value: jitManager.hasGetTaskAllow ? "Present" : "Missing",
                        ok: jitManager.hasGetTaskAllow
                    )
                    statusRow(
                        label: "Increased Memory Limit",
                        value: profile.hasIncreasedMemoryLimit ? "Granted" : "Stripped (Free AltStore)",
                        ok: profile.hasIncreasedMemoryLimit
                    )
                    statusRow(
                        label: "Free Jetsam Headroom",
                        value: profile.availableMemoryMB > 0 ? "\(profile.availableMemoryMB) MB" : "Unknown",
                        ok: profile.availableMemoryMB == 0 || profile.availableMemoryMB >= 1900
                    )
                    statusRow(
                        label: "Pairing File (Documents/StikJIT)",
                        value: jitManager.hasPairingFile ? "Imported" : "Not Found",
                        ok: jitManager.hasPairingFile
                    )
                    statusRow(
                        label: "TXM / SPTM",
                        value: txmLabel,
                        ok: jitManager.txmPresent != nil
                    )
                    statusRow(
                        label: "Developer Disk Image (DDI)",
                        value: ddiLabel,
                        ok: jitManager.ddiMounted == true
                    )
                    statusRow(
                        label: "LocalDevVPN (10.7.0.1:49152)",
                        value: tunnelLabel,
                        ok: jitManager.tunnelStatus == .reachable
                    )
                }

                if jitManager.method == .builtIn {
                    Section("Built-In JIT Controls") {
                        Button {
                            showPairingImporter = true
                        } label: {
                            Label(
                                jitManager.hasPairingFile ? "Replace Pairing File (.plist / .mobiledevicepairing)" : "Import Pairing File",
                                systemImage: "doc.badge.plus"
                            )
                        }

                        Button {
                            Task {
                                await jitManager.checkLoopbackTunnel()
                                await jitManager.prepareDevice()
                            }
                        } label: {
                            HStack {
                                Label("Prepare Device & Mount DDI", systemImage: "bolt.shield")
                                Spacer()
                                if jitManager.isWorking {
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(jitManager.isWorking)

                        Button {
                            Task { await jitManager.checkLoopbackTunnel() }
                        } label: {
                            Label("Test LocalDevVPN Connection", systemImage: "network")
                        }

                        Toggle("Force Legacy JIT Script", isOn: $jitManager.forceScript)

                        Button(role: .destructive) {
                            Task { await jitManager.resetDDICache() }
                        } label: {
                            Label("Reset Cached Developer Disk Image", systemImage: "trash")
                        }
                        .disabled(jitManager.isWorking)
                    }

                    Section("How Built-In JIT Works") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("1. Enable Developer Mode in iPadOS Privacy & Security.")
                            Text("2. Generate a pairing file once on PC (iloader / idevice_pair) and import it above (or drop pairingFile.plist into WinPad via Files/Finder).")
                            Text("3. Turn ON LocalDevVPN from the App Store before booting.")
                            Text("4. Tap Boot Windows 11 — WinPad attaches its own internal StikJIT helper extension and blesses QEMU automatically without leaving the app.")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                if let importError {
                    Section {
                        Text(importError)
                            .font(.caption)
                            .foregroundStyle(WinPadTheme.danger)
                    }
                }

                Section("Status & Live Transcript") {
                    Text(jitManager.lastStatusMessage)
                        .font(.caption.weight(.medium))
                    Button {
                        showBootLog = true
                    } label: {
                        Label("Inspect Last QEMU Boot Log", systemImage: "doc.text.magnifyingglass")
                    }
                    if !jitManager.logs.isEmpty {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(jitManager.logs.enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .frame(maxHeight: 180)
                        Button("Clear Log") { jitManager.clearLogs() }
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("Built-In JIT Center")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showPairingImporter,
                allowedContentTypes: [
                    UTType(filenameExtension: "mobiledevicepairing") ?? .propertyList,
                    .propertyList,
                    .xml,
                    .data
                ],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    do {
                        try jitManager.importPairingFile(from: url)
                        importError = nil
                    } catch {
                        importError = error.localizedDescription
                    }
                case .failure(let error):
                    importError = error.localizedDescription
                }
            }
            .sheet(isPresented: $showBootLog) {
                BootLogSheet(logText: store.loadCombinedBootLog())
            }
            .onAppear {
                jitManager.refreshStatus()
                Task {
                    await jitManager.probeTXMIfNeeded()
                    await jitManager.checkLoopbackTunnel()
                }
            }
        }
    }

    private var txmLabel: String {
        switch jitManager.txmPresent {
        case .some(true): return "Present (iOS 26/27 Hardware)"
        case .some(false): return "Not Present"
        case .none: return "Run Prepare to Detect"
        }
    }

    private var ddiLabel: String {
        switch jitManager.ddiMounted {
        case .some(true): return "Mounted"
        case .some(false): return "Not Mounted"
        case .none: return "Unknown"
        }
    }

    private var tunnelLabel: String {
        switch jitManager.tunnelStatus {
        case .unknown: return "Not Checked"
        case .checking: return "Checking..."
        case .reachable: return "Connected"
        case .unreachable: return "Offline"
        }
    }

    private func statusRow(label: String, value: String, ok: Bool) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
            Spacer()
            Text(value)
                .font(.caption.weight(.semibold))
                .foregroundStyle(ok ? WinPadTheme.success : WinPadTheme.warning)
        }
    }
}
