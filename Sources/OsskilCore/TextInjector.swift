import AppKit
import ApplicationServices
import AVFoundation
import Carbon.HIToolbox
import Foundation

/// Helper for macOS Accessibility and Microphone permissions.
public enum Permissions {
    public static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    public static func requestAccessibilityPrompt() -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public static var microphoneStatus: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    public static func requestMicrophoneAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public static func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Shared Accessibility helpers for inspecting and mutating the currently focused text field.
public enum FocusedTextField {
    public static func focusedElement() -> AXUIElement? {
        let systemWide = AXUIElementCreateSystemWide()
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &value
        )
        guard err == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return (value as! AXUIElement)
    }

    public static func role(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value)
        guard err == .success else { return nil }
        return value as? String
    }

    public static func textValue(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value)
        guard err == .success else { return nil }
        return value as? String
    }

    public static func selectedText(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value)
        guard err == .success else { return nil }
        let str = value as? String
        return (str?.isEmpty == false) ? str : nil
    }

    public static func selectedRange(of element: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value)
        guard err == .success, let value, CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        var range = CFRange(location: 0, length: 0)
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else {
            return nil
        }
        return range
    }

    /// Up to `limit` UTF-16 units of text before the caret in the focused field, or nil if unreadable.
    public static func textBeforeCaret(limit: Int) -> String? {
        guard let element = focusedElement(),
              let value = textValue(of: element), value.utf16.count < 50_000,
              let range = selectedRange(of: element), range.location >= 0 else {
            return nil
        }
        let units = value.utf16
        let end = units.index(units.startIndex, offsetBy: min(range.location, units.count))
        let start = units.index(end, offsetBy: -limit, limitedBy: units.startIndex) ?? units.startIndex
        return String(units[start..<end])
    }

    public static func isSelectedTextSettable(on element: AXUIElement) -> Bool {
        var settable: DarwinBoolean = false
        let err = AXUIElementIsAttributeSettable(
            element,
            kAXSelectedTextAttribute as CFString,
            &settable
        )
        return err == .success && settable.boolValue
    }
}

/// Minimal incremental edit from `oldText` to `newText` sharing their longest common prefix.
public struct LiveTextDiff: Equatable, Sendable {
    public let deleteCount: Int
    public let insertText: String

    public var isEmpty: Bool {
        deleteCount == 0 && insertText.isEmpty
    }

    public static func compute(from oldText: String, to newText: String) -> LiveTextDiff {
        if oldText == newText {
            return LiveTextDiff(deleteCount: 0, insertText: "")
        }

        let oldChars = Array(oldText)
        let newChars = Array(newText)
        let minLen = min(oldChars.count, newChars.count)

        var common = 0
        while common < minLen && oldChars[common] == newChars[common] {
            common += 1
        }

        let deleteCount = oldChars.count - common
        let insertText = common < newChars.count ? String(newChars[common...]) : ""
        return LiveTextDiff(deleteCount: deleteCount, insertText: insertText)
    }
}

/// Inserts transcribed text into the currently focused application using:
/// 1. Direct Accessibility (`kAXSelectedTextAttribute`) when supported & verified (zero clipboard),
/// 2. Synthetic Unicode key events (`CGEvent.keyboardSetUnicodeString`, zero clipboard), or
/// 3. Transient clipboard paste (`⌘V`) tagged so clipboard managers ignore it, then restored.
@MainActor
public final class TextInjector {
    /// Custom marker placed in `eventSourceUserData` so `HotkeyMonitor` ignores synthetic events.
    nonisolated public static let syntheticEventTag: Int64 = 0x4F53_534B // "OSSK"

    /// Standard NSPasteboard marker types respected by Raycast, Maccy, Alfred, Paste, etc.
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let autoGeneratedType = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")

    /// How text ended up in the field, which decides how it can be undone.
    public enum InsertionMethod: Sendable {
        case accessibility
        case typing
        case paste
    }

    private var editQueue: Task<Void, Never>?
    private var restoreTask: Task<Void, Never>?
    private var savedClipboard: [[NSPasteboard.PasteboardType: Data]] = []
    private var pasteChangeCount = 0

    public init() {}

    /// Runs edits one at a time and always to completion, even if the calling task is cancelled.
    /// A half-applied edit would leave the caller wrong about what is in the field, and its next
    /// round of backspaces would eat into the user's own text.
    private func perform<T: Sendable>(_ edit: @escaping @MainActor () async -> T) async -> T {
        let previous = editQueue
        let task = Task { @MainActor in
            await previous?.value
            return await edit()
        }
        editQueue = Task { _ = await task.value }
        return await task.value
    }

    /// Waits until every edit requested so far has been applied.
    public func waitForPendingEdits() async {
        await editQueue?.value
    }

