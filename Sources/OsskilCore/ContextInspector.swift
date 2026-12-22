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
    /// Technical identifiers & filenames discovered from the active editor/project when in a `.code` app.
    public let codeIdentifiers: [String]
    /// Resolved local project directory for the active `.code` window, if detected.
    public let projectDirectory: String?

    /// Copy with fresh caret text, for when an earlier dictation landed after this was captured.
    public func updating(textBeforeCursor: String?) -> AppContextSnapshot {
        AppContextSnapshot(
            appName: appName,
            bundleID: bundleID,
            windowTitle: windowTitle,
            styleProfile: styleProfile,
            textBeforeCursor: textBeforeCursor,
            selectedText: nil,
            isSingleLineField: isSingleLineField,
            codeIdentifiers: codeIdentifiers,
            projectDirectory: projectDirectory
        )
    }

    public init(
        appName: String = "",
        bundleID: String = "",
        windowTitle: String = "",
        styleProfile: AppStyleProfile = .prose,
        textBeforeCursor: String? = nil,
        selectedText: String? = nil,
        isSingleLineField: Bool = false,
        codeIdentifiers: [String] = [],
        projectDirectory: String? = nil
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.styleProfile = styleProfile
        self.textBeforeCursor = textBeforeCursor
        self.selectedText = selectedText
        self.isSingleLineField = isSingleLineField
        self.codeIdentifiers = codeIdentifiers
        self.projectDirectory = projectDirectory
    }

    /// Extracts meaningful identifiers / file names from the active window title
    /// and discovered developer symbols to enrich Whisper's `initial_prompt`.
    public var promptHints: [String] {
        var seen = Set<String>()
        var result: [String] = []

        func addHint(_ token: String) {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 3, trimmed.count <= 40, trimmed.contains(where: { $0.isLetter }) else {
                return
            }
            if seen.insert(trimmed.lowercased()).inserted {
                result.append(trimmed)
            }
        }

        if !windowTitle.isEmpty {
            let separators = CharacterSet(charactersIn: " —–-|/\\:()[]")
            for part in windowTitle.components(separatedBy: separators) {
                addHint(part)
                if result.count >= 6 { break }
            }
        }

        for ident in codeIdentifiers {
            addHint(ident)
            if result.count >= 32 { break }
        }

        return result
    }
}

/// Extracts developer code identifiers (`camelCase`, `PascalCase`, `snake_case`, filenames)
/// from editor text and active project directories, with a short TTL cache so repeated dictations
/// stay instant.
public enum DeveloperContextExtractor {
    private static let ignoredDirectories: Set<String> = [
        ".git", ".build", ".swiftpm", "node_modules", "dist", "build", "target",
        ".next", ".nuxt", ".cache", "Pods", "DerivedData", "venv", ".venv", "__pycache__",
    ]

    private static let projectMarkers: [String] = [
        ".git", "Package.swift", "package.json", "Cargo.toml", "pyproject.toml", "go.mod", "Makefile",
    ]

    private static let codeExtensions: Set<String> = [
        "swift", "ts", "tsx", "js", "jsx", "py", "rs", "go", "c", "h", "cpp", "hpp",
        "m", "mm", "java", "kt", "rb", "php", "sh", "zsh", "lua", "sql", "json",
        "yaml", "yml", "toml", "md", "astro", "css", "html", "vue", "svelte",
    ]

    private struct CacheEntry {
        let capturedAt: Date
        let identifiers: [String]
    }

    @MainActor
    private static var directoryCache: [String: CacheEntry] = [:]

