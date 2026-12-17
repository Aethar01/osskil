import AppKit
import OsskilCore
import SwiftUI

struct MenuBarView: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var settings: SettingsStore
    @ObservedObject var updater: UpdateManager
    let openSettings: (SettingsTab?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                OsskilLogoMark(size: 26, tint: statusColor)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Osskil")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(activeEngineLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                StatusPillBadge(text: statusLabel, color: statusColor)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 12)

            if !controller.accessibilityTrusted || !controller.microphoneAuthorized {
                setupBanner(
                    text: !controller.accessibilityTrusted ? "Accessibility needed" : "Microphone needed",
                    button: "Fix"
                ) {
                    openSettings(.general)
                }
            } else if case .missing = controller.modelState {
                setupBanner(text: "No model installed", button: "Download") {
                    openSettings(.models)
                }
            } else if case .failed = controller.modelState {
                setupBanner(text: "Model failed to load", button: "Models") {
                    openSettings(.models)
                }
            }

            if updater.state.hasUpdate {
                updateBanner
            }

            HStack(spacing: 8) {
                Button {
                    if controller.phase == .transcribing {
                        controller.cancelDictation()
                    } else {
                        controller.toggleDictation()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: primaryIcon)
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(primaryTitle)
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                        if let hint = keyHint {
                            KeyCapBadge(text: hint)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(controller.phase == .recording ? OsskilTheme.coral.opacity(0.18) : Color.primary.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                controller.phase == .recording ? OsskilTheme.coral.opacity(0.45) : Color.primary.opacity(0.09),
                                lineWidth: 0.75
                            )
                    )
                }
                .buttonStyle(.plain)
                .disabled(controller.phase == .idle && !controller.modelState.isReady)

                if controller.phase == .recording {
                    Button {
                        controller.cancelDictation()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(width: 28, height: 30)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.primary.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)

            Divider().opacity(0.55)

            HStack {
                Image(systemName: "mic")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Picker("", selection: $settings.inputDeviceName) {
                    Text("System Default").tag(SettingsStore.systemDefaultDevice)
                    ForEach(controller.availableDevices) { device in
                        Text(device.name).tag(device.name)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider().opacity(0.55)

            HStack {
                Button("Settings") { openSettings(nil) }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))

                Spacer()

                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .frame(width: 276)
        .onAppear {
            controller.refreshDevices()
            controller.refreshPermissions()
        }
    }

    @ViewBuilder
    private var updateBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(OsskilTheme.sky)
                .font(.caption)

            switch updater.state {
            case .available(let info):
                Text("Update \(info.tagName)")
                    .font(.caption)
                Spacer()
                Button("Update") { updater.installAvailableUpdate() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)

            case .downloading(_, let progress):
                ProgressView(value: progress)
                    .frame(maxWidth: .infinity)
                Button("Cancel") { updater.cancelDownload() }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

            case .installing:
                Text("Installing update…")
                    .font(.caption)
                Spacer()
                ProgressView().controlSize(.mini)

            default:
                EmptyView()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(OsskilTheme.sky.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(OsskilTheme.sky.opacity(0.28), lineWidth: 0.75)
        )
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private func setupBanner(text: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(OsskilTheme.amber)
                .font(.caption)
            Text(text)
                .font(.caption)
            Spacer()
            Button(button, action: action)
                .buttonStyle(.bordered)
                .controlSize(.mini)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(OsskilTheme.amber.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(OsskilTheme.amber.opacity(0.28), lineWidth: 0.75)
        )
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private var activeEngineLabel: String {
        switch controller.modelState {
        case .ready(_, let kind): return kind.displayName
        case .loading: return "Loading…"
        case .missing: return "No model"
        case .failed: return "Load failed"
        case .idle: return "Idle"
        }
    }

    private var statusLabel: String {
        switch controller.phase {
        case .recording: return "Listening"
        case .transcribing: return "Working"
        case .idle:
            if !controller.accessibilityTrusted || !controller.microphoneAuthorized { return "Setup" }
            if !controller.modelState.isReady { return "Loading" }
            return "Ready"
        }
    }

    private var statusColor: Color {
        switch controller.phase {
        case .recording: return OsskilTheme.coral
        case .transcribing: return OsskilTheme.sky
        case .idle:
            if !controller.accessibilityTrusted || !controller.microphoneAuthorized { return OsskilTheme.amber }
            if !controller.modelState.isReady { return OsskilTheme.sky }
            return OsskilTheme.mint
        }
    }

    private var primaryIcon: String {
        switch controller.phase {
        case .idle: return "mic.fill"
        case .recording: return "stop.fill"
        case .transcribing: return "xmark.circle"
        }
    }

    private var primaryTitle: String {
        switch controller.phase {
        case .idle: return "Dictate"
        case .recording: return "Stop"
        case .transcribing: return "Cancel"
        }
    }

    private var keyHint: String? {
        guard controller.phase == .idle else { return nil }
        if settings.holdKey != .none {
            return "Hold \(settings.holdKey.shortSymbol)"
        }
        if settings.toggleEnabled {
            return settings.toggleShortcut.displayString
        }
        return nil
    }
}

private extension HoldKeyOption {
    var shortSymbol: String {
        switch self {
        case .none: ""
        case .rightOption: "R⌥"
        case .rightCommand: "R⌘"
        case .leftOption: "L⌥"
        case .leftCommand: "L⌘"
        case .rightControl: "R⌃"
        case .rightShift: "R⇧"
        case .fnKey: "Fn"
        }
    }
}
