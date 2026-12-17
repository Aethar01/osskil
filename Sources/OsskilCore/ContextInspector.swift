import AppKit
import ApplicationServices
import Foundation

public enum AppStyleProfile: String, CaseIterable, Identifiable, Codable, Sendable {
    case prose
    case chat
    case code

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .prose: "Prose"
        case .chat: "Chat (Casual)"
        case .code: "Developer / Code"
        }
    }
}

public struct AppContextSnapshot: Sendable {
    public let appName: String
    public let bundleID: String
    public let windowTitle: String
    public let styleProfile: AppStyleProfile
    /// Text immediately before the caret (up to 64 chars) if readable via Accessibility.
    public let textBeforeCursor: String?
    /// Currently highlighted text in the focused control, if any (used for Select + Speak Rewrite).
    public let selectedText: String?
    /// Whether the focused field appears to be a single-line input (e.g. search bar, URL bar).
    public let isSingleLineField: Bool

    public init(
        appName: String = "",
        bundleID: String = "",
        windowTitle: String = "",
        styleProfile: AppStyleProfile = .prose,
        textBeforeCursor: String? = nil,
        selectedText: String? = nil,
        isSingleLineField: Bool = false
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.styleProfile = styleProfile
        self.textBeforeCursor = textBeforeCursor
        self.selectedText = selectedText
        self.isSingleLineField = isSingleLineField
    }

    /// Extracts meaningful identifiers / file names from the active window title
    /// to enrich Whisper's `initial_prompt`.
    public var promptHints: [String] {
        guard !windowTitle.isEmpty else { return [] }
        let separators = CharacterSet(charactersIn: " —–-|/\\:()[]")
        let parts = windowTitle.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { token in
                token.count >= 3 && token.count <= 36 && token.contains(where: { $0.isLetter })
            }
        var seen = Set<String>()
        var result: [String] = []
        for p in parts {
            let key = p.lowercased()
            if seen.insert(key).inserted {
                result.append(p)
            }
            if result.count >= 6 { break }
        }
        return result
    }
}

/// Captures active app, window title, selected text, and pre-cursor text via Accessibility.
@MainActor
public enum ContextInspector {
    private static let codeAppHints: [String] = [
        "ghostty", "iterm", "terminal", "warp", "alacritty", "kitty", "wezterm",
        "vscode", "code", "cursor", "zed", "xcode", "windsurf", "jetbrains",
        "intellij", "pycharm", "webstorm", "goland", "clion", "sublime", "nova",
        "t3", "antigravity", "conductor",
    ]

    private static let chatAppHints: [String] = [
        "slack", "discord", "mobilesms", "messages", "whatsapp", "telegram",
        "signal", "teams", "zoom", "messenger", "beeper", "element",
    ]

    public static func classifyApp(bundleID: String, appName: String) -> AppStyleProfile {
        let haystack = (bundleID + " " + appName).lowercased()
        if codeAppHints.contains(where: { haystack.contains($0) }) {
            return .code
        }
        if chatAppHints.contains(where: { haystack.contains($0) }) {
            return .chat
        }
        return .prose
    }

    public static func capture() -> AppContextSnapshot {
        let front = NSWorkspace.shared.frontmostApplication
        let appName = front?.localizedName ?? ""
        let bundleID = front?.bundleIdentifier ?? ""
        let style = classifyApp(bundleID: bundleID, appName: appName)

        guard Permissions.isAccessibilityTrusted else {
            return AppContextSnapshot(appName: appName, bundleID: bundleID, styleProfile: style)
        }

        let windowTitle = front.flatMap { focusedWindowTitle(pid: $0.processIdentifier) } ?? ""
        let element = FocusedTextField.focusedElement()
        let role = element.flatMap { FocusedTextField.role(of: $0) }
        let isSingleLine = (role == kAXTextFieldRole || role == kAXComboBoxRole)
        let selected = element.flatMap { FocusedTextField.selectedText(of: $0) }

        var beforeCursor: String?
        if let element,
           let value = FocusedTextField.textValue(of: element),
           value.utf16.count < 50_000,
           let range = FocusedTextField.selectedRange(of: element),
           range.location >= 0 {
            let utf16 = value.utf16
            let loc = min(range.location, utf16.count)
            let start = max(0, loc - 64)
            if let sIdx = utf16.index(utf16.startIndex, offsetBy: start, limitedBy: utf16.endIndex),
               let eIdx = utf16.index(utf16.startIndex, offsetBy: loc, limitedBy: utf16.endIndex),
               let slice = String(utf16[sIdx..<eIdx]) {
                beforeCursor = slice
            }
        }

        return AppContextSnapshot(
            appName: appName,
            bundleID: bundleID,
            windowTitle: windowTitle,
            styleProfile: style,
            textBeforeCursor: beforeCursor,
            selectedText: selected,
            isSingleLineField: isSingleLine
        )
    }

