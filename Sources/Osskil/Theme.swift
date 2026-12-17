import AppKit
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

/// Renders Osskil's custom 5-bar monochrome template waveform icon for the macOS menu bar.
@MainActor
enum MenuBarIconRenderer {
    enum Variant {
        case idle
        case recording
        case transcribing
        case warning
    }

    private static var cache: [Variant: NSImage] = [:]

    static func image(for variant: Variant) -> NSImage {
        if let cached = cache[variant] { return cached }
        let rendered = render(variant)
        cache[variant] = rendered
        return rendered
    }

    private static func render(_ variant: Variant) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }

            let heights: [CGFloat]
            let color: NSColor
            switch variant {
            case .idle:
                heights = [4.5, 9.0, 13.5, 8.5, 4.5]
                color = .labelColor
            case .recording:
                heights = [7.0, 12.5, 15.0, 11.5, 6.5]
                color = NSColor(red: 0.93, green: 0.43, blue: 0.48, alpha: 1.0)
            case .transcribing:
                heights = [3.5, 3.5, 3.5, 3.5, 3.5]
                color = .labelColor
            case .warning:
                heights = [4.5, 8.5, 12.5, 8.0, 4.5]
                color = .labelColor
            }

            let barWidth: CGFloat = 2.0
            let gap: CGFloat = 1.6
            let totalWidth = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * gap
            let startX = (size.width - totalWidth) / 2

            ctx.setFillColor(color.cgColor)
            for (i, h) in heights.enumerated() {
                let x = startX + CGFloat(i) * (barWidth + gap)
                let y = (size.height - h) / 2
                let rect = CGRect(x: x, y: y, width: barWidth, height: h)
                let path = CGPath(roundedRect: rect, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil)
                ctx.addPath(path)
                ctx.fillPath()
            }

            if variant == .warning {
                let dotRect = CGRect(x: size.width - 4.5, y: size.height - 4.5, width: 4.0, height: 4.0)
                ctx.setFillColor(NSColor.systemOrange.cgColor)
                ctx.fillEllipse(in: dotRect)
            }

            return true
        }
        // Keep template mode for monochrome states so macOS adapts to light/dark menu bars automatically.
        img.isTemplate = (variant == .idle || variant == .transcribing)
        return img
    }
}
