import AppKit
import Carbon.HIToolbox
import Foundation
import ServiceManagement

/// Modifier key choices for push-to-talk hold dictation.
public enum HoldKeyOption: Int, CaseIterable, Identifiable, Codable, Sendable {
    case none = -1
    case rightOption = 61
    case rightCommand = 54
    case leftOption = 58
    case leftCommand = 55
    case rightControl = 62
    case rightShift = 60
    case fnKey = 63

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .none: "Disabled"
        case .rightOption: "Right Option (⌥)"
        case .rightCommand: "Right Command (⌘)"
        case .leftOption: "Left Option (⌥)"
        case .leftCommand: "Left Command (⌘)"
        case .rightControl: "Right Control (⌃)"
        case .rightShift: "Right Shift (⇧)"
        case .fnKey: "Fn / Globe"
        }
    }

    public var keyCode: UInt16? {
        self == .none ? nil : UInt16(rawValue)
    }

    public var modifierMask: CGEventFlags {
        switch self {
        case .none: []
        case .rightOption, .leftOption: .maskAlternate
        case .rightCommand, .leftCommand: .maskCommand
        case .rightControl: .maskControl
        case .rightShift: .maskShift
        case .fnKey: .maskSecondaryFn
        }
    }
}

/// Key + modifier combination for hands-free toggle dictation.
public struct ShortcutCombo: Codable, Equatable, Sendable {
    public var keyCode: UInt16
    public var modifiersRaw: UInt64

    public init(keyCode: UInt16, modifiers: CGEventFlags) {
        self.keyCode = keyCode
        self.modifiersRaw = modifiers.intersection(Self.relevantMask).rawValue
    }

    public var modifiers: CGEventFlags {
        CGEventFlags(rawValue: modifiersRaw).intersection(Self.relevantMask)
    }

    public static let relevantMask: CGEventFlags = [
        .maskControl,
        .maskAlternate,
        .maskShift,
        .maskCommand,
    ]

    /// Default: Option + Shift + Space (matches dictate.lua fallback).
    public static let defaultToggle = ShortcutCombo(
        keyCode: UInt16(kVK_Space),
        modifiers: [.maskAlternate, .maskShift]
    )

    public var displayString: String {
        var parts: [String] = []
        let m = modifiers
        if m.contains(.maskControl) { parts.append("⌃") }
        if m.contains(.maskAlternate) { parts.append("⌥") }
        if m.contains(.maskShift) { parts.append("⇧") }
        if m.contains(.maskCommand) { parts.append("⌘") }
        parts.append(KeyCodeNames.name(for: keyCode))
        return parts.joined()
    }
}

public enum KeyCodeNames {
    public static func name(for keyCode: UInt16) -> String {
        switch Int(keyCode) {
        case kVK_Space: "Space"
        case kVK_Return: "↩"
        case kVK_Tab: "⇥"
        case kVK_Delete: "⌫"
        case kVK_Escape: "⎋"
        case kVK_UpArrow: "↑"
        case kVK_DownArrow: "↓"
        case kVK_LeftArrow: "←"
        case kVK_RightArrow: "→"
        case kVK_ANSI_A: "A"
        case kVK_ANSI_B: "B"
        case kVK_ANSI_C: "C"
        case kVK_ANSI_D: "D"
        case kVK_ANSI_E: "E"
        case kVK_ANSI_F: "F"
        case kVK_ANSI_G: "G"
        case kVK_ANSI_H: "H"
        case kVK_ANSI_I: "I"
        case kVK_ANSI_J: "J"
        case kVK_ANSI_K: "K"
        case kVK_ANSI_L: "L"
        case kVK_ANSI_M: "M"
        case kVK_ANSI_N: "N"
        case kVK_ANSI_O: "O"
        case kVK_ANSI_P: "P"
        case kVK_ANSI_Q: "Q"
        case kVK_ANSI_R: "R"
        case kVK_ANSI_S: "S"
        case kVK_ANSI_T: "T"
        case kVK_ANSI_U: "U"
        case kVK_ANSI_V: "V"
        case kVK_ANSI_W: "W"
        case kVK_ANSI_X: "X"
        case kVK_ANSI_Y: "Y"
        case kVK_ANSI_Z: "Z"
        case kVK_ANSI_0: "0"
        case kVK_ANSI_1: "1"
        case kVK_ANSI_2: "2"
        case kVK_ANSI_3: "3"
        case kVK_ANSI_4: "4"
        case kVK_ANSI_5: "5"
        case kVK_ANSI_6: "6"
        case kVK_ANSI_7: "7"
        case kVK_ANSI_8: "8"
        case kVK_ANSI_9: "9"
        case kVK_ANSI_Minus: "-"
        case kVK_ANSI_Equal: "="
        case kVK_ANSI_LeftBracket: "["
        case kVK_ANSI_RightBracket: "]"
        case kVK_ANSI_Semicolon: ";"
        case kVK_ANSI_Quote: "'"
        case kVK_ANSI_Comma: ","
        case kVK_ANSI_Period: "."
        case kVK_ANSI_Slash: "/"
        case kVK_ANSI_Backslash: "\\"
        case kVK_ANSI_Grave: "`"
        case kVK_F1: "F1"
        case kVK_F2: "F2"
        case kVK_F3: "F3"
        case kVK_F4: "F4"
        case kVK_F5: "F5"
        case kVK_F6: "F6"
        case kVK_F7: "F7"
        case kVK_F8: "F8"
        case kVK_F9: "F9"
        case kVK_F10: "F10"
        case kVK_F11: "F11"
        case kVK_F12: "F12"
        default: "Key(\(keyCode))"
        }
    }
}

