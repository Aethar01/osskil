import AppKit
import OsskilCore
import SwiftUI

@MainActor
final class OnboardingWindowController {
    private var window: NSWindow?

    func show(controller: DictationController) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
            return
        }

        let rootView = OnboardingView(
            controller: controller,
            settings: controller.settings,
            modelManager: controller.modelManager,
            onFinish: { [weak self] in
                controller.settings.hasCompletedOnboarding = true
                self?.window?.close()
            }
        )
        let hosting = NSHostingController(rootView: rootView)

        let window = NSWindow(contentViewController: hosting)
        window.title = "Welcome to Osskil"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.isMovableByWindowBackground = true
        window.setContentSize(NSSize(width: 540, height: 440))
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)

        self.window = window
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

private enum OnboardingStep: Int, CaseIterable {
    case permissions = 0
    case model = 1
    case tryIt = 2

    var title: String {
        switch self {
        case .permissions: "Permissions"
        case .model: "Speech Model"
        case .tryIt: "Try It Live"
        }
    }
}

private struct OnboardingView: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var settings: SettingsStore
    @ObservedObject var modelManager: ModelManager
    let onFinish: () -> Void

    @State private var step: OnboardingStep = .permissions
    @State private var sandboxText: String = ""

    private var permissionsReady: Bool {
        controller.microphoneAuthorized && controller.accessibilityTrusted
    }

    private var modelReady: Bool {
        controller.modelState.isReady
    }

    private var recommendedSpecs: [WhisperModelSpec] {
        let ids = ["parakeet-tdt-0.6b-v3-q8_0", "large-v3-turbo-q5_0"]
        return ids.compactMap { id in WhisperModelSpec.catalog.first(where: { $0.id == id }) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.6)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().opacity(0.6)
            footer
        }
        .frame(width: 540, height: 440)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            controller.refreshPermissions()
            if permissionsReady && modelReady {
                step = .tryIt
            } else if permissionsReady {
                step = .model
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            OsskilLogoMark(size: 30, tint: OsskilTheme.coral)
            VStack(alignment: .leading, spacing: 1) {
                Text("Set up Osskil")
                    .font(.system(size: 15, weight: .semibold))
                Text("100% local speech-to-text on Apple Silicon")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                ForEach(OnboardingStep.allCases, id: \.self) { item in
                    let active = item == step
                    let completed = isStepComplete(item)
                    Button {
                        step = item
                    } label: {
                        HStack(spacing: 4) {
                            if completed && !active {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9, weight: .bold))
                            } else {
                                Text("\(item.rawValue + 1)")
                                    .font(.system(size: 10, weight: .bold, design: .rounded))
                            }
                            if active {
                                Text(item.title)
                                    .font(.system(size: 11, weight: .semibold))
                            }
                        }
                        .padding(.horizontal, active ? 9 : 7)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(
                                    active
                                        ? OsskilTheme.coral.opacity(0.18)
                                        : (completed ? OsskilTheme.mint.opacity(0.16) : Color.primary.opacity(0.06))
                                )
                        )
                        .foregroundStyle(
                            active ? OsskilTheme.coral : (completed ? OsskilTheme.mint : .secondary)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 26)
        .padding(.bottom, 14)
        .background(.ultraThinMaterial)
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .permissions:
            permissionsStep
        case .model:
            modelStep
        case .tryIt:
            tryItStep
        }
    }

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Grant two quick permissions")
                    .font(.title3.weight(.semibold))
                Text("Osskil captures audio locally and types directly into your active app.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            SettingsCard {
                permissionItem(
                    icon: "mic.fill",
                    title: "Microphone",
                    subtitle: "Records your voice locally while you hold the push-to-talk key.",
                    granted: controller.microphoneAuthorized,
                    buttonTitle: Permissions.microphoneStatus == .notDetermined ? "Allow" : "Open Settings"
                ) {
                    if Permissions.microphoneStatus == .notDetermined {
                        controller.requestMicrophone()
                    } else {
                        Permissions.openMicrophoneSettings()
                    }
                }

                CardDivider()

                permissionItem(
                    icon: "accessibility",
                    title: "Accessibility",
                    subtitle: "Listens for your hotkey and streams text straight to your cursor.",
                    granted: controller.accessibilityTrusted,
                    buttonTitle: "Open Settings"
                ) {
                    controller.requestAccessibility()
                    Permissions.openAccessibilitySettings()
                }
            }

            Spacer()
        }
        .padding(22)
    }

    private var modelStep: some View {
        let _ = modelManager.catalogRevision
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Download a local speech model")
                    .font(.title3.weight(.semibold))
                Text("Runs entirely on your Mac's GPU. No cloud audio, no account.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 10) {
                ForEach(recommendedSpecs) { spec in
                    let isParakeet = spec.engine == .parakeet
                    let localPath = ModelManager.localPath(for: spec)
                    let downloading = modelManager.downloadingModelID == spec.id
                    let active: Bool = {
                        if case .ready(let loaded, _) = controller.modelState {
                            return loaded == spec.filename
                        }
                        return false
                    }()

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 7) {
                                Text(spec.displayName)
                                    .font(.subheadline.weight(.semibold))
                                if isParakeet {
                                    StatusPillBadge(text: "Recommended", color: OsskilTheme.mint)
                                }
                            }
                            Text("\(spec.sizeDescription) · \(spec.notes)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if downloading {
                            HStack(spacing: 8) {
                                ProgressView(value: modelManager.downloadProgress)
                                    .frame(width: 84)
                                Text("\(Int(modelManager.downloadProgress * 100))%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 34, alignment: .trailing)
                                Button("Cancel") { modelManager.cancelDownload() }
                                    .controlSize(.small)
                            }
                        } else if active {
                            StatusPillBadge(text: "Ready", color: OsskilTheme.mint)
                        } else if let localPath {
                            Button("Use") { settings.modelPath = localPath }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        } else {
                            Button("Download") {
                                modelManager.download(spec) { result in
                                    if case .success(let url) = result {
                                        settings.modelPath = url.path
                                    }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                (active || isParakeet) ? OsskilTheme.mint.opacity(0.45) : Color.primary.opacity(0.08),
                                lineWidth: 1
                            )
                    )
                }
            }

            if let error = modelManager.downloadError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Spacer()
        }
        .padding(22)
    }

    private var tryItStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Try dictating right here")
                        .font(.title3.weight(.semibold))
                    Text("Click below, hold \(settings.holdKey.displayName), and speak naturally.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                StatusPillBadge(
                    text: controller.phase == .recording ? "Listening…" : (modelReady ? "Ready" : "Loading…"),
                    color: controller.phase == .recording ? OsskilTheme.coral : (modelReady ? OsskilTheme.mint : OsskilTheme.sky)
                )
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $sandboxText)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Color(nsColor: .textBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(
                                controller.phase == .recording ? OsskilTheme.coral.opacity(0.6) : Color.primary.opacity(0.12),
                                lineWidth: controller.phase == .recording ? 1.5 : 1
                            )
                    )

                if sandboxText.isEmpty {
                    Text("Click here, hold \(settings.holdKey.displayName), and say a sentence…")
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 12)
                        .allowsHitTesting(false)
                }
            }

            HStack(spacing: 8) {
                tipChip(icon: "arrow.uturn.backward", text: "Say \"undo that\"")
                tipChip(icon: "wand.and.stars", text: "Say \"make that shorter\"")
                tipChip(icon: "text.cursor", text: "Highlight + hold to rewrite")
            }
        }
        .padding(22)
    }

    private var footer: some View {
        HStack {
            if step == .permissions {
                Button("Skip setup") { onFinish() }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button("Back") {
                    if let prev = OnboardingStep(rawValue: step.rawValue - 1) {
                        step = prev
                    }
                }
                .buttonStyle(.bordered)
            }

            Spacer()

            switch step {
            case .permissions:
                Button("Continue") { step = .model }
                    .buttonStyle(.borderedProminent)
                    .disabled(!permissionsReady)
            case .model:
                Button("Continue") { step = .tryIt }
                    .buttonStyle(.borderedProminent)
                    .disabled(!modelReady)
            case .tryIt:
                Button("Start Using Osskil") { onFinish() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    private func isStepComplete(_ item: OnboardingStep) -> Bool {
        switch item {
        case .permissions: permissionsReady
        case .model: modelReady
        case .tryIt: !sandboxText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func permissionItem(
        icon: String,
        title: String,
        subtitle: String,
        granted: Bool,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(granted ? OsskilTheme.mint : OsskilTheme.amber)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill((granted ? OsskilTheme.mint : OsskilTheme.amber).opacity(0.14))
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if granted {
                StatusPillBadge(text: "Granted", color: OsskilTheme.mint)
            } else {
                Button(buttonTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
    }

    private func tipChip(icon: String, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(OsskilTheme.violet)
            Text(text)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.05), in: Capsule())
    }
}