    @discardableResult
    public func insert(
        _ text: String,
        mode: TextInsertionMode,
        keepClipboard: Bool
    ) async -> InsertionMethod {
        await perform {
            let finalClipboard = keepClipboard ? text : nil
            switch mode {
            case .smart:
                if await self.tryAccessibilityInsert(text) {
                    self.setClipboard(finalClipboard)
                    return .accessibility
                }
                self.pasteViaClipboard(text, finalClipboard: finalClipboard)
                return .paste

            case .unicodeTyping:
                await self.postUnicodeText(text)
                self.setClipboard(finalClipboard)
                return .typing

            case .clipboardPaste:
                self.pasteViaClipboard(text, finalClipboard: finalClipboard)
                return .paste
            }
        }
    }

    private func setClipboard(_ text: String?) {
        guard let text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - 1. Direct Accessibility Insertion

    private func tryAccessibilityInsert(_ text: String) async -> Bool {
        guard let element = FocusedTextField.focusedElement() else { return false }

        // Avoid AX mutation on web views / terminals where AXSelectedText can be misleading.
        if let role = FocusedTextField.role(of: element),
           role != kAXTextFieldRole && role != kAXTextAreaRole && role != kAXComboBoxRole {
            return false
        }

        guard FocusedTextField.isSelectedTextSettable(on: element),
              let beforeValue = FocusedTextField.textValue(of: element) else {
            return false
        }

        // Skip huge documents where reading/comparing the full AXValue could be slow.
        guard beforeValue.utf16.count < 50_000 else { return false }

        // Replacing a selection with identical text would look like a no-op below.
        if FocusedTextField.selectedText(of: element) == text { return true }

        let err = AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            text as CFTypeRef
        )
        guard err == .success else { return false }

        // Some Electron/custom controls return .success and do nothing. Any change at all means the
        // text went in (the field may have reformatted it), and pasting as well would duplicate it.
        if FocusedTextField.textValue(of: element) != beforeValue { return true }
        try? await Task.sleep(for: .milliseconds(40))
        return FocusedTextField.textValue(of: element) != beforeValue
    }

    // MARK: - 2. Synthetic Unicode Typing (Zero Clipboard)

    private static let terminalHints = [
        "terminal", "iterm", "ghostty", "warp", "alacritty", "kitty", "wezterm",
    ]

