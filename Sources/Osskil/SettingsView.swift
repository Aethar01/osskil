import AppKit
import Carbon.HIToolbox
import OsskilCore
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable, Hashable {
    case general
    case dictionary
    case models
    case history

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .dictionary: "Dictionary"
        case .models: "Models"
        case .history: "History"
        }
    }

    var icon: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .dictionary: "character.book.closed"
        case .models: "cpu"
        case .history: "clock"
        }
    }

    var tint: Color {
        switch self {
        case .general: OsskilTheme.coral
        case .dictionary: OsskilTheme.mint
        case .models: OsskilTheme.violet
        case .history: OsskilTheme.sky
        }
    }
}

@MainActor
final class SettingsNavigationState: ObservableObject {
    @Published var selectedTab: SettingsTab = .general
}

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private let nav = SettingsNavigationState()
    var onShowOnboarding: (() -> Void)?

    func show(controller: DictationController, tab: SettingsTab? = nil) {
        if let tab {
            nav.selectedTab = tab
        }
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
            return
        }

        let rootView = SettingsView(
            controller: controller,
            settings: controller.settings,
            modelManager: controller.modelManager,
            vocabulary: controller.vocabulary,
            snippets: controller.snippets,
            history: controller.history,
            updater: controller.updater,
            nav: nav,
            onShowOnboarding: onShowOnboarding
        )
        let hosting = NSHostingController(rootView: rootView)

        let window = NSWindow(contentViewController: hosting)
        window.title = "Osskil"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.isMovableByWindowBackground = true
        window.setContentSize(NSSize(width: 640, height: 480))
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)

        self.window = window
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