public struct LanguageOption: Identifiable, Hashable, Sendable {
    public let code: String
    public let name: String
    public var id: String { code }

    public static let common: [LanguageOption] = [
        .init(code: "en", name: "English"),
        .init(code: "auto", name: "Auto-detect"),
        .init(code: "es", name: "Spanish"),
        .init(code: "fr", name: "French"),
        .init(code: "de", name: "German"),
        .init(code: "it", name: "Italian"),
        .init(code: "pt", name: "Portuguese"),
        .init(code: "nl", name: "Dutch"),
        .init(code: "ja", name: "Japanese"),
        .init(code: "zh", name: "Chinese"),
        .init(code: "ko", name: "Korean"),
        .init(code: "ru", name: "Russian"),
        .init(code: "sv", name: "Swedish"),
        .init(code: "no", name: "Norwegian"),
    ]
}

public enum TextInsertionMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case smart
    case unicodeTyping
    case clipboardPaste

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .smart: "Smart (Direct AX + Transient Paste)"
        case .unicodeTyping: "Direct Typing (No Clipboard)"
        case .clipboardPaste: "Clipboard Paste (⌘V)"
        }
    }

    public var subtitle: String {
        switch self {
        case .smart:
            "Inserts directly via Accessibility when supported; falls back to invisible clipboard paste (hidden from clipboard managers)."
        case .unicodeTyping:
            "Types Unicode characters directly without ever touching the clipboard."
        case .clipboardPaste:
            "Always pastes via ⌘V using transient pasteboard markers and restores your clipboard."
        }
    }
}

/// Stores sensitive credentials (such as LLM API keys) in a `0600`-permissioned file
/// inside Application Support rather than UserDefaults, avoiding macOS Keychain prompt spam
/// on ad-hoc developer builds.
public enum SecretStore {
    public static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Osskil/secrets.json")
    }

    public static func read(key: String, fileURL: URL = defaultFileURL) -> String {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return ""
        }
        return dict[key] ?? ""
    }

    public static func write(key: String, value: String, fileURL: URL = defaultFileURL) {
        var dict: [String: String] = [:]
        if FileManager.default.fileExists(atPath: fileURL.path),
           let data = try? Data(contentsOf: fileURL),
           let existing = try? JSONDecoder().decode([String: String].self, from: data) {
            dict = existing
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            dict.removeValue(forKey: key)
        } else {
            dict[key] = trimmed
        }

        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(dict)
            try data.write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            // Non-fatal persistence failure.
        }
    }
}

@MainActor
public final class SettingsStore: ObservableObject {
    public static let systemDefaultDevice = "default"

