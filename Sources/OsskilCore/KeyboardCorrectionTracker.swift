import AppKit
import Carbon.HIToolbox
import Foundation

public struct KeystrokeEvent: Sendable {
    public let keyCode: UInt16
    public let flags: CGEventFlags
    public let characters: String

    public init(keyCode: UInt16, flags: CGEventFlags, characters: String) {
        self.keyCode = keyCode
        self.flags = flags
        self.characters = characters
    }
}

/// Pure virtual-buffer keystroke tracker that detects post-dictation spelling corrections
/// in apps that don't expose Accessibility `AXValue` (terminals, Chrome/Arc, Slack, Electron, IDEs).
public struct KeyboardCorrectionEngine: Sendable {
    public private(set) var isArmed: Bool = false
    private var originalText: String = ""
    private var buffer: String = ""
    private var didDelete: Bool = false
    private var didTypeAfterChange: Bool = false

    public init() {}

    public mutating func arm(insertedText: String) {
        let trimmed = insertedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            disarm()
            return
        }
        originalText = trimmed
        buffer = trimmed
        didDelete = false
        didTypeAfterChange = false
        isArmed = true
    }

    public mutating func disarm() {
        isArmed = false
        originalText = ""
        buffer = ""
        didDelete = false
        didTypeAfterChange = false
    }

    /// Processes a keystroke. Returns a `DetectedCorrection` immediately if the user
    /// completed a correction with a word/sentence boundary key (Space, Return, punctuation).
    public mutating func handle(_ event: KeystrokeEvent) -> DetectedCorrection? {
        guard isArmed else { return nil }

        // Disarm on Cmd/Ctrl shortcuts (copy/paste/undo/switch) or navigation keys.
        if event.flags.contains(.maskCommand) || event.flags.contains(.maskControl) {
            disarm()
            return nil
        }

        switch Int(event.keyCode) {
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
             kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_Tab, kVK_Escape:
            disarm()
            return nil

        case kVK_Delete:
            if event.flags.contains(.maskAlternate) {
                deleteLastWord()
            } else if !buffer.isEmpty {
                buffer.removeLast()
            }
            didDelete = true
            return nil

        case kVK_Return:
            let result = finalizeIfCorrected()
            disarm()
            return result

        default:
            break
        }

        guard !event.characters.isEmpty else { return nil }

        // If the user starts typing a brand-new word after Space without deleting anything,
        // they're continuing their sentence rather than fixing the last word.
        if event.characters == " " {
            if didDelete || didTypeAfterChange {
                let result = finalizeIfCorrected()
                disarm()
                return result
            } else {
                disarm()
                return nil
            }
        }

        // Only accept printable characters (skip control characters).
        let printable = event.characters.filter { !$0.isNewline && ($0.asciiValue.map { $0 >= 32 } ?? true) }
        guard !printable.isEmpty else { return nil }

        // If the user typed sentence-ending punctuation after fixing a word, finalize now.
        if printable.count == 1, let ch = printable.first, ".,!?;:".contains(ch), (didDelete || didTypeAfterChange) {
            buffer.append(ch)
            let result = finalizeIfCorrected()
            disarm()
            return result
        }

        buffer.append(contentsOf: printable)
        didTypeAfterChange = true
        return nil
    }

    /// Evaluates the current virtual buffer after a short idle pause.
    public mutating func finalizeOnPause() -> DetectedCorrection? {
        // Only deleting so far means the user is still deciding what to type.
        guard isArmed, didTypeAfterChange else { return nil }
        let result = finalizeIfCorrected()
        if let result, result.looksUnfinished { return nil }
        disarm()
        return result
    }

    private func finalizeIfCorrected() -> DetectedCorrection? {
        guard buffer != originalText else { return nil }
        return CorrectionDetector.detect(inserted: originalText, edited: buffer)
    }

    private mutating func deleteLastWord() {
        while let last = buffer.last, last.isWhitespace {
            buffer.removeLast()
        }
        while let last = buffer.last, !last.isWhitespace {
            buffer.removeLast()
        }
    }
}

/// Manages timing and auto-disarm for `KeyboardCorrectionEngine` after dictation insertion.
@MainActor
public final class KeyboardCorrectionTracker {
    private var engine = KeyboardCorrectionEngine()
    private var pauseTask: Task<Void, Never>?
    private var expireTask: Task<Void, Never>?
    private var expectedPID: pid_t?
    private var onLearned: (@MainActor (DetectedCorrection) -> Void)?

    public var isArmed: Bool { engine.isArmed }

    public init() {}

    public func arm(
        insertedText: String,
        windowSeconds: Int = 30,
        onLearned: @escaping @MainActor (DetectedCorrection) -> Void
    ) {
        cancel()
        engine.arm(insertedText: insertedText)
        guard engine.isArmed else { return }
        self.expectedPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        self.onLearned = onLearned

        let clampedWindow = max(5, windowSeconds)
        expireTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(clampedWindow))
            guard !Task.isCancelled else { return }
            self?.cancel()
        }
    }

    public func cancel() {
        pauseTask?.cancel()
        pauseTask = nil
        expireTask?.cancel()
        expireTask = nil
        expectedPID = nil
        engine.disarm()
        onLearned = nil
    }

    public func handleKeystroke(_ event: KeystrokeEvent) {
        guard engine.isArmed else { return }

        // End early if the user switched to another app.
        if let expectedPID,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedPID {
            cancel()
            return
        }

        pauseTask?.cancel()

        if let detected = engine.handle(event) {
            let callback = onLearned
            cancel()
            callback?(detected)
            return
        }

        guard engine.isArmed else {
            cancel()
            return
        }

        pauseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1800))
            guard let self, !Task.isCancelled else { return }
            if let detected = self.engine.finalizeOnPause() {
                let callback = self.onLearned
                self.cancel()
                callback?(detected)
            }
        }
    }
}
