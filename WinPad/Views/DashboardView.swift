import SwiftUI

struct DashboardView: View {
    @EnvironmentObject private var jitManager: WinPadJITManager
    @EnvironmentObject private var store: WinPadStore
    @EnvironmentObject private var osDownloader: WinPadOSDownloader

    @State private var showNewVM = false
    @State private var showJITCenter = false
    @State private var showBootLog = false
    @State private var showOSDownloads = false
    @State private var downloadTargetVMID: UUID?
    @State private var editingVM: WinPadVMConfig?

    var body: some View {
        NavigationStack {
            ZStack {
                backgroundBackdrop

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        jitTelemetryHeader

                        if let crashReport = store.lastUnexpectedExitReport {
                            unexpectedExitBanner(crashReport)
                        }

                        if let adjustNote = store.runtimeAdjustmentNote {
                            adjustmentBanner(adjustNote)
                        }

                        if case .preparing(let status) = store.vmState {
                            activeBootBanner(status)
                        } else if case .error(let msg) = store.vmState {
                            errorBanner(msg)
                        }

                        if osDownloader.phase.isBusy || isDownloadFailed(osDownloader.phase) {
                            activeOSDownloadBanner
                        }

                        if store.vms.isEmpty {
                            emptyHeroCard
                        } else {
                            vmDeckGrid
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 10) {
                        WinPadLogoMark(size: 30)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("WinPad")
                                .font(.headline.weight(.bold))
                            Text("Windows 11 Workstation")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        downloadTargetVMID = nil
                        showOSDownloads = true
                    } label: {
                        Label("Get OS", systemImage: "arrow.down.circle.fill")
                    }
                    Button {
                        showJITCenter = true
                    } label: {
                        Label("JIT Engine", systemImage: "bolt.shield.fill")
                    }
                    Button {
                        showNewVM = true
                    } label: {
                        Label("New PC", systemImage: "plus.rectangle.fill")
                    }
                }
            }
        }
        .sheet(isPresented: $showNewVM) {
            NewVMStudioView()
                .environmentObject(store)
                .environmentObject(osDownloader)
                .environmentObject(jitManager)
        }
        .sheet(isPresented: $showJITCenter) {
            JITCenterSheet()
                .environmentObject(jitManager)
                .environmentObject(store)
        }
        .sheet(isPresented: $showOSDownloads) {
            OSDownloadSheet(attachToVMID: downloadTargetVMID)
                .environmentObject(osDownloader)
                .environmentObject(store)
                .environmentObject(jitManager)
        }
        .sheet(isPresented: $showBootLog) {
            BootLogSheet(logText: store.loadCombinedBootLog())
        }
        .sheet(item: $editingVM) { vm in
            VMSettingsSheet(vm: vm)
                .environmentObject(store)
                .environmentObject(osDownloader)
                .environmentObject(jitManager)
        }
        .fullScreenCover(isPresented: $store.showWorkspace) {
            ConsoleWorkspaceView()
                .environmentObject(store)
                .environmentObject(jitManager)
        }
        .onAppear {
            jitManager.refreshStatus()
        }
    }

    private var backgroundBackdrop: some View {
        ZStack {
            WinPadTheme.bgPrimary.ignoresSafeArea()
            Circle()
                .fill(WinPadTheme.fluentBlue.opacity(0.18))
                .frame(width: 440, height: 440)
                .blur(radius: 110)
                .offset(x: -160, y: -220)
            Circle()
                .fill(WinPadTheme.accent.opacity(0.12))
                .frame(width: 420, height: 420)
                .blur(radius: 120)
                .offset(x: 180, y: 240)
        }
    }

    private var jitTelemetryHeader: some View {
        GlassPanel {
            HStack(spacing: 14) {
                Image(systemName: jitIcon)
                    .font(.title2)
                    .foregroundStyle(jitColor)
                    .frame(width: 44, height: 44)
                    .background(jitColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(jitTitle)
                            .font(.subheadline.weight(.semibold))
                        if jitManager.isJITCurrentlyActive {
                            StatusPill(icon: "checkmark.seal.fill", text: "JIT Active", color: WinPadTheme.success)
                        }
                    }
                    Text(jitSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer()

                Button {
                    showJITCenter = true
                } label: {
                    Text(jitManager.hasPairingFile ? "JIT Center" : "Setup JIT")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(WinPadTheme.accent.opacity(0.18), in: Capsule())
                        .overlay(Capsule().strokeBorder(WinPadTheme.accent.opacity(0.45), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .padding(14)
        }
    }

    private var jitIcon: String {
        if jitManager.isJITCurrentlyActive { return "bolt.fill" }
        if !jitManager.hasGetTaskAllow { return "exclamationmark.triangle.fill" }
        if jitManager.method == .builtIn && !jitManager.hasPairingFile { return "key.fill" }
        return "bolt.shield.fill"
    }

    private var jitColor: Color {
        if jitManager.isJITCurrentlyActive { return WinPadTheme.success }
        if !jitManager.hasGetTaskAllow || (jitManager.method == .builtIn && !jitManager.hasPairingFile) {
            return WinPadTheme.warning
        }
        return WinPadTheme.accent
    }

    private var jitTitle: String {
        switch jitManager.method {
        case .builtIn: return "Built-In JIT Engine (StikJIT)"
        case .stikDebug: return "External StikDebug Fallback"
        case .none: return "Safe TCI Engine (No JIT)"
        }
    }

    private var jitSubtitle: String {
        if jitManager.method == .none {
            return "No-JIT threaded interpreter active. Slower than JIT, but boots on locked TXM devices without LocalDevVPN."
        }
        if jitManager.isJITCurrentlyActive {
            return "Debugger attached/blessed. Ready to boot Windows 11 at full TCG JIT speed."
        }
        if !jitManager.hasGetTaskAllow {
            return "Missing get-task-allow entitlement. Sideload via AltStore — or switch to Safe TCI Engine in JIT Center."
        }
        if jitManager.method == .builtIn && !jitManager.hasPairingFile {
            return "Import your pairing file in JIT Center (with LocalDevVPN) or switch to Safe TCI Engine to test boot without JIT."
        }
        return "Automatic on-boot JIT attach armed. Keep LocalDevVPN turned ON before tapping Boot."
    }

    private func activeBootBanner(_ message: String) -> some View {
        GlassPanel {
            HStack(spacing: 12) {
                ProgressView()
                    .tint(WinPadTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Starting \(store.activeConfig?.name ?? "VM") Session")
                        .font(.subheadline.weight(.semibold))
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(14)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        GlassPanel {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "xmark.octagon.fill")
                    .foregroundStyle(WinPadTheme.danger)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Boot Failed")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(WinPadTheme.danger)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Button("View Boot Log") {
                            showBootLog = true
                        }
                        .font(.caption.weight(.semibold))
                        if let vm = store.vms.first(where: { $0.id == store.activeVMID }) ?? store.vms.first,
                           !vm.useSafeTCIEngine && jitManager.method != .none {
                            Button("Boot via Safe TCI (No JIT)") {
                                var copy = vm
                                copy.useSafeTCIEngine = true
                                try? store.save(copy)
                                Task { await store.boot(config: copy, jitManager: jitManager) }
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(WinPadTheme.accent)
                        }
                    }
                }
                Spacer()
                Button("Dismiss") {
                    store.vmState = .stopped
                }
                .font(.caption.weight(.semibold))
            }
            .padding(14)
        }
    }

    private func unexpectedExitBanner(_ snippet: String) -> some View {
        GlassPanel {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(WinPadTheme.warning)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Previous Session Closed Unexpectedly")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(WinPadTheme.warning)
                    Text(snippet)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                    Button("Open Full Boot Log") {
                        showBootLog = true
                    }
                    .font(.caption.weight(.semibold))
                }
                Spacer()
                Button("Dismiss") {
                    store.dismissUnexpectedExitReport()
                }
                .font(.caption.weight(.semibold))
            }
            .padding(14)
        }
    }

    private func adjustmentBanner(_ note: String) -> some View {
        GlassPanel {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "memorychip")
                    .foregroundStyle(WinPadTheme.accent)
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(12)
        }
    }

    private var emptyHeroCard: some View {
        GlassPanel(cornerRadius: 24) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    WinPadLogoMark(size: 52)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("1-Click Alpine Desktop or Windows 11 PC")
                            .font(.title2.weight(.bold))
                        Text("ARM64 UEFI · Auto-XFCE Desktop Installer · Built-In JIT & Safe TCI")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Text("WinPad tunes your device (\(WinPadDeviceProfile.current.displayName)) automatically. Start with 1-Click Alpine Desktop to auto-install a full XFCE4 Linux desktop with Firefox, Terminal & SPICE clipboard support — or create a custom Windows 11 VM.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                HStack(spacing: 12) {
                    if let rec = WinPadOSDownloader.catalog.first(where: { $0.isRecommendedOneClick }) {
                        Button {
                            Task {
                                if let readyVM = await osDownloader.startOneClickDownload(
                                    os: rec,
                                    attachToVMID: nil,
                                    store: store,
                                    jitManager: jitManager
                                ) {
                                    await store.boot(config: readyVM, jitManager: jitManager)
                                }
                            }
                        } label: {
                            Label("1-Click Install Alpine Desktop", systemImage: "desktopcomputer.and.arrow.down")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .background(
                                    LinearGradient(
                                        colors: [WinPadTheme.accent, WinPadTheme.fluentBlue],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                )
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(osDownloader.phase.isBusy)
                    }

                    Button {
                        downloadTargetVMID = nil
                        showOSDownloads = true
                    } label: {
                        Label("All OS Images", systemImage: "opticaldisc")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        showNewVM = true
                    } label: {
                        Label("Custom PC", systemImage: "plus.circle")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(24)
        }
    }

    private var vmDeckGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 16)], spacing: 16) {
            ForEach(store.vms) { vm in
                vmCard(vm)
            }
        }
    }

    private func vmCard(_ vm: WinPadVMConfig) -> some View {
        GlassPanel(cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    HStack(spacing: 12) {
                        WinPadLogoMark(size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(vm.name)
                                .font(.headline.weight(.bold))
                            Text("ARM64 · \(vm.ramMB) MB · \(vm.cpuCores) vCPU")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button {
                        editingVM = vm
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .padding(8)
                            .background(Color.white.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                }

                FlowSpecsRow(vm: vm, diskUsed: store.diskUsedDescription(for: vm.id))

                HStack(spacing: 10) {
                    Button {
                        Task {
                            await store.boot(config: vm, jitManager: jitManager)
                        }
                    } label: {
                        HStack {
                            Image(systemName: "play.fill")
                            Text(bootButtonLabel(for: vm))
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(
                            LinearGradient(
                                colors: [WinPadTheme.accent, WinPadTheme.fluentBlue],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.vmState.isBusy || store.vmState == .running)

                    if vm.isoFileName == nil && !vm.isAlpineDesktopReady {
                        Button {
                            downloadTargetVMID = vm.id
                            showOSDownloads = true
                        } label: {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.title3)
                                .padding(10)
                                .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
        }
    }

    private func bootButtonLabel(for vm: WinPadVMConfig) -> String {
        if vm.osKind == .linuxAlpine {
            if vm.isAlpineDesktopReady {
                return "Boot Alpine Desktop"
            }
            if vm.isAlpineDesktopPendingInstall {
                return "Auto-Install & Boot Desktop"
            }
            return "Boot Alpine Console"
        }
        return "Boot \(vm.osKind == .windows11 ? "Windows 11" : vm.osKind.label)"
    }

    private func isDownloadFailed(_ phase: WinPadOSDownloadPhase) -> Bool {
        if case .failed = phase { return true }
        return false
    }

    @ViewBuilder
    private var activeOSDownloadBanner: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if case .failed = osDownloader.phase {
                        Label("OS Download Failed", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(WinPadTheme.danger)
                    } else {
                        Label("Downloading Recommended OS...", systemImage: "arrow.down.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(WinPadTheme.accent)
                    }
                    Spacer()
                    if case .failed = osDownloader.phase {
                        Button("Dismiss") {
                            osDownloader.cancelActiveDownload()
                        }
                        .font(.caption.weight(.semibold))
                    } else {
                        Button("Details") {
                            downloadTargetVMID = nil
                            showOSDownloads = true
                        }
                        .font(.caption.weight(.semibold))
                    }
                }
                if case .downloading(_, let fraction, let written, let expected, _) = osDownloader.phase {
                    ProgressView(value: fraction)
                    Text(expected > 0
                        ? "\(ByteCountFormatter.string(fromByteCount: written, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: expected, countStyle: .file))"
                        : ByteCountFormatter.string(fromByteCount: written, countStyle: .file))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else if case .resolving(let msg) = osDownloader.phase {
                    Text(msg).font(.caption).foregroundStyle(.secondary)
                } else if case .verifying(let msg) = osDownloader.phase {
                    Text(msg).font(.caption).foregroundStyle(.secondary)
                } else if case .failed(let errMsg) = osDownloader.phase {
                    Text(errMsg).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(14)
        }
    }
}

private struct FlowSpecsRow: View {
    let vm: WinPadVMConfig
    let diskUsed: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if vm.isAlpineDesktopReady {
                    StatusPill(icon: "desktopcomputer", text: "XFCE Ready", color: WinPadTheme.success)
                } else if vm.isAlpineDesktopPendingInstall {
                    StatusPill(icon: "wand.and.stars", text: "Auto-Desktop", color: WinPadTheme.accent)
                } else {
                    StatusPill(
                        icon: vm.tpmEnabled ? "lock.shield.fill" : "lock.slash",
                        text: vm.tpmEnabled ? "TPM 2.0" : "No TPM",
                        color: vm.tpmEnabled ? WinPadTheme.success : .secondary
                    )
                }
                StatusPill(
                    icon: "internaldrive.fill",
                    text: "\(diskUsed) / \(vm.diskSizeGB) GB",
                    color: WinPadTheme.accent
                )
            }
            if vm.isAlpineDesktopReady {
                Label("Installed NVMe XFCE4 Desktop (user: alpine · auto-login)", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(WinPadTheme.success)
                    .lineLimit(1)
            } else if let iso = vm.isoFileName {
                Label(
                    vm.isAlpineDesktopPendingInstall ? "Auto-Install ISO: \(iso)" : "ISO: \(iso)",
                    systemImage: "opticaldisc.fill"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            } else {
                Label("No ISO attached (boots from virtual NVMe disk)", systemImage: "opticaldisc")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct BootLogSheet: View {
    @Environment(\.dismiss) private var dismiss
    let logText: String
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(logText)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("WinPad Boot Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(copied ? "Copied" : "Copy") {
                        UIPasteboard.general.string = logText
                        copied = true
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