    private enum Keys {
        static let holdKey = "osskil.holdKey"
        static let minHold = "osskil.minHoldSeconds"
        static let toggleEnabled = "osskil.toggleEnabled"
        static let toggleShortcut = "osskil.toggleShortcut"
        static let inputDeviceName = "osskil.inputDeviceName"
        static let fallbackOnClamshell = "osskil.fallbackOnClamshell"
        static let modelPath = "osskil.modelPath"
        static let language = "osskil.language"
        static let prompt = "osskil.prompt"
        static let keepClipboard = "osskil.keepClipboard"
        static let insertionMode = "osskil.insertionMode"
        static let autoLearnCorrections = "osskil.autoLearnCorrections"
        static let autoLearnWindowSeconds = "osskil.autoLearnWindowSeconds"
        static let cleanupBackend = "osskil.cleanupBackend"
        static let removeFillers = "osskil.removeFillers"
        static let resolveSelfCorrections = "osskil.resolveSelfCorrections"
        static let formatLists = "osskil.formatLists"
        static let llmProviderPreset = "osskil.llmProviderPreset"
        static let localLLMEndpoint = "osskil.localLLMEndpoint"
        static let localLLMModel = "osskil.localLLMModel"
        static let enableSmartSpacing = "osskil.enableSmartSpacing"
        static let enablePerAppStyle = "osskil.enablePerAppStyle"
        static let enableContextPrompt = "osskil.enableContextPrompt"
        static let enableDevContext = "osskil.enableDevContext"
        static let enablePhoneticMatching = "osskil.enablePhoneticMatching"
        static let enableVoiceCommands = "osskil.enableVoiceCommands"
        static let enableSelectionRewrite = "osskil.enableSelectionRewrite"
        static let enableVADTrimming = "osskil.enableVADTrimming"
        static let autoPauseMedia = "osskil.autoPauseMedia"
        static let enableSoundEffects = "osskil.enableSoundEffects"
        static let enableLiveStreaming = "osskil.enableLiveStreaming"
        static let hasCompletedOnboarding = "osskil.hasCompletedOnboarding"
    }

    private static let apiKeySecretKey = "llm_api_key"
    private let defaults: UserDefaults
    private let secretsFileURL: URL

    @Published public var holdKey: HoldKeyOption {
        didSet { defaults.set(holdKey.rawValue, forKey: Keys.holdKey) }
    }

    @Published public var minHoldSeconds: Double {
        didSet { defaults.set(minHoldSeconds, forKey: Keys.minHold) }
    }

    @Published public var toggleEnabled: Bool {
        didSet { defaults.set(toggleEnabled, forKey: Keys.toggleEnabled) }
    }

    @Published public var toggleShortcut: ShortcutCombo {
        didSet {
            if let data = try? JSONEncoder().encode(toggleShortcut) {
                defaults.set(data, forKey: Keys.toggleShortcut)
            }
        }
    }

    /// Preferred input device name (e.g. "MacBook Pro Microphone") or "default".
    @Published public var inputDeviceName: String {
        didSet { defaults.set(inputDeviceName, forKey: Keys.inputDeviceName) }
    }

    /// When using a MacBook built-in mic and the lid is closed, fall back to system default.
    @Published public var fallbackOnClamshell: Bool {
        didSet { defaults.set(fallbackOnClamshell, forKey: Keys.fallbackOnClamshell) }
    }

    @Published public var modelPath: String {
        didSet { defaults.set(modelPath, forKey: Keys.modelPath) }
    }

    @Published public var language: String {
        didSet { defaults.set(language, forKey: Keys.language) }
    }

    @Published public var prompt: String {
        didSet { defaults.set(prompt, forKey: Keys.prompt) }
    }

    @Published public var keepClipboard: Bool {
        didSet { defaults.set(keepClipboard, forKey: Keys.keepClipboard) }
    }

    @Published public var insertionMode: TextInsertionMode {
        didSet { defaults.set(insertionMode.rawValue, forKey: Keys.insertionMode) }
    }

    @Published public var autoLearnCorrections: Bool {
        didSet { defaults.set(autoLearnCorrections, forKey: Keys.autoLearnCorrections) }
    }

    /// Observation window in seconds for auto-learning corrections (15, 30, or 60).
    @Published public var autoLearnWindowSeconds: Int {
        didSet { defaults.set(autoLearnWindowSeconds, forKey: Keys.autoLearnWindowSeconds) }
    }

    @Published public var cleanupBackend: CleanupBackend {
        didSet { defaults.set(cleanupBackend.rawValue, forKey: Keys.cleanupBackend) }
    }

    @Published public var removeFillers: Bool {
        didSet { defaults.set(removeFillers, forKey: Keys.removeFillers) }
    }

    @Published public var resolveSelfCorrections: Bool {
        didSet { defaults.set(resolveSelfCorrections, forKey: Keys.resolveSelfCorrections) }
    }

    @Published public var formatLists: Bool {
        didSet { defaults.set(formatLists, forKey: Keys.formatLists) }
    }

