import SwiftUI

enum WinPadTheme {
    static let bgPrimary = Color(red: 0.03, green: 0.05, blue: 0.09)
    static let bgElevated = Color(red: 0.06, green: 0.09, blue: 0.16)
    static let surface = Color(red: 0.09, green: 0.13, blue: 0.22).opacity(0.76)
    static let border = Color.white.opacity(0.11)
    static let accent = Color(red: 0.22, green: 0.74, blue: 0.97)   // Luminous Cyan
    static let fluentBlue = Color(red: 0.0, green: 0.47, blue: 0.83) // Windows Fluent Blue
    static let success = Color(red: 0.20, green: 0.83, blue: 0.60)
    static let warning = Color(red: 0.98, green: 0.75, blue: 0.14)
    static let danger = Color(red: 0.97, green: 0.44, blue: 0.44)
}

struct WinPadLogoMark: View {
    var size: CGFloat = 32

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [WinPadTheme.accent.opacity(0.25), WinPadTheme.fluentBlue.opacity(0.35)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .strokeBorder(WinPadTheme.accent.opacity(0.55), lineWidth: 1.5)
                )
                .frame(width: size, height: size)

            let pane = size * 0.24
            let gap = size * 0.07
            VStack(spacing: gap) {
                HStack(spacing: gap) {
                    RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: pane, height: pane)
                    RoundedRectangle(cornerRadius: 2).fill(.white.opacity(0.9)).frame(width: pane, height: pane)
                }
                HStack(spacing: gap) {
                    RoundedRectangle(cornerRadius: 2).fill(.white.opacity(0.9)).frame(width: pane, height: pane)
                    RoundedRectangle(cornerRadius: 2).fill(WinPadTheme.accent).frame(width: pane, height: pane)
                }
            }
        }
    }
}

struct GlassPanel<Content: View>: View {
    var cornerRadius: CGFloat = 18
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(WinPadTheme.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(WinPadTheme.border, lineWidth: 1)
                    )
            )
    }
}

struct StatusPill: View {
    let icon: String
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
            Text(text)
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.16), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.4), lineWidth: 1))
        .foregroundStyle(color)
    }
}
