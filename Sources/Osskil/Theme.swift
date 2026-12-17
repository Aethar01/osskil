import SwiftUI

enum OsskilTheme {
    static let coral = Color(red: 0.93, green: 0.43, blue: 0.48)
    static let violet = Color(red: 0.72, green: 0.48, blue: 0.95)
    static let sky = Color(red: 0.44, green: 0.66, blue: 0.86)
    static let mint = Color(red: 0.34, green: 0.78, blue: 0.56)
    static let amber = Color(red: 0.92, green: 0.74, blue: 0.38)
}

struct OsskilLogoMark: View {
    var size: CGFloat = 24
    var tint: Color = OsskilTheme.coral

    private let bars: [CGFloat] = [0.30, 0.58, 0.86, 0.54, 0.28]

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(white: 0.19), Color(white: 0.10)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                )

            HStack(spacing: max(1.2, size * 0.06)) {
                ForEach(0..<bars.count, id: \.self) { i in
                    Capsule(style: .continuous)
                        .fill(tint)
                        .frame(width: max(1.8, size * 0.095), height: size * 0.58 * bars[i])
                }
            }
        }
        .frame(width: size, height: size)
    }
}

struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.72))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

struct CardDivider: View {
    var body: some View {
        Divider()
            .opacity(0.55)
            .padding(.vertical, 9)
    }
}

struct StatusPillBadge: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.caption2.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.14), in: Capsule())
        .foregroundStyle(color)
    }
}

struct KeyCapBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
            )
    }
}