    @Published public var llmProviderPreset: LLMProviderPreset {
        didSet { defaults.set(llmProviderPreset.rawValue, forKey: Keys.llmProviderPreset) }
    }

    @Published public var localLLMEndpoint: String {
        didSet { defaults.set(localLLMEndpoint, forKey: Keys.localLLMEndpoint) }
    }

    @Published public var localLLMModel: String {
        didSet { defaults.set(localLLMModel, forKey: Keys.localLLMModel) }
    }

    @Published public var localLLMAPIKey: String {
        didSet { SecretStore.write(key: Self.apiKeySecretKey, value: localLLMAPIKey, fileURL: secretsFileURL) }
    }

    @Published public var enableSmartSpacing: Bool {
        didSet { defaults.set(enableSmartSpacing, forKey: Keys.enableSmartSpacing) }
    }

    @Published public var enablePerAppStyle: Bool {
        didSet { defaults.set(enablePerAppStyle, forKey: Keys.enablePerAppStyle) }
    }

    @Published public var enableContextPrompt: Bool {
        didSet { defaults.set(enableContextPrompt, forKey: Keys.enableContextPrompt) }
    }

    @Published public var enableDevContext: Bool {
        didSet { defaults.set(enableDevContext, forKey: Keys.enableDevContext) }
    }

    @Published public var enablePhoneticMatching: Bool {
        didSet { defaults.set(enablePhoneticMatching, forKey: Keys.enablePhoneticMatching) }
    }

    @Published public var enableVoiceCommands: Bool {
        didSet { defaults.set(enableVoiceCommands, forKey: Keys.enableVoiceCommands) }
    }

    @Published public var enableSelectionRewrite: Bool {
        didSet { defaults.set(enableSelectionRewrite, forKey: Keys.enableSelectionRewrite) }
    }

    @Published public var enableVADTrimming: Bool {
        didSet { defaults.set(enableVADTrimming, forKey: Keys.enableVADTrimming) }
    }

    @Published public var autoPauseMedia: Bool {
        didSet { defaults.set(autoPauseMedia, forKey: Keys.autoPauseMedia) }
    }

    @Published public var enableSoundEffects: Bool {
        didSet { defaults.set(enableSoundEffects, forKey: Keys.enableSoundEffects) }
    }

    @Published public var enableLiveStreaming: Bool {
        didSet { defaults.set(enableLiveStreaming, forKey: Keys.enableLiveStreaming) }
    }