struct SettingsView: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var settings: SettingsStore
    @ObservedObject var modelManager: ModelManager
    @ObservedObject var vocabulary: VocabularyStore
    @ObservedObject var snippets: SnippetStore
    @ObservedObject var history: HistoryStore
    @ObservedObject var updater: UpdateManager
    @ObservedObject var nav: SettingsNavigationState
    var onShowOnboarding: (() -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 176)
                .background(.ultraThinMaterial)

            Divider()

            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(width: 640, height: 480)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer().frame(height: 36)

            HStack(spacing: 10) {
                OsskilLogoMark(size: 28, tint: sidebarAccent)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Osskil")
                        .font(.system(size: 14, weight: .semibold))
                    HStack(spacing: 5) {
                        Circle()
                            .fill(sidebarAccent)
                            .frame(width: 6, height: 6)
                        Text(sidebarStatusText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 16)

            VStack(spacing: 2) {
                ForEach(SettingsTab.allCases) { tab in
                    SidebarItemButton(
                        tab: tab,
                        isSelected: nav.selectedTab == tab,
                        badge: badgeText(for: tab)
                    ) {
                        nav.selectedTab = tab
                    }
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            VStack(alignment: .leading, spacing: 5) {
                if settings.holdKey != .none {
                    KeyCapBadge(text: "Hold \(settings.holdKey.displayName)")
                }
                if settings.toggleEnabled {
                    KeyCapBadge(text: settings.toggleShortcut.displayString)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
    }

    private var sidebarAccent: Color {
        if !controller.accessibilityTrusted || !controller.microphoneAuthorized {
            return OsskilTheme.amber
        }
        return controller.modelState.isReady ? OsskilTheme.mint : OsskilTheme.sky
    }

    private var sidebarStatusText: String {
        if !controller.accessibilityTrusted || !controller.microphoneAuthorized {
            return "Setup needed"
        }
        switch controller.modelState {
        case .ready(_, let kind): return kind.displayName
        case .loading: return "Loading…"
        case .missing: return "No model"
        case .failed: return "Load failed"
        case .idle: return "Idle"
        }
    }

    private func badgeText(for tab: SettingsTab) -> String? {
        switch tab {
        case .general:
            return (!controller.accessibilityTrusted || !controller.microphoneAuthorized) ? "!" : nil
        case .dictionary:
            let count = vocabulary.entries.count + snippets.snippets.count
            return count == 0 ? nil : "\(count)"
        case .models:
            if case .missing = controller.modelState { return "!" }
            if case .failed = controller.modelState { return "!" }
            return nil
        case .history:
            return history.records.isEmpty ? nil : "\(history.records.count)"
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        switch nav.selectedTab {
        case .general:
            GeneralPage(
                controller: controller,
                settings: settings,
                updater: updater,
                nav: nav,
                onShowOnboarding: onShowOnboarding
            )
        case .dictionary:
            DictionaryPage(settings: settings, vocabulary: vocabulary, snippets: snippets)
        case .models:
            ModelsPage(controller: controller, settings: settings, modelManager: modelManager)
        case .history:
            HistoryPage(controller: controller, history: history)
        }
    }
}

private struct SidebarItemButton: View {
    let tab: SettingsTab
    let isSelected: Bool
    let badge: String?
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: tab.icon)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isSelected ? tab.tint : .secondary)
                    .frame(width: 18)

                Text(tab.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)

                Spacer()

                if let badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(badge == "!" ? OsskilTheme.amber : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            (badge == "!" ? OsskilTheme.amber.opacity(0.16) : Color.primary.opacity(0.07)),
                            in: Capsule()
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.primary.opacity(0.10)
                            : (isHovered ? Color.primary.opacity(0.05) : Color.clear)
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - General

private struct GeneralPage: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var settings: SettingsStore
    @ObservedObject var updater: UpdateManager
    @ObservedObject var nav: SettingsNavigationState
    var onShowOnboarding: (() -> Void)?

    @State private var isTestingLLM = false
    @State private var llmTestStatus: String?
    @State private var llmTestSucceeded = false

    private var isModelMissing: Bool {
        if case .missing = controller.modelState { return true }
        return false
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("General")
                    .font(.title2.weight(.semibold))

                if !controller.accessibilityTrusted || !controller.microphoneAuthorized || isModelMissing {
                    SettingsCard {
                        if !controller.accessibilityTrusted {
                            permissionRow(title: "Accessibility", button: "Open Settings") {
                                controller.requestAccessibility()
                                Permissions.openAccessibilitySettings()
                            }
                        }
                        if !controller.accessibilityTrusted && (!controller.microphoneAuthorized || isModelMissing) {
                            CardDivider()
                        }
                        if !controller.microphoneAuthorized {
                            permissionRow(
                                title: "Microphone",
                                button: Permissions.microphoneStatus == .notDetermined ? "Allow" : "Open Settings"
                            ) {
                                if Permissions.microphoneStatus == .notDetermined {
                                    controller.requestMicrophone()
                                } else {
                                    Permissions.openMicrophoneSettings()
                                }
                            }
                        }
                        if !controller.microphoneAuthorized && isModelMissing {
                            CardDivider()
                        }
                        if isModelMissing {
                            permissionRow(title: "Speech model", button: "Download") {
                                nav.selectedTab = .models
                            }
                        }
                    }
                }

                SettingsCard {
                    ControlRow("Hold key") {
                        Picker("", selection: $settings.holdKey) {
                            ForEach(HoldKeyOption.allCases) { option in
                                Text(option.displayName).tag(option)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)
                    }

                    if settings.holdKey != .none {
                        CardDivider()

                        ControlRow("Minimum hold") {
                            HStack(spacing: 8) {
                                Slider(value: $settings.minHoldSeconds, in: 0.1...1.0, step: 0.1)
                                    .frame(width: 120)
                                Text(String(format: "%.1f s", settings.minHoldSeconds))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 34, alignment: .trailing)
                            }
                        }
                    }

                    CardDivider()

                    ControlRow("Toggle shortcut") {
                        HStack(spacing: 8) {
                            if settings.toggleEnabled {
                                ShortcutRecorderButton(
                                    shortcut: $settings.toggleShortcut,
                                    onCaptureStateChange: { controller.setHotkeyCapturePaused($0) }
                                )
                            }
                            Toggle("", isOn: $settings.toggleEnabled)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }
                    }

                    CardDivider()

                    ControlRow("Microphone") {
                        HStack(spacing: 6) {
                            Picker("", selection: $settings.inputDeviceName) {
                                Text("System Default").tag(SettingsStore.systemDefaultDevice)
                                ForEach(controller.availableDevices) { device in
                                    Text(device.name).tag(device.name)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 175)

                            Button {
                                controller.refreshDevices()
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    CardDivider()

                    ControlRow("Language") {
                        Picker("", selection: $settings.language) {
                            ForEach(LanguageOption.common) { lang in
                                Text(lang.name).tag(lang.code)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 145)
                    }
                    if case .ready(_, .parakeet) = controller.modelState {
                        Text("Parakeet detects the language itself. This setting applies to Whisper models.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                SettingsCard {
                    ToggleRow("Live streaming", isOn: $settings.enableLiveStreaming)

                    CardDivider()

                    ControlRow("Cleanup") {
                        Picker("", selection: $settings.cleanupBackend) {
                            ForEach(CleanupBackend.allCases) { backend in
                                Text(backend.compactName).tag(backend)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)
                    }

                    if settings.cleanupBackend == .localLLM {
                        VStack(alignment: .leading, spacing: 8) {
                            ControlRow("Provider") {
                                Picker("", selection: Binding(
                                    get: { settings.llmProviderPreset },
                                    set: { preset in
                                        settings.applyProviderPreset(preset)
                                        llmTestStatus = nil
                                    }
                                )) {
                                    ForEach(LLMProviderPreset.allCases) { preset in
                                        Text(preset.displayName).tag(preset)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 170)
                            }

                            TextField("Endpoint URL", text: $settings.localLLMEndpoint)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)

                            HStack(spacing: 6) {
                                TextField("Model", text: $settings.localLLMModel)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)

                                Button(isTestingLLM ? "Testing…" : "Test") {
                                    testLLMConnection()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(isTestingLLM)
                            }

                            if LocalLLMPolicy.localURL(from: settings.localLLMEndpoint) == nil {
                                Text("Only servers on this Mac are allowed (localhost or 127.0.0.1).")
                                    .font(.caption2)
                                    .foregroundStyle(OsskilTheme.amber)
                            } else if LocalLLMPolicy.isCloudModel(settings.localLLMModel) {
                                Text("This model runs in the cloud. Choose one that runs on this Mac.")
                                    .font(.caption2)
                                    .foregroundStyle(OsskilTheme.amber)
                            }

                            if let status = llmTestStatus {
                                Text(status)
                                    .font(.caption2)
                                    .foregroundStyle(llmTestSucceeded ? OsskilTheme.mint : .red)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.top, 10)
                    }

                    if settings.cleanupBackend != .off {
                        CardDivider()

                        ToggleRow("Remove filler words", isOn: $settings.removeFillers)

                        CardDivider()

                        ToggleRow("Resolve self-corrections", isOn: $settings.resolveSelfCorrections)
                    }

                    CardDivider()

                    ToggleRow("Smart spacing and casing", isOn: $settings.enableSmartSpacing)

                    CardDivider()

                    ToggleRow("Voice commands (intent-aware)", isOn: $settings.enableVoiceCommands)

                    CardDivider()

                    ToggleRow("Selection rewrite", isOn: $settings.enableSelectionRewrite)

                    CardDivider()

                    ToggleRow("Developer code context", isOn: $settings.enableDevContext)

                    CardDivider()

                    ToggleRow("Phonetic word matching", isOn: $settings.enablePhoneticMatching)

                    CardDivider()

                    ControlRow("Insertion") {
                        Picker("", selection: $settings.insertionMode) {
                            ForEach(TextInsertionMode.allCases) { mode in
                                Text(mode.compactName).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)
                    }
                }

                SettingsCard {
                    ToggleRow("Sound cues", isOn: $settings.enableSoundEffects)
                    CardDivider()
                    ToggleRow("Pause media while speaking", isOn: $settings.autoPauseMedia)
                    CardDivider()
                    ToggleRow("Launch at login", isOn: Binding(
                        get: { settings.launchAtLogin },
                        set: { settings.setLaunchAtLogin($0) }
                    ))
                    CardDivider()
                    updateRow
                    if let onShowOnboarding {
                        CardDivider()
                        ControlRow("Setup guide") {
                            Button("Open Guide…") { onShowOnboarding() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
            }
            .padding(22)
        }
        .onAppear {
            controller.refreshDevices()
            controller.refreshPermissions()
        }
    }

    @ViewBuilder
    private var updateRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Updates")
                Text(updateStatusText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            switch updater.state {
            case .checking, .installing:
                ProgressView()
                    .controlSize(.small)
            case .available(let info):
                Button("Update to \(info.tagName)") {
                    updater.installAvailableUpdate()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            case .downloading(_, let progress):
                ProgressView(value: progress)
                    .frame(width: 72)
                Button("Cancel") {
                    updater.cancelDownload()
                }
                .controlSize(.small)
            case .upToDate, .failed:
                Button("Check") {
                    Task { await updater.checkForUpdates(userInitiated: true) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private var updateStatusText: String {
        switch updater.state {
        case .upToDate:
            return "v\(updater.currentVersion) · Latest update already installed"
        case .checking:
            return "Checking for updates…"
        case .available(let info):
            return "v\(updater.currentVersion) → \(info.tagName) available"
        case .downloading(_, let progress):
            return "Downloading update (\(Int(progress * 100))%)…"
        case .installing:
            return "Installing update…"
        case .failed(let message):
            return message
        }
    }

    private func testLLMConnection() {
        isTestingLLM = true
        llmTestStatus = nil
        let config = settings.cleanupConfig
        Task {
            let result = await TextCleanupEngine.testConnection(config: config)
            await MainActor.run {
                isTestingLLM = false
                switch result {
                case .success(let latency):
                    let ms = Int((latency * 1000).rounded())
                    llmTestSucceeded = true
                    llmTestStatus = "Connected (\(ms) ms)"
                case .failure(let error):
                    llmTestSucceeded = false
                    llmTestStatus = error.localizedDescription
                }
            }
        }
    }

    private func permissionRow(title: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(OsskilTheme.amber)
            Text(title)
                .font(.body.weight(.medium))
            Spacer()
            Button(button, action: action)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
    }
}

private struct ControlRow<Control: View>: View {
    let label: String
    @ViewBuilder let control: () -> Control

    init(_ label: String, @ViewBuilder control: @escaping () -> Control) {
        self.label = label
        self.control = control
    }

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            control()
        }
    }
}

private struct ToggleRow: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        self._isOn = isOn
    }

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}

private struct ShortcutRecorderButton: View {
    @Binding var shortcut: ShortcutCombo
    let onCaptureStateChange: (Bool) -> Void

    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            if isRecording { stopRecording() } else { startRecording() }
        } label: {
            Text(isRecording ? "Press keys…" : shortcut.displayString)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .frame(minWidth: 88)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(isRecording ? .accentColor : nil)
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        isRecording = true
        onCaptureStateChange(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return nil
            }
            var flags: CGEventFlags = []
            if event.modifierFlags.contains(.control) { flags.insert(.maskControl) }
            if event.modifierFlags.contains(.option) { flags.insert(.maskAlternate) }
            if event.modifierFlags.contains(.shift) { flags.insert(.maskShift) }
            if event.modifierFlags.contains(.command) { flags.insert(.maskCommand) }
            if !flags.isEmpty {
                shortcut = ShortcutCombo(keyCode: event.keyCode, modifiers: flags)
                stopRecording()
            }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        isRecording = false
        onCaptureStateChange(false)
    }
}

// MARK: - Dictionary

private struct DictionaryPage: View {
    enum Mode: String, CaseIterable {
        case words = "Words"
        case snippets = "Snippets"
    }

    @ObservedObject var settings: SettingsStore
    @ObservedObject var vocabulary: VocabularyStore
    @ObservedObject var snippets: SnippetStore

    @State private var mode: Mode = .words
    @State private var leftInput = ""
    @State private var rightInput = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Dictionary")
                    .font(.title2.weight(.semibold))
                Spacer()
                Picker("", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 168)
            }

            if mode == .words {
                SettingsCard {
                    HStack(spacing: 10) {
                        Text("Auto-learn corrections")
                        Spacer()
                        if settings.autoLearnCorrections {
                            Picker("", selection: $settings.autoLearnWindowSeconds) {
                                Text("15s").tag(15)
                                Text("30s").tag(30)
                                Text("60s").tag(60)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(width: 118)
                        }
                        Toggle("", isOn: $settings.autoLearnCorrections)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }
            }

            HStack(spacing: 8) {
                TextField(mode == .words ? "Heard (optional)" : "Trigger", text: $leftInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 145)

                Image(systemName: "arrow.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextField(mode == .words ? "Correct spelling" : "Expansion", text: $rightInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addItem() }

                Button("Add") { addItem() }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        rightInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || (mode == .snippets && leftInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    )
            }

            if mode == .words {
                if vocabulary.entries.isEmpty {
                    emptyView(icon: "character.book.closed", title: "No entries")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(vocabulary.entries) { entry in
                                HStack(spacing: 8) {
                                    if let spoken = entry.spoken {
                                        Text(spoken).foregroundStyle(.secondary)
                                        Image(systemName: "arrow.right")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                    Text(entry.replacement).fontWeight(.medium)
                                    Spacer()
                                    if entry.source == .learned {
                                        StatusPillBadge(text: "Learned", color: OsskilTheme.violet)
                                    }
                                    Button { vocabulary.remove(id: entry.id) } label: {
                                        Image(systemName: "trash")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .font(.subheadline)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(rowBackground)
                                .overlay(rowBorder)
                            }
                        }
                    }
                }
            } else {
                if snippets.snippets.isEmpty {
                    emptyView(icon: "text.badge.plus", title: "No snippets")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(snippets.snippets) { item in
                                HStack(spacing: 8) {
                                    Text(item.trigger).fontWeight(.medium)
                                    Image(systemName: "arrow.right")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                    Text(item.expansion)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer()
                                    Button { snippets.remove(id: item.id) } label: {
                                        Image(systemName: "trash")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .font(.subheadline)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(rowBackground)
                                .overlay(rowBorder)
                            }
                        }
                    }
                }
            }
        }
        .padding(22)
    }

    private var rowBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.72))
    }

    private var rowBorder: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
    }

    private func emptyView(icon: String, title: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func addItem() {
        if mode == .words {
            if vocabulary.add(spoken: leftInput, replacement: rightInput, source: .manual) != nil {
                leftInput = ""
                rightInput = ""
            }
        } else {
            if snippets.add(trigger: leftInput, expansion: rightInput) != nil {
                leftInput = ""
                rightInput = ""
            }
        }
    }
}

// MARK: - Models

private struct ModelsPage: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var settings: SettingsStore
    @ObservedObject var modelManager: ModelManager

    @State private var pendingDelete: WhisperModelSpec?

    var body: some View {
        let _ = modelManager.catalogRevision
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Models")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button("Custom File…") { chooseCustomFile() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            if let error = modelManager.downloadError {
                Text(error).font(.caption).foregroundStyle(.red)
            }

            ScrollView {
                let hasAnyLocalModel = WhisperModelSpec.catalog.contains { ModelManager.localPath(for: $0) != nil }
                LazyVStack(spacing: 8) {
                    ForEach(WhisperModelSpec.catalog) { spec in
                        let localPath = ModelManager.localPath(for: spec)
                        let selected = URL(fileURLWithPath: settings.modelPath).lastPathComponent == spec.filename
                        let isRecommendedFirstRun = !hasAnyLocalModel && spec.id == "parakeet-tdt-0.6b-v3-q8_0"
                        let isActive = {
                            if case .ready(let loadedName, _) = controller.modelState {
                                return loadedName == spec.filename
                            }
                            return false
                        }()
                        let downloading = modelManager.downloadingModelID == spec.id

                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 7) {
                                    Text(spec.displayName)
                                        .font(.subheadline.weight(.semibold))
                                    StatusPillBadge(
                                        text: spec.engine == .parakeet ? "Parakeet" : "Whisper",
                                        color: spec.engine == .parakeet ? OsskilTheme.violet : OsskilTheme.sky
                                    )
                                    if isRecommendedFirstRun {
                                        StatusPillBadge(text: "Recommended", color: OsskilTheme.mint)
                                    }
                                }
                                Text("\(spec.sizeDescription) · \(spec.notes)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }

                            Spacer()

                            if downloading {
                                HStack(spacing: 8) {
                                    ProgressView(value: modelManager.downloadProgress)
                                        .frame(width: 72)
                                    Button("Cancel") { modelManager.cancelDownload() }
                                        .controlSize(.small)
                                }
                            } else if let localPath {
                                HStack(spacing: 8) {
                                    if selected {
                                        switch controller.modelState {
                                        case .loading:
                                            ProgressView().controlSize(.small)
                                        case .ready(let loadedName, _) where loadedName == spec.filename:
                                            StatusPillBadge(text: "Active", color: OsskilTheme.mint)
                                        case .failed:
                                            Button("Retry") { controller.reloadModel(path: localPath) }
                                                .buttonStyle(.bordered)
                                                .controlSize(.small)
                                        default:
                                            Button("Use") { settings.modelPath = localPath }
                                                .buttonStyle(.bordered)
                                                .controlSize(.small)
                                        }
                                    } else {
                                        Button("Use") { settings.modelPath = localPath }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                    }

                                    Button {
                                        pendingDelete = spec
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Move model to Trash")
                                }
                            } else if isRecommendedFirstRun {
                                Button("Download") {
                                    modelManager.download(spec) { result in
                                        if case .success(let url) = result {
                                            settings.modelPath = url.path
                                        }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            } else {
                                Button("Download") {
                                    modelManager.download(spec) { result in
                                        if case .success(let url) = result {
                                            settings.modelPath = url.path
                                        }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor).opacity((isActive || isRecommendedFirstRun) ? 0.95 : 0.65))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(
                                    (isActive || isRecommendedFirstRun) ? OsskilTheme.mint.opacity(0.45) : Color.primary.opacity(0.08),
                                    lineWidth: (isActive || isRecommendedFirstRun) ? 1.25 : 1
                                )
                        )
                    }
                }
            }
        }
        .padding(22)
        .alert(
            "Delete \(pendingDelete?.displayName ?? "model")?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            presenting: pendingDelete
        ) { spec in
            Button("Move to Trash", role: .destructive) {
                controller.deleteModel(spec)
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) {
                pendingDelete = nil
            }
        }
    }

    private func chooseCustomFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            settings.modelPath = url.path
        }
    }
}

// MARK: - History

private struct HistoryPage: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var history: HistoryStore

    @State private var copiedID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("History")
                    .font(.title2.weight(.semibold))
                Spacer()
                if !history.records.isEmpty {
                    Button("Clear") { history.clearHistory() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }

            if history.records.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "clock")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                    Text("No history")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(history.records) { record in
                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(record.text)
                                        .font(.subheadline)
                                        .textSelection(.enabled)
                                    HStack(spacing: 8) {
                                        if !record.appName.isEmpty {
                                            Text(record.appName)
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(.secondary)
                                        }
                                        if record.wasRewrite {
                                            StatusPillBadge(text: "Rewrite", color: OsskilTheme.violet)
                                        }
                                        Text(record.timestamp, style: .relative)
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                }

                                Spacer()

                                Button {
                                    controller.copyRecord(record)
                                    copiedID = record.id
                                    Task {
                                        try? await Task.sleep(for: .seconds(1))
                                        if copiedID == record.id { copiedID = nil }
                                    }
                                } label: {
                                    Image(systemName: copiedID == record.id ? "checkmark" : "doc.on.doc")
                                        .font(.caption)
                                        .foregroundStyle(copiedID == record.id ? OsskilTheme.mint : .secondary)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.72))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
                            )
                        }
                    }
                }
            }
        }
        .padding(22)
    }
}

private extension CleanupBackend {
    var compactName: String {
        switch self {
        case .appleIntelligence: "Apple On-Device"
        case .localLLM: "Local LLM"
        case .rulesOnly: "Rules Only"
        case .off: "Off"
        }
    }
}

private extension TextInsertionMode {
    var compactName: String {
        switch self {
        case .smart: "Smart (AX + Paste)"
        case .unicodeTyping: "Direct Typing"
        case .clipboardPaste: "Clipboard Paste"
        }
    }
}