    /// Extracts compound identifiers and filenames from arbitrary editor/window text.
    public static func extractIdentifiers(from text: String, limit: Int = 64) -> [String] {
        guard !text.isEmpty else { return [] }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-."))
        var seen = Set<String>()
        var result: [String] = []

        var current = ""
        func flush() {
            guard !current.isEmpty else { return }
            let trimmed = current.trimmingCharacters(in: CharacterSet(charactersIn: ".-_"))
            current = ""
            guard trimmed.count >= 4, trimmed.count <= 48 else { return }

            if CodeIdentifierSplitter.isCompoundCodeIdentifier(trimmed) {
                if seen.insert(trimmed.lowercased()).inserted {
                    result.append(trimmed)
                }
                // For filenames like "DictationController.swift", also index the stem ("DictationController").
                if let dot = trimmed.lastIndex(of: ".") {
                    let ext = String(trimmed[trimmed.index(after: dot)...]).lowercased()
                    let stem = String(trimmed[..<dot])
                    if codeExtensions.contains(ext),
                       stem.count >= 4,
                       CodeIdentifierSplitter.isCompoundCodeIdentifier(stem),
                       seen.insert(stem.lowercased()).inserted {
                        result.append(stem)
                    }
                }
            }
        }

        for scalar in text.unicodeScalars {
            if allowed.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else {
                flush()
                if result.count >= limit { break }
            }
        }
        if result.count < limit {
            flush()
        }
        return result
    }

    /// Resolves a local file or directory path from a `file://` URL string or tilde/absolute path.
    public static func resolveLocalPath(from documentOrTitle: String) -> String? {
        let trimmed = documentOrTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let url = URL(string: trimmed), url.isFileURL {
            return url.path
        }

        // Look for an explicit absolute or ~/ path embedded in terminal window titles (e.g. "elliott@mac ~/Projects/osskil").
        let tokens = trimmed.components(separatedBy: CharacterSet(charactersIn: " —–-|()[]"))
        for token in tokens {
            guard token.hasPrefix("~/") || token.hasPrefix("/Users/") || token.hasPrefix("/Volumes/") else {
                continue
            }
            let expanded = NSString(string: token).expandingTildeInPath
            if FileManager.default.fileExists(atPath: expanded) {
                return expanded
            }
        }
        return nil
    }

    /// Walks up from `localPath` to find the nearest project root directory (bounded to 6 levels).
    /// Returns nil outside a project, so a terminal sitting in `~` never triggers a home folder scan.
    public static func findProjectRoot(from localPath: String) -> String? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: localPath, isDirectory: &isDir) else {
            return nil
        }

        var dirURL = URL(fileURLWithPath: localPath)
        if !isDir.boolValue {
            dirURL.deleteLastPathComponent()
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path

        for _ in 0..<6 {
            if dirURL.standardizedFileURL.path == home { return nil }
            for marker in projectMarkers {
                let candidate = dirURL.appendingPathComponent(marker).path
                if FileManager.default.fileExists(atPath: candidate) {
                    return dirURL.path
                }
            }
            let parent = dirURL.deletingLastPathComponent()
            if parent.path == dirURL.path || parent.path == "/" {
                break
            }
            dirURL = parent
        }

        return nil
    }

    /// Performs a fast, bounded scan of project filenames (max 120 entries, depth <= 3, 15s cache).
    @MainActor
    public static func scanProjectIdentifiers(at rootPath: String, maxFiles: Int = 120) -> [String] {
        let now = Date()
        if let cached = directoryCache[rootPath], now.timeIntervalSince(cached.capturedAt) < 15 {
            return cached.identifiers
        }

        var seen = Set<String>()
        var identifiers: [String] = []
        let fm = FileManager.default
        // Runs as recording starts, so large repositories must not hold it up.
        let deadline = now.addingTimeInterval(0.05)

        func walk(_ url: URL, depth: Int) {
            guard depth <= 3, identifiers.count < maxFiles else { return }
            guard let items = try? fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            for item in items {
                guard identifiers.count < maxFiles, Date() < deadline else { return }
                let name = item.lastPathComponent
                if ignoredDirectories.contains(name) { continue }

                let isDirectory = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDirectory {
                    if CodeIdentifierSplitter.isCompoundCodeIdentifier(name),
                       seen.insert(name.lowercased()).inserted {
                        identifiers.append(name)
                    }
                    walk(item, depth: depth + 1)
                } else {
                    let ext = item.pathExtension.lowercased()
                    guard codeExtensions.contains(ext) else { continue }
                    let stem = item.deletingPathExtension().lastPathComponent
                    if stem.count >= 4, CodeIdentifierSplitter.isCompoundCodeIdentifier(stem) {
                        if seen.insert(stem.lowercased()).inserted {
                            identifiers.append(stem)
                        }
                    }
                    if name.count >= 5, seen.insert(name.lowercased()).inserted {
                        identifiers.append(name)
                    }
                }
            }
        }

        walk(URL(fileURLWithPath: rootPath), depth: 0)
        directoryCache[rootPath] = CacheEntry(capturedAt: now, identifiers: identifiers)
        return identifiers
    }
}

