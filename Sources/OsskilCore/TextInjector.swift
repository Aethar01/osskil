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
    public static let syntheticEventTag: Int64 = 0x4F53_534B // "OSSK"

    /// Standard NSPasteboard marker types respected by Raycast, Maccy, Alfred, Paste, etc.
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let autoGeneratedType = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")

    private var restoreTask: Task<Void, Never>?
    private var typingTask: Task<Void, Never>?

    public init() {}

    public func insert(
        _ text: String,
        mode: TextInsertionMode,
        keepClipboard: Bool
    ) {
        guard !text.isEmpty else { return }

        if keepClipboard {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
        }

        switch mode {
        case .smart:
            if tryAccessibilityInsert(text) {
                return
            }
            pasteViaClipboard(text, keepClipboard: keepClipboard)

        case .unicodeTyping:
            typeUnicode(text)

        case .clipboardPaste:
            pasteViaClipboard(text, keepClipboard: keepClipboard)
        }
    }

    /// Backwards-compatible convenience wrapper.
    public func paste(_ text: String, keepClipboard: Bool) {
        insert(text, mode: .smart, keepClipboard: keepClipboard)
    }

    // MARK: - 1. Direct Accessibility Insertion

    private func tryAccessibilityInsert(_ text: String) -> Bool {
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

        let err = AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            text as CFTypeRef
        )
        guard err == .success else { return false }

        // Verify the field actually updated (some Electron/custom controls return .success and no-op).
        guard let afterValue = FocusedTextField.textValue(of: element) else {
            return false
        }
        return afterValue != beforeValue && afterValue.contains(text)
    }

    // MARK: - 2. Synthetic Unicode Typing (Zero Clipboard)

    private func typeUnicode(_ text: String) {
        typingTask?.cancel()
        typingTask = Task { @MainActor in
            guard let source = CGEventSource(stateID: .privateState) else { return }
            source.userData = Self.syntheticEventTag
            await postUnicodeText(text, source: source)
        }
    }

    private func postUnicodeText(_ text: String, source: CGEventSource) async {
        let lines = text.components(separatedBy: .newlines)
        for (lineIndex, line) in lines.enumerated() {
            if Task.isCancelled { return }
            let units = Array(line.utf16)
            let chunkSize = 16
            var offset = 0
            while offset < units.count {
                if Task.isCancelled { return }
                let end = min(offset + chunkSize, units.count)
                var chunk = Array(units[offset..<end])
                if let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                   let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                    keyDown.flags = []
                    keyUp.flags = []
                    keyDown.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                    keyUp.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                    keyDown.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    keyUp.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    keyDown.post(tap: .cghidEventTap)
                    keyUp.post(tap: .cghidEventTap)
                }
                offset = end
                if offset < units.count {
                    try? await Task.sleep(for: .milliseconds(3))
                }
            }

            if lineIndex < lines.count - 1 {
                let returnKey = CGKeyCode(kVK_Return)
                if let keyDown = CGEvent(keyboardEventSource: source, virtualKey: returnKey, keyDown: true),
                   let keyUp = CGEvent(keyboardEventSource: source, virtualKey: returnKey, keyDown: false) {
                    keyDown.flags = []
                    keyUp.flags = []
                    keyDown.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    keyUp.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    keyDown.post(tap: .cghidEventTap)
                    keyUp.post(tap: .cghidEventTap)
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    // MARK: - 3. Transient Clipboard Paste + Restore

    private func pasteViaClipboard(_ text: String, keepClipboard: Bool) {
        restoreTask?.cancel()
        restoreTask = nil

        let pasteboard = NSPasteboard.general
        let savedItems: [[NSPasteboard.PasteboardType: Data]] = keepClipboard
            ? []
            : snapshotPasteboard(pasteboard)

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if !keepClipboard {
            // Mark as transient & auto-generated so clipboard history managers ignore this paste.
            item.setData(Data(), forType: Self.transientType)
            item.setData(Data(), forType: Self.autoGeneratedType)
        }
        pasteboard.writeObjects([item])
        let changeCountAfterWrite = pasteboard.changeCount

        postCommandV()

        if !keepClipboard {
            restoreTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { return }
                if pasteboard.changeCount == changeCountAfterWrite {
                    self.restorePasteboard(pasteboard, items: savedItems)
                }
            }
        }
    }

    /// Applies a minimal live-streaming diff (`oldText` -> `newText`) directly via
    /// synthetic Backspace + Unicode key events (zero clipboard touches).
    /// Uses `.privateState` and explicitly clears `flags = []` so physically held
    /// push-to-talk modifiers (e.g. Right Option) never leak into synthetic events.
    public func applyLiveDiff(from oldText: String, to newText: String) async {
        let diff = LiveTextDiff.compute(from: oldText, to: newText)
        guard !diff.isEmpty else { return }

        guard let source = CGEventSource(stateID: .privateState) else { return }
        source.userData = Self.syntheticEventTag

        if diff.deleteCount > 0 {
            let deleteKey = CGKeyCode(kVK_Delete)
            for i in 0..<diff.deleteCount {
                if let keyDown = CGEvent(keyboardEventSource: source, virtualKey: deleteKey, keyDown: true),
                   let keyUp = CGEvent(keyboardEventSource: source, virtualKey: deleteKey, keyDown: false) {
                    keyDown.flags = []
                    keyUp.flags = []
                    keyDown.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    keyUp.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                    keyDown.post(tap: .cghidEventTap)
                    keyUp.post(tap: .cghidEventTap)
                }
                // Brief pacing every few deletes so Electron/browsers don't drop events.
                if (i + 1) % 6 == 0 {
                    try? await Task.sleep(for: .milliseconds(2))
                }
            }
            if !diff.insertText.isEmpty {
                try? await Task.sleep(for: .milliseconds(3))
            }
        }

        if !diff.insertText.isEmpty {
            await postUnicodeText(diff.insertText, source: source)
        }
    }

    /// Sends `⌘Z` to undo the last dictation insertion (used by the "scratch that" voice command).
    public func sendUndo() {
        guard let source = CGEventSource(stateID: .privateState) else { return }
        source.userData = Self.syntheticEventTag

        let zKey = CGKeyCode(kVK_ANSI_Z)
        if let keyDown = CGEvent(keyboardEventSource: source, virtualKey: zKey, keyDown: true),
           let keyUp = CGEvent(keyboardEventSource: source, virtualKey: zKey, keyDown: false) {
            keyDown.flags = .maskCommand
            keyUp.flags = .maskCommand
            keyDown.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            keyUp.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
        }
    }

    /// Sends `⌥⌫` to delete the last word before the cursor.
    public func deleteLastWord() {
        guard let source = CGEventSource(stateID: .privateState) else { return }
        source.userData = Self.syntheticEventTag

        let deleteKey = CGKeyCode(kVK_Delete)
        if let keyDown = CGEvent(keyboardEventSource: source, virtualKey: deleteKey, keyDown: true),
           let keyUp = CGEvent(keyboardEventSource: source, virtualKey: deleteKey, keyDown: false) {
            keyDown.flags = .maskAlternate
            keyUp.flags = .maskAlternate
            keyDown.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            keyUp.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
        }
    }

    /// Deletes `count` characters backward using paced synthetic Backspace events.
    public func deleteBackward(count: Int) async {
        guard count > 0, let source = CGEventSource(stateID: .privateState) else { return }
        source.userData = Self.syntheticEventTag

        let deleteKey = CGKeyCode(kVK_Delete)
        for i in 0..<count {
            if let keyDown = CGEvent(keyboardEventSource: source, virtualKey: deleteKey, keyDown: true),
               let keyUp = CGEvent(keyboardEventSource: source, virtualKey: deleteKey, keyDown: false) {
                keyDown.flags = []
                keyUp.flags = []
                keyDown.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                keyUp.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                keyDown.post(tap: .cghidEventTap)
                keyUp.post(tap: .cghidEventTap)
            }
            if (i + 1) % 8 == 0 {
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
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

        guard let source = CGEventSource(stateID: .privateState) else { return }
        source.userData = Self.syntheticEventTag
        let leftKey = CGKeyCode(kVK_LeftArrow)
        for i in 0..<count {
            if let keyDown = CGEvent(keyboardEventSource: source, virtualKey: leftKey, keyDown: true),
               let keyUp = CGEvent(keyboardEventSource: source, virtualKey: leftKey, keyDown: false) {
                keyDown.flags = .maskShift
                keyUp.flags = .maskShift
                keyDown.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                keyUp.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                keyDown.post(tap: .cghidEventTap)
                keyUp.post(tap: .cghidEventTap)
            }
            if (i + 1) % 10 == 0 {
                try? await Task.sleep(for: .milliseconds(2))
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

    private func postCommandV() {
        guard let source = CGEventSource(stateID: .privateState) else { return }
        source.userData = Self.syntheticEventTag

        let vKey = CGKeyCode(kVK_ANSI_V)
        if let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true),
           let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false) {
            keyDown.flags = .maskCommand
            keyUp.flags = .maskCommand
            keyDown.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            keyUp.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
        }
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