    private func postKey(_ key: Int, flags: CGEventFlags = [], units: [UniChar]? = nil) {
        guard let source = CGEventSource(stateID: .privateState) else { return }
        source.userData = Self.syntheticEventTag
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: keyDown) else {
                continue
            }
            // Always set explicitly so a physically held push-to-talk modifier never leaks in.
            event.flags = flags
            if let units {
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            }
            event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            event.post(tap: .cghidEventTap)
        }
    }

    /// Splits text into chunks small enough for one key event, never cutting an emoji in half.
    nonisolated static func typingChunks(_ line: String, size: Int = 16) -> [[UniChar]] {
        let units = Array(line.utf16)
        var chunks: [[UniChar]] = []
        var offset = 0
        while offset < units.count {
            var end = min(offset + size, units.count)
            if end < units.count, end - offset > 1, UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
            chunks.append(Array(units[offset..<end]))
            offset = end
        }
        return chunks
    }

    private func postUnicodeText(_ text: String) async {
        let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier?.lowercased() ?? ""
        let isTerminal = Self.terminalHints.contains { bundleID.contains($0) }

        for (index, line) in text.components(separatedBy: .newlines).enumerated() {
            if index > 0 {
                // A plain Return would send the message in chat apps or run the command in a shell.
                if isTerminal {
                    postKey(kVK_Space, units: Array(" ".utf16))
                } else {
                    postKey(kVK_Return, flags: .maskShift)
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
            for chunk in Self.typingChunks(line) {
                postKey(0, units: chunk)
                try? await Task.sleep(for: .milliseconds(3))
            }
        }
    }

    private func postBackspaces(_ count: Int) async {
        for i in 0..<count {
            postKey(kVK_Delete)
            // Brief pacing every few deletes so Electron/browsers don't drop events.
            if (i + 1) % 6 == 0 {
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
    }

    // MARK: - 3. Transient Clipboard Paste + Restore

    /// Pastes `text`, then leaves `finalClipboard` on the clipboard, or restores what was there if nil.
    private func pasteViaClipboard(_ text: String, finalClipboard: String?) {
        let pasteboard = NSPasteboard.general
        // If the previous paste hasn't been restored yet, the clipboard still holds our own text.
        if restoreTask == nil || pasteboard.changeCount != pasteChangeCount {
            savedClipboard = finalClipboard == nil ? snapshotPasteboard(pasteboard) : []
        }
        restoreTask?.cancel()
        restoreTask = nil

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if finalClipboard != text {
            // Mark as transient & auto-generated so clipboard history managers ignore this paste.
            item.setData(Data(), forType: Self.transientType)
            item.setData(Data(), forType: Self.autoGeneratedType)
        }
        pasteboard.writeObjects([item])
        pasteChangeCount = pasteboard.changeCount

        postKey(kVK_ANSI_V, flags: .maskCommand)

        if finalClipboard == text { return }
        restoreTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            if pasteboard.changeCount == self.pasteChangeCount {
                if let finalClipboard {
                    self.setClipboard(finalClipboard)
                } else {
                    self.restorePasteboard(pasteboard, items: self.savedClipboard)
                }
            }
            self.savedClipboard = []
            self.restoreTask = nil
        }
    }

    /// Turns `oldText` (which must end at the caret) into `newText` with the fewest edits, using
    /// synthetic Backspace + Unicode key events.
    /// - Parameters:
    ///   - allowPaste: Paste text containing line breaks instead of typing it, so it can't trigger
    ///     "send" in chat apps. Pass false when the user chose never to touch the clipboard.
    ///   - finalClipboard: Text to leave on the clipboard afterwards, if any.
    public func applyLiveDiff(
        from oldText: String,
        to newText: String,
        allowPaste: Bool = false,
        finalClipboard: String? = nil
    ) async {
        await perform {
            let diff = LiveTextDiff.compute(from: oldText, to: newText)
            if diff.deleteCount > 0 {
                await self.postBackspaces(diff.deleteCount)
                try? await Task.sleep(for: .milliseconds(3))
            }
            if allowPaste && diff.insertText.contains(where: \.isNewline) {
                self.pasteViaClipboard(diff.insertText, finalClipboard: finalClipboard)
            } else {
                await self.postUnicodeText(diff.insertText)
                self.setClipboard(finalClipboard)
            }
        }
    }

    /// Sends `⌘Z` to undo the last dictation insertion (used by the "scratch that" voice command).
    public func sendUndo() async {
        await perform { self.postKey(kVK_ANSI_Z, flags: .maskCommand) }
    }

    /// Sends `⌥⌫` to delete the last word before the cursor.
    public func deleteLastWord() async {
        await perform { self.postKey(kVK_Delete, flags: .maskAlternate) }
    }

    /// Deletes `count` characters backward using paced synthetic Backspace events.
    public func deleteBackward(count: Int) async {
        await perform { await self.postBackspaces(count) }
    }

    /// Selects `count` characters backward from the current caret position.
    /// Prefers direct Accessibility `kAXSelectedTextRangeAttribute` when available,
    /// falling back to synthetic `⇧←` events for terminals/Electron/browsers.
    public func selectBackward(count: Int) async {
        guard count > 0 else { return }

        if let element = FocusedTextField.focusedElement(),
           let currentRange = FocusedTextField.selectedRange(of: element),
           currentRange.location >= count {
            var newRange = CFRange(location: currentRange.location - count, length: count)
            if let axVal = AXValueCreate(.cfRange, &newRange),
               AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, axVal) == .success {
                return
            }
        }

        await perform {
            for i in 0..<count {
                self.postKey(kVK_LeftArrow, flags: .maskShift)
                if (i + 1) % 10 == 0 {
                    try? await Task.sleep(for: .milliseconds(2))
                }
            }
        }
    }

    /// Computes how many characters back the last sentence extends inside `textBeforeCursor`.
    nonisolated public static func lastSentenceLength(in textBeforeCursor: String) -> Int {
        guard !textBeforeCursor.isEmpty else { return 0 }
        let chars = Array(textBeforeCursor)
        var end = chars.count
        // Skip trailing spaces after the last sentence.
        while end > 0 && chars[end - 1].isWhitespace {
            end -= 1
        }
        guard end > 0 else { return chars.count }

        // If the last non-space char is sentence punctuation, step before it so we find the PREVIOUS boundary.
        var scan = end - 1
        if ".!?".contains(chars[scan]) {
            scan -= 1
        }
        while scan >= 0 {
            let ch = chars[scan]
            if ch == "\n" {
                return chars.count - (scan + 1)
            }
            if ".!?".contains(ch), scan + 1 < chars.count, chars[scan + 1].isWhitespace {
                var start = scan + 1
                while start < chars.count && chars[start] == " " {
                    start += 1
                }
                return chars.count - start
            }
            scan -= 1
        }
        return chars.count
    }

    private func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        return items.map { item in
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    dict[type] = data
                }
            }
            return dict
        }
    }

    private func restorePasteboard(
        _ pasteboard: NSPasteboard,
        items: [[NSPasteboard.PasteboardType: Data]]
    ) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored: [NSPasteboardItem] = items.map { dict in
            let item = NSPasteboardItem()
            for (type, data) in dict {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(restored)
    }
}