    @Published public var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding) }
    }

    public func applyProviderPreset(_ preset: LLMProviderPreset) {
        llmProviderPreset = preset
        if preset != .custom {
            localLLMEndpoint = preset.defaultEndpoint
            localLLMModel = preset.defaultModel
        }
    }

    public var cleanupConfig: CleanupConfig {
        CleanupConfig(
            backend: cleanupBackend,
            removeFillers: removeFillers,
            resolveSelfCorrections: resolveSelfCorrections,
            formatLists: formatLists,
            localEndpoint: localLLMEndpoint,
            localModel: localLLMModel,
            apiKey: localLLMAPIKey
        )
    }

    @Published public var launchAtLogin: Bool

    public init(
        defaults: UserDefaults = .standard,
        secretsFileURL: URL = SecretStore.defaultFileURL
    ) {
        self.defaults = defaults
        self.secretsFileURL = secretsFileURL

        if defaults.object(forKey: Keys.holdKey) != nil,
           let saved = HoldKeyOption(rawValue: defaults.integer(forKey: Keys.holdKey)) {
            self.holdKey = saved
        } else {
            self.holdKey = .rightOption
        }

        if defaults.object(forKey: Keys.minHold) != nil {
            self.minHoldSeconds = defaults.double(forKey: Keys.minHold)
        } else {
            self.minHoldSeconds = 0.3
        }

        if defaults.object(forKey: Keys.toggleEnabled) != nil {
            self.toggleEnabled = defaults.bool(forKey: Keys.toggleEnabled)
        } else {
            self.toggleEnabled = true
        }

        if let data = defaults.data(forKey: Keys.toggleShortcut),
           let decoded = try? JSONDecoder().decode(ShortcutCombo.self, from: data) {
            self.toggleShortcut = decoded
        } else {
            self.toggleShortcut = .defaultToggle
        }

        if let device = defaults.string(forKey: Keys.inputDeviceName) {
            self.inputDeviceName = device
        } else {
            self.inputDeviceName = Self.defaultInputDeviceName()
        }

        if defaults.object(forKey: Keys.fallbackOnClamshell) != nil {
            self.fallbackOnClamshell = defaults.bool(forKey: Keys.fallbackOnClamshell)
        } else {
            self.fallbackOnClamshell = true
        }

        if let savedModel = defaults.string(forKey: Keys.modelPath), !savedModel.isEmpty {
            self.modelPath = savedModel
        } else {
            self.modelPath = ModelManager.discoverDefaultModelPath() ?? ModelManager.defaultExpectedModelPath
        }

        self.language = defaults.string(forKey: Keys.language) ?? "en"
        self.prompt = defaults.string(forKey: Keys.prompt) ?? ""
        self.keepClipboard = defaults.bool(forKey: Keys.keepClipboard)

        if let rawMode = defaults.string(forKey: Keys.insertionMode),
           let mode = TextInsertionMode(rawValue: rawMode) {
            self.insertionMode = mode
        } else {
            self.insertionMode = .smart
        }

        if defaults.object(forKey: Keys.autoLearnCorrections) != nil {
            self.autoLearnCorrections = defaults.bool(forKey: Keys.autoLearnCorrections)
        } else {
            self.autoLearnCorrections = true
        }

        let savedWindow = defaults.integer(forKey: Keys.autoLearnWindowSeconds)
        self.autoLearnWindowSeconds = [15, 30, 60].contains(savedWindow) ? savedWindow : 30

        if let rawBackend = defaults.string(forKey: Keys.cleanupBackend),
           let backend = CleanupBackend(rawValue: rawBackend) {
            self.cleanupBackend = backend
        } else {
            self.cleanupBackend = TextCleanupEngine.isAppleIntelligenceAvailable ? .appleIntelligence : .rulesOnly
        }

        if let rawPreset = defaults.string(forKey: Keys.llmProviderPreset),
           let preset = LLMProviderPreset(rawValue: rawPreset) {
            self.llmProviderPreset = preset
        } else {
            self.llmProviderPreset = .ollama
        }

        self.removeFillers = defaults.object(forKey: Keys.removeFillers) as? Bool ?? true
        self.resolveSelfCorrections = defaults.object(forKey: Keys.resolveSelfCorrections) as? Bool ?? true
        self.formatLists = defaults.object(forKey: Keys.formatLists) as? Bool ?? true
        self.localLLMEndpoint = defaults.string(forKey: Keys.localLLMEndpoint) ?? LLMProviderPreset.ollama.defaultEndpoint
        self.localLLMModel = defaults.string(forKey: Keys.localLLMModel) ?? LLMProviderPreset.ollama.defaultModel
        self.localLLMAPIKey = SecretStore.read(key: Self.apiKeySecretKey, fileURL: secretsFileURL)
        self.enableSmartSpacing = defaults.object(forKey: Keys.enableSmartSpacing) as? Bool ?? true
        self.enablePerAppStyle = defaults.object(forKey: Keys.enablePerAppStyle) as? Bool ?? true
        self.enableContextPrompt = defaults.object(forKey: Keys.enableContextPrompt) as? Bool ?? true
        self.enableDevContext = defaults.object(forKey: Keys.enableDevContext) as? Bool ?? true
        self.enablePhoneticMatching = defaults.object(forKey: Keys.enablePhoneticMatching) as? Bool ?? true
        self.enableVoiceCommands = defaults.object(forKey: Keys.enableVoiceCommands) as? Bool ?? true
        self.enableSelectionRewrite = defaults.object(forKey: Keys.enableSelectionRewrite) as? Bool ?? true
        self.enableVADTrimming = defaults.object(forKey: Keys.enableVADTrimming) as? Bool ?? true
        self.autoPauseMedia = defaults.object(forKey: Keys.autoPauseMedia) as? Bool ?? false
        self.enableSoundEffects = defaults.object(forKey: Keys.enableSoundEffects) as? Bool ?? true
        self.enableLiveStreaming = defaults.object(forKey: Keys.enableLiveStreaming) as? Bool ?? true
        self.hasCompletedOnboarding = defaults.object(forKey: Keys.hasCompletedOnboarding) as? Bool ?? false

        self.launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = SMAppService.mainApp.status == .enabled
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private static func defaultInputDeviceName() -> String {
        let devices = AudioDeviceManager.listInputDevices()
        if let macbookMic = devices.first(where: { $0.name.hasPrefix("MacBook") }) {
            return macbookMic.name
        }
        return Self.systemDefaultDevice
    }
}