    private static func focusedWindowTitle(pid: pid_t) -> String? {
        let appEl = AXUIElementCreateApplication(pid)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let winRef, CFGetTypeID(winRef) == AXUIElementGetTypeID() else {
            return nil
        }
        var titleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(winRef as! AXUIElement, kAXTitleAttribute as CFString, &titleRef) == .success else {
            return nil
        }
        return titleRef as? String
    }
}

/// Applies smart spacing, mid-sentence capitalization, and per-app style rules
/// based on the captured `AppContextSnapshot`.
public enum ContextFormatter {
    public static func format(
        _ text: String,
        context: AppContextSnapshot,
        enableSmartSpacing: Bool,
        enablePerAppStyle: Bool,
        protectedWords: Set<String> = []
    ) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return "" }

        if enablePerAppStyle {
            result = applyStyle(result, profile: context.styleProfile, isSingleLine: context.isSingleLineField)
        }

        if enableSmartSpacing, let before = context.textBeforeCursor, !before.isEmpty {
            result = applyMidSentenceCasing(result, textBeforeCursor: before, protectedWords: protectedWords)
            if needsLeadingSpace(textBeforeCursor: before, inserting: result) {
                result = " " + result
            }
        }

        return result
    }

    private static func applyStyle(
        _ text: String,
        profile: AppStyleProfile,
        isSingleLine: Bool
    ) -> String {
        // In chat apps or single-line inputs, drop a trailing period on short single-sentence replies.
        if (profile == .chat || isSingleLine) && text.hasSuffix(".") && !text.hasSuffix("...") {
            let sentenceBreaks = text.dropLast().filter { $0 == "." || $0 == "!" || $0 == "?" || $0 == "\n" }
            if sentenceBreaks.isEmpty && text.count <= 140 {
                return String(text.dropLast())
            }
        }
        return text
    }

    private static func applyMidSentenceCasing(
        _ text: String,
        textBeforeCursor: String,
        protectedWords: Set<String>
    ) -> String {
        let trimmedBefore = textBeforeCursor.trimmingCharacters(in: .whitespaces)
        guard let lastNonSpace = trimmedBefore.last else { return text }

        // After sentence-ending punctuation or newline, keep capital letter.
        if ".!?\n:".contains(lastNonSpace) {
            return text
        }

        // Only lowercase the opening character if the first word isn't "I", an acronym, or a dictionary proper noun.
        guard let firstChar = text.first, firstChar.isUppercase else { return text }
        let firstWord = String(text.prefix(while: { $0.isLetter || $0 == "'" }))
        if firstWord == "I" || firstWord.hasPrefix("I'") { return text }
        // Preserve acronyms (API, CLI, URL) and camelCase/PascalCase (SwiftUI, GitHub).
        if firstWord.dropFirst().contains(where: { $0.isUppercase }) { return text }
        if protectedWords.contains(firstWord.lowercased()) { return text }

        return firstChar.lowercased() + text.dropFirst()
    }

    private static func needsLeadingSpace(textBeforeCursor: String, inserting: String) -> Bool {
        guard let last = textBeforeCursor.last, let first = inserting.first else {
            return false
        }
        if last.isWhitespace || "([{\"'/`".contains(last) {
            return false
        }
        // Don't insert a space before punctuation.
        if ".,!?;:)]}\"'".contains(first) {
            return false
        }
        return true
    }
}
