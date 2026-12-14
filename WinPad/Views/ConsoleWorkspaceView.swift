import SwiftUI

struct ConsoleWorkspaceView: View {
    @EnvironmentObject private var store: WinPadStore
    @EnvironmentObject private var jitManager: WinPadJITManager

    @State private var touchMode: WinPadTouchMode = .direct
    @State private var dockExpanded: Bool = true
    @State private var controllerRef: WinPadDisplayController?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            MetalDisplayRepresentable(
                display: store.activeDisplay,
                input: store.activeInput,
                touchMode: touchMode,
                controllerRef: $controllerRef
            )
            .ignoresSafeArea()

            if store.activeDisplay == nil {
                VStack(spacing: 12) {
                    WinPadLogoMark(size: 56)
                    ProgressView()
                        .tint(WinPadTheme.accent)
                    Text("Initializing Windows Display Pipeline…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            VStack {
                actionDock
                    .padding(.top, 8)
                Spacer()
            }
            .padding(.horizontal, 14)
        }
        .statusBarHidden(true)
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
                StatusPill(
                    icon: jitManager.isJITCurrentlyActive ? "bolt.fill" : "tortoise.fill",
                    text: jitManager.isJITCurrentlyActive ? "JIT" : "Slow",
                    color: jitManager.isJITCurrentlyActive ? WinPadTheme.success : WinPadTheme.warning
                )

                Divider().frame(height: 18)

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
                    Button("Windows Key") {
                        controllerRef?.tapKey(0x15B)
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
                    Label("Win Keys", systemImage: "command")
                        .font(.caption.weight(.semibold))
                }

                Menu {
                    Button("Shut Down Windows (ACPI)") {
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
