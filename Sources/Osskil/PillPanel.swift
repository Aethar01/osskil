import AppKit
import SwiftUI

/// Strictly non-activating overlay panel that can never become key or main,
/// preventing focus theft or tiling window manager churn when shown.
private final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PillModel: ObservableObject {
    @Published var mode: PillMode = .hidden
    @Published var level: Float = 0
}

/// Minimal floating non-activating glass micro-HUD shown at the bottom of the screen
/// containing the mouse cursor: compact waveform-only during recording/rewriting/transcribing,
/// expanding smoothly only for brief notices.
@MainActor
final class PillPanelController {
    private let model = PillModel()
    private var panel: NSPanel?

    func show(mode: PillMode) {
        model.mode = mode
        let panel = ensurePanel()
        positionOnMouseScreen(panel: panel, mode: mode)

        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        } else {
            panel.orderFrontRegardless()
        }
    }

    func updateLevel(_ level: Float) {
        model.level = level
    }

    func hide() {
        model.mode = .hidden
        model.level = 0
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.model.mode == .hidden else { return }
                self.panel?.orderOut(nil)
            }
        }
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel {
            return existing
        }

        let panel = NonActivatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 76, height: 28),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        let hostingView = NSHostingView(rootView: PillOverlayView(model: model))
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hostingView

        self.panel = panel
        return panel
    }

    private func positionOnMouseScreen(panel: NSPanel, mode: PillMode) {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        guard let visibleFrame = screen?.visibleFrame else { return }

        let width: CGFloat
        let height: CGFloat
        switch mode {
        case .listening, .rewriting, .transcribing, .hidden:
            width = 76
            height = 28
        case .notice(let msg):
            width = min(max(CGFloat(msg.count) * 7.2 + 44, 150), 380)
            height = 30
        }

        let x = visibleFrame.origin.x + (visibleFrame.width - width) / 2
        let y = visibleFrame.origin.y + 26
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }
}

private struct PillOverlayView: View {
    @ObservedObject var model: PillModel

    var body: some View {
        Group {
            switch model.mode {
            case .listening:
                MinimalWaveformView(level: model.level, color: OsskilTheme.coral)

            case .rewriting:
                MinimalWaveformView(level: model.level, color: OsskilTheme.violet)

            case .transcribing:
                TranscribingWaveView(color: OsskilTheme.sky)

            case .notice(let message):
                HStack(spacing: 7) {
                    Image(systemName: noticeIcon(for: message))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(noticeColor(for: message))

                    Text(message)
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Color(white: 0.95))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 12)

            case .hidden:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            ZStack {
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
                    .environment(\.colorScheme, .dark)
                Capsule(style: .continuous)
                    .fill(Color.black.opacity(0.62))
            }
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.24), Color.white.opacity(0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.8
                    )
            )
        )
    }

    private func noticeIcon(for message: String) -> String {
        let lower = message.lowercased()
        if lower.hasPrefix("learned") || lower.hasPrefix("osskil ready") || lower.hasPrefix("undid")
            || lower.hasPrefix("rewritten") || lower.hasPrefix("replaced") || lower.hasPrefix("deleted")
            || lower.hasPrefix("selected") {
            return "checkmark.circle.fill"
        }
        return "exclamationmark.circle.fill"
    }

    private func noticeColor(for message: String) -> Color {
        let lower = message.lowercased()
        if lower.hasPrefix("learned") || lower.hasPrefix("rewritten") { return OsskilTheme.violet }
        if lower.hasPrefix("osskil ready") || lower.hasPrefix("undid")
            || lower.hasPrefix("replaced") || lower.hasPrefix("deleted") || lower.hasPrefix("selected") {
            return OsskilTheme.mint
        }
        return OsskilTheme.amber
    }
}

private struct MinimalWaveformView: View {
    let level: Float
    let color: Color

    private let envelope: [CGFloat] = [0.34, 0.64, 0.92, 1.0, 0.90, 0.62, 0.34]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<envelope.count, id: \.self) { i in
                    let phase = sin(t * 7.8 + Double(i) * 0.9)
                    let idleRipple = 0.5 + 0.5 * CGFloat(phase)
                    let active = CGFloat(level)
                    let height = max(3, min(16, 3 + idleRipple * 2.0 + active * 13.5 * envelope[i]))
                    Capsule(style: .continuous)
                        .fill(color.opacity(0.78 + 0.22 * Double(min(active * 1.4, 1))))
                        .frame(width: 2.5, height: height)
                        .shadow(color: color.opacity(Double(active) * 0.45), radius: 3)
                }
            }
        }
    }
}

private struct TranscribingWaveView: View {
    let color: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<7, id: \.self) { i in
                    let wave = 0.5 + 0.5 * sin(t * 6.4 - Double(i) * 0.58)
                    let height = 3.2 + CGFloat(wave) * 8.0
                    Capsule(style: .continuous)
                        .fill(color.opacity(0.42 + 0.58 * wave))
                        .frame(width: 2.5, height: height)
                }
            }
        }
    }
}
