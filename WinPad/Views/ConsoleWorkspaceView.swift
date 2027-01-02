import SwiftUI

private enum WinPadDiagnosticsTab: String, CaseIterable, Identifiable {
    case serial = "UEFI Serial"
    case logs = "Boot & QEMU Log"

    var id: String { rawValue }
}

struct ConsoleWorkspaceView: View {
    @EnvironmentObject private var store: WinPadStore
    @EnvironmentObject private var jitManager: WinPadJITManager

    @State private var touchMode: WinPadTouchMode = .direct
    @State private var dockExpanded: Bool = true
    @State private var controllerRef: WinPadDisplayController?
    @State private var hasActiveGuestVideo: Bool = false
    @State private var bypassWaitingOverlay: Bool = false
    @State private var forceDiagnosticsOverlay: Bool = false
    @State private var selectedTab: WinPadDiagnosticsTab = .serial
    @State private var serialCommandInput: String = ""

    private var shouldShowBootStage: Bool {
        if forceDiagnosticsOverlay {
            return true
        }
        return !hasActiveGuestVideo && !bypassWaitingOverlay
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            MetalDisplayRepresentable(
                display: store.activeDisplay,
                input: store.activeInput,
                touchMode: touchMode,
                controllerRef: $controllerRef,
                onVideoActivityChanged: { active in
                    hasActiveGuestVideo = active
                }
            )
            .ignoresSafeArea()

            if shouldShowBootStage {
                bootAndRecoveryStage
                    .transition(.opacity)
            }

            VStack {
                actionDock
                    .padding(.top, 8)
                if !shouldShowBootStage,
                   let alpineProgress = store.alpineInstallProgress,
                   !alpineProgress.isCompleted {
                    alpineLiveProgressBanner(alpineProgress)
                        .padding(.top, 6)
                }
                Spacer()
                if !shouldShowBootStage && !hasActiveGuestVideo {
                    liveDisplayStatusBanner
                        .padding(.bottom, 12)
                }
            }
            .padding(.horizontal, 14)
        }
        .statusBarHidden(true)
        .onChange(of: store.activeDisplay == nil) { _, isNil in
            if isNil {
                hasActiveGuestVideo = false
                bypassWaitingOverlay = false
            }
        }
    }

    private var bootAndRecoveryStage: some View {
        ZStack {
            Color(red: 0.05, green: 0.06, blue: 0.09)
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Spacer(minLength: 52)
                    elapsedHeaderContainer
                    if let alpineProgress = store.alpineInstallProgress {
                        alpineInstallProgressCard(alpineProgress)
                    }
                    jitWarningBanner
                    runtimeAdjustmentBanner
                    recoveryControlsCard
                    diagnosticsLogCard
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
    }

    private var elapsedHeaderContainer: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let start = store.bootStartedAt ?? context.date
            let elapsed = Int(max(0, context.date.timeIntervalSince(start)))
            let isSlow = !hasActiveGuestVideo && elapsed >= 15
            bootHeaderCard(elapsed: elapsed, isSlow: isSlow)
        }
    }

    private func bootHeaderCard(elapsed: Int, isSlow: Bool) -> some View {
        HStack(spacing: 12) {
            WinPadLogoMark(size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(store.activeConfig?.name ?? "Windows 11 ARM64")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(statusHeadline(elapsed: elapsed, isSlow: isSlow))
                    .font(.caption)
                    .foregroundStyle(isSlow ? WinPadTheme.warning : Color.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                engineBadge
                Text("\(elapsed)s")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
    }

    @ViewBuilder
    private var jitWarningBanner: some View {
        if let jitError = jitManager.lastBackgroundJITError, !jitError.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("JIT Blessing Issue Detected: \(jitError)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WinPadTheme.danger)
                Button("Switch Immediately to Safe TCI Engine (No JIT)") {
                    Task {
                        await store.relaunchActiveVM(jitManager: jitManager) { cfg in
                            cfg.useSafeTCIEngine = true
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
                .font(.caption)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WinPadTheme.danger.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func alpineInstallProgressCard(_ progress: WinPadAlpineInstallProgress) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Alpine Auto-Desktop Installer", systemImage: "desktopcomputer.and.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(progress.errorMessage == nil ? WinPadTheme.accent : WinPadTheme.danger)
                Spacer()
                Text("\(progress.percent)%")
                    .font(.system(.caption, design: .monospaced).weight(.bold))
                    .foregroundStyle(.white)
            }

            ProgressView(value: Double(progress.percent), total: 100.0)
                .tint(progress.errorMessage == nil ? WinPadTheme.accent : WinPadTheme.danger)

            Text(progress.errorMessage ?? progress.message)
                .font(.caption)
                .foregroundStyle(progress.errorMessage == nil ? .white : WinPadTheme.danger)

            Text("Auto-login user: alpine  ·  Password: alpine  ·  Desktop reboots automatically when finished.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
    }

    private func alpineLiveProgressBanner(_ progress: WinPadAlpineInstallProgress) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .tint(.white)
            VStack(alignment: .leading, spacing: 2) {
                Text("Installing Alpine XFCE Desktop (\(progress.percent)%)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                Text(progress.errorMessage ?? progress.message)
                    .font(.caption2)
                    .foregroundStyle(progress.errorMessage == nil ? .secondary : WinPadTheme.danger)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
    }

    private var liveDisplayStatusBanner: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .tint(.white)
            VStack(alignment: .leading, spacing: 2) {
                Text(jitManager.lastBackgroundJITError != nil
                    ? "JIT Blessing Failed — Tap Diagnostics"
                    : "Waiting for UEFI pixels (\(store.displayResolutionText) · \(store.displayFrameCount) updates)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text("QMP: \(store.qmpExecutionStatus) · Serial: \(store.serialConsoleText.count) chars")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button("Diagnostics") {
                forceDiagnosticsOverlay = true
            }
            .buttonStyle(.borderedProminent)
            .font(.caption2.weight(.semibold))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
    }

    @ViewBuilder
    private var runtimeAdjustmentBanner: some View {
        if let adjustment = store.runtimeAdjustmentNote {
            Text(adjustment)
                .font(.caption)
                .foregroundStyle(WinPadTheme.warning)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(WinPadTheme.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var recoveryControlsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    hasActiveGuestVideo ? "Display Stage Controls" : "Display Bypass & Boot Recovery",
                    systemImage: "wrench.and.screwdriver.fill"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                Spacer()
                if let adapter = store.activeConfig?.displayAdapter {
                    Text("\(adapter.rawValue) · \(store.displayResolutionText) · \(store.displayFrameCount)f")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    StatusPill(icon: "cpu", text: store.qmpExecutionStatus, color: WinPadTheme.fluentBlue)
                    StatusPill(icon: "rectangle.on.rectangle", text: store.displayResolutionText, color: .cyan)
                    StatusPill(icon: "text.alignleft", text: "Serial \(store.serialConsoleText.count)c", color: store.serialConsoleText.isEmpty ? .gray : WinPadTheme.success)
                }
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 10)], spacing: 10) {
                recoveryButton(
                    title: forceDiagnosticsOverlay ? "Return to Display" : "Bypass Waiting Screen",
                    subtitle: "Show live framebuffer directly",
                    icon: "eye.fill",
                    tint: WinPadTheme.accent
                ) {
                    bypassWaitingOverlay = true
                    forceDiagnosticsOverlay = false
                }

                recoveryButton(
                    title: "Send Wake / ISO Key",
                    subtitle: "Presses Space, Enter & Esc",
                    icon: "keyboard",
                    tint: .cyan
                ) {
                    controllerRef?.tapKey(0x39)
                    controllerRef?.tapKey(0x1C)
                    controllerRef?.tapKey(0x01)
                }

                if !store.activeSessionUsesTCI {
                    recoveryButton(
                        title: "Bypass JIT -> Safe TCI",
                        subtitle: "Boot No-JIT engine immediately",
                        icon: "tortoise.fill",
                        tint: .teal
                    ) {
                        Task {
                            await store.relaunchActiveVM(jitManager: jitManager) { cfg in
                                cfg.useSafeTCIEngine = true
                            }
                        }
                    }
                }

                displaySwitchMenu
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
    }

    private var displaySwitchMenu: some View {
        Menu {
            ForEach(WinPadDisplayAdapter.allCases) { adapter in
                Button {
                    Task {
                        await store.relaunchActiveVM(jitManager: jitManager) { cfg in
                            cfg.displayAdapter = adapter
                        }
                    }
                } label: {
                    if store.activeConfig?.displayAdapter == adapter {
                        Label(adapter.title, systemImage: "checkmark")
                    } else {
                        Text(adapter.title)
                    }
                }
            }
            Divider()
            Button("Safe Mode (Safe TCI + RamFB, No TPM)") {
                Task {
                    await store.relaunchActiveVM(jitManager: jitManager) { cfg in
                        cfg.useSafeTCIEngine = true
                        cfg.tpmEnabled = false
                        cfg.secureBootEnabled = false
                        cfg.displayAdapter = .ramfb
                    }
                }
            }
            Button("Safe Display Only (RamFB, Keep Engine)") {
                Task {
                    await store.relaunchActiveVM(jitManager: jitManager) { cfg in
                        cfg.displayAdapter = .ramfb
                    }
                }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "display")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(WinPadTheme.warning)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Switch Display & Reboot")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("RamFB / VirtIO / Safe Mode")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(10)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        }
    }

    private var diagnosticsLogCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Console Source", selection: $selectedTab) {
                ForEach(WinPadDiagnosticsTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)

            if selectedTab == .serial {
                serialLogPanel
            } else {
                qemuLogPanel
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
    }

    private var serialLogPanel: some View {
        VStack(spacing: 8) {
            let serialEmpty = store.serialConsoleText.isEmpty
            let placeholder = "Waiting for EDK2 UEFI PL011 serial output on com.utmapp.terminal.0…\n(If silent under TXM JIT after ~15s, use 'Bypass JIT -> Safe TCI' above or verify LocalDevVPN.)"
            ScrollView {
                Text(serialEmpty ? placeholder : store.serialConsoleText)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(serialEmpty ? Color.secondary : Color.green)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(minHeight: 160, maxHeight: 240)
            .padding(10)
            .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack(spacing: 8) {
                TextField("Send UEFI serial command (e.g. exit)...", text: $serialCommandInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button("Send") {
                    store.sendSerialInput(serialCommandInput + "\r\n")
                    serialCommandInput = ""
                }
                .buttonStyle(.borderedProminent)
                .font(.caption)
                Button("Enter") {
                    store.sendSerialInput("\r\n")
                }
                .buttonStyle(.bordered)
                .font(.caption)
            }
        }
    }

    private var qemuLogPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if !store.vmConsoleLogs.isEmpty {
                    Text(store.vmConsoleLogs.joined(separator: "\n"))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !store.qemuRawOutputLines.isEmpty {
                    Divider().background(Color.white.opacity(0.15))
                    Text("=== QEMU / SPICE / QMP Output ===")
                        .font(.system(.caption2, design: .monospaced).weight(.bold))
                        .foregroundStyle(.cyan)
                    Text(store.qemuRawOutputLines.suffix(60).joined(separator: "\n"))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .textSelection(.enabled)
        }
        .frame(minHeight: 160, maxHeight: 240)
        .padding(10)
        .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func statusHeadline(elapsed: Int, isSlow: Bool) -> String {
        if hasActiveGuestVideo {
            return "Guest video output is active — tap 'Return to Display' anytime."
        }
        if isSlow {
            return "Waiting for UEFI graphics output (\(elapsed)s). Try Bypass Waiting Screen or Safe TCI."
        }
        return store.vmConsoleLogs.last ?? "Initializing Windows ARM64 UEFI & graphics…"
    }

    private func recoveryButton(
        title: String,
        subtitle: String,
        icon: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(10)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var engineBadge: some View {
        if store.activeSessionUsesTCI {
            StatusPill(icon: "tortoise.fill", text: "TCI (No JIT)", color: .teal)
        } else if jitManager.isJITCurrentlyActive {
            StatusPill(icon: "bolt.fill", text: "JIT", color: WinPadTheme.success)
        } else {
            StatusPill(icon: "exclamationmark.triangle.fill", text: "No JIT", color: WinPadTheme.warning)
        }
    }

    private var actionDock: some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(.spring(response: 0.28)) {
                    dockExpanded.toggle()
                }
            } label: {
                WinPadLogoMark(size: 26)
            }
            .buttonStyle(.plain)

            if dockExpanded {
                engineBadge

                Divider().frame(height: 18)

                Button {
                    if shouldShowBootStage {
                        bypassWaitingOverlay = true
                        forceDiagnosticsOverlay = false
                    } else {
                        forceDiagnosticsOverlay = true
                    }
                } label: {
                    Image(systemName: shouldShowBootStage ? "display" : "terminal.fill")
                        .font(.body.weight(.medium))
                }

                Button {
                    if controllerRef?.isFirstResponder == true {
                        controllerRef?.resignFirstResponder()
                    } else {
                        controllerRef?.becomeFirstResponder()
                    }
                } label: {
                    Image(systemName: "keyboard")
                        .font(.body.weight(.medium))
                }

                Button {
                    touchMode = (touchMode == .direct) ? .trackpad : .direct
                } label: {
                    Label(touchMode.label, systemImage: touchMode.icon)
                        .font(.caption.weight(.semibold))
                }

                Menu {
                    Button("Send Space (ISO Boot)") {
                        controllerRef?.tapKey(0x39)
                    }
                    Button("Send Enter") {
                        controllerRef?.tapKey(0x1C)
                    }
                    Button("Send Esc / F2 (UEFI Setup)") {
                        controllerRef?.tapKey(0x01)
                        controllerRef?.tapKey(0x3C)
                    }
                    Divider()
                    Button("Super / Start Key") {
                        controllerRef?.tapKey(0x15B)
                    }
                    Button("Ctrl + Alt + T (Linux Terminal)") {
                        controllerRef?.sendChord([0x1D, 0x38, 0x14])
                    }
                    Button("Ctrl + Alt + Del") {
                        controllerRef?.sendChord([0x1D, 0x38, 0x153])
                    }
                    Button("Alt + Tab") {
                        controllerRef?.sendChord([0x38, 0x0F])
                    }
                    Button("Shift + F10 (Setup CMD)") {
                        controllerRef?.sendChord([0x2A, 0x44])
                    }
                    Divider()
                    Button("Type OOBE\\BYPASSNRO + Enter") {
                        controllerRef?.sendString("OOBE\\BYPASSNRO\n")
                    }
                } label: {
                    Label("Keys", systemImage: "command")
                        .font(.caption.weight(.semibold))
                }

                Menu {
                    Button("Shut Down VM (ACPI)") {
                        Task { await store.powerDown() }
                    }
                    Button("Reset VM") {
                        Task { await store.resetVM() }
                    }
                    Divider()
                    Button("Force Stop", role: .destructive) {
                        Task { await store.forceStop() }
                    }
                } label: {
                    Image(systemName: "power")
                        .foregroundStyle(WinPadTheme.danger)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
    }
}
