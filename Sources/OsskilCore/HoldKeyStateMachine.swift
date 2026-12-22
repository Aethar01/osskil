import Foundation

public enum DictationPhase: Equatable, Sendable {
    case idle
    case recording
    case transcribing
}

public enum DictationAction: Equatable, Sendable {
    case startRecording
    case stopAndTranscribe
    /// Drop the current recording but let earlier dictations finish processing.
    case discardRecording
    /// Drop everything.
    case cancel
}

/// Pure state machine mirroring dictate.lua's hold-to-talk, chord-cancellation,
/// hands-free toggle, and Escape cancellation semantics.
///
/// A new recording may start while earlier ones are still being transcribed, so nothing the user
/// says during slow cleanup is lost.
public struct HoldKeyStateMachine: Sendable {
    public private(set) var isHolding: Bool = false
    private var isRecording = false
    private var pendingTranscriptions = 0
    private var recordingStartedAt: TimeInterval?

    public init() {}

    public var phase: DictationPhase {
        if isRecording { return .recording }
        return pendingTranscriptions > 0 ? .transcribing : .idle
    }

    public mutating func handleHoldModifierChanged(
        isDown: Bool,
        now: TimeInterval,
        minHold: TimeInterval
    ) -> DictationAction? {
        if isDown && !isRecording {
            isHolding = true
            return startRecording(now: now)
        }
        if !isDown && isHolding {
            isHolding = false
            guard isRecording else { return nil }
            let elapsed = recordingStartedAt.map { now - $0 } ?? 0
            return elapsed < minHold ? discardRecording() : stopRecording()
        }
        return nil
    }

    /// Another key or another modifier was pressed while holding the hold-key,
    /// meaning the user is pressing a shortcut chord (e.g. Right Option + J), not dictating.
    public mutating func handleOtherKeyOrModifierPressed() -> DictationAction? {
        guard isHolding else { return nil }
        isHolding = false
        return isRecording ? discardRecording() : nil
    }

    public mutating func handleToggle(now: TimeInterval) -> DictationAction? {
        isHolding = false
        return isRecording ? stopRecording() : startRecording(now: now)
    }

    public mutating func handleCancel() -> DictationAction? {
        guard phase != .idle else { return nil }
        self = HoldKeyStateMachine()
        return .cancel
    }

    /// One pending transcription completed.
    public mutating func markTranscriptionFinished() {
        pendingTranscriptions = max(0, pendingTranscriptions - 1)
    }

    public mutating func markRecordingFailed() {
        isHolding = false
        isRecording = false
        recordingStartedAt = nil
    }

    private mutating func startRecording(now: TimeInterval) -> DictationAction {
        isRecording = true
        recordingStartedAt = now
        return .startRecording
    }

    private mutating func stopRecording() -> DictationAction {
        isRecording = false
        recordingStartedAt = nil
        pendingTranscriptions += 1
        return .stopAndTranscribe
    }

    private mutating func discardRecording() -> DictationAction {
        isRecording = false
        recordingStartedAt = nil
        return pendingTranscriptions > 0 ? .discardRecording : .cancel
    }
}