/// Captures active app, window title, selected text, pre-cursor text, and developer symbols via Accessibility.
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

    public static func capture(enableDevContext: Bool = true) -> AppContextSnapshot {
        let front = NSWorkspace.shared.frontmostApplication
        let appName = front?.localizedName ?? ""
        let bundleID = front?.bundleIdentifier ?? ""
        let style = classifyApp(bundleID: bundleID, appName: appName)

        guard Permissions.isAccessibilityTrusted else {
            return AppContextSnapshot(appName: appName, bundleID: bundleID, styleProfile: style)
        }

        // An unresponsive app would otherwise block each query for up to 6 seconds.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.3)

        let focusedWindow = front.flatMap { focusedWindowElement(pid: $0.processIdentifier) }
        let windowTitle = focusedWindow.flatMap { stringAttribute(of: $0, attribute: kAXTitleAttribute as CFString) } ?? ""
        let documentAttr = focusedWindow.flatMap { stringAttribute(of: $0, attribute: kAXDocumentAttribute as CFString) } ?? ""
        let element = FocusedTextField.focusedElement()
        let role = element.flatMap { FocusedTextField.role(of: $0) }
        let isSingleLine = (role == kAXTextFieldRole || role == kAXComboBoxRole)
        let selected = element.flatMap { FocusedTextField.selectedText(of: $0) }

        var beforeCursor: String?
        var surroundingCodeWindow: String?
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

            if style == .code && enableDevContext {
                let codeStart = max(0, loc - 1200)
                let codeEnd = min(utf16.count, loc + 800)
                if let sIdx = utf16.index(utf16.startIndex, offsetBy: codeStart, limitedBy: utf16.endIndex),
                   let eIdx = utf16.index(utf16.startIndex, offsetBy: codeEnd, limitedBy: utf16.endIndex),
                   let slice = String(utf16[sIdx..<eIdx]) {
                    surroundingCodeWindow = slice
                }
            }
        }

        var codeIdentifiers: [String] = []
        var projectDir: String?
        if style == .code && enableDevContext {
            var seen = Set<String>()
            func appendUnique(_ items: [String]) {
                for item in items where seen.insert(item.lowercased()).inserted {
                    codeIdentifiers.append(item)
                    if codeIdentifiers.count >= 120 { return }
                }
            }

            appendUnique(DeveloperContextExtractor.extractIdentifiers(from: windowTitle, limit: 16))
            if let selected {
                appendUnique(DeveloperContextExtractor.extractIdentifiers(from: selected, limit: 32))
            }
            if let surroundingCodeWindow {
                appendUnique(DeveloperContextExtractor.extractIdentifiers(from: surroundingCodeWindow, limit: 64))
            }

            let localPath = DeveloperContextExtractor.resolveLocalPath(from: documentAttr)
                ?? DeveloperContextExtractor.resolveLocalPath(from: windowTitle)
            if let localPath, let root = DeveloperContextExtractor.findProjectRoot(from: localPath) {
                projectDir = root
                appendUnique(DeveloperContextExtractor.scanProjectIdentifiers(at: root, maxFiles: 90))
            }
        }

        return AppContextSnapshot(
            appName: appName,
            bundleID: bundleID,
            windowTitle: windowTitle,
            styleProfile: style,
            textBeforeCursor: beforeCursor,
            selectedText: selected,
            isSingleLineField: isSingleLine,
            codeIdentifiers: codeIdentifiers,
            projectDirectory: projectDir
        )
    }

    private static func focusedWindowElement(pid: pid_t) -> AXUIElement? {
        let appEl = AXUIElementCreateApplication(pid)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let winRef, CFGetTypeID(winRef) == AXUIElementGetTypeID() else {
            return nil
        }
        return (winRef as! AXUIElement)
    }

    private static func stringAttribute(of element: AXUIElement, attribute: CFString) -> String? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &valueRef) == .success else {
            return nil
        }
        return valueRef as? String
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
        // Keep names and places ("Sarah", "London"), which aren't words in lowercase.
        guard CommonWords.isCommon(firstWord) else { return text }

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
