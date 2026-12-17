import Foundation

public enum DictationPhase: Equatable, Sendable {
    case idle
    case recording
    case transcribing
}

public enum DictationAction: Equatable, Sendable {
    case startRecording
    case stopAndTranscribe
    case cancel
}

/// Pure state machine mirroring dictate.lua's hold-to-talk, chord-cancellation,
/// hands-free toggle, and Escape cancellation semantics.
public struct HoldKeyStateMachine: Sendable {
    public private(set) var phase: DictationPhase = .idle
    public private(set) var isHolding: Bool = false
    private var recordingStartedAt: TimeInterval?

    public init() {}

    public mutating func handleHoldModifierChanged(
        isDown: Bool,
        now: TimeInterval,
        minHold: TimeInterval
    ) -> DictationAction? {
        if isDown && phase == .idle {
            isHolding = true
            phase = .recording
            recordingStartedAt = now
            return .startRecording
        }
        if !isDown && isHolding {
            isHolding = false
            return finishRecording(now: now, minHold: minHold)
        }
        return nil
    }

    /// Another key or another modifier was pressed while holding the hold-key,
    /// meaning the user is pressing a shortcut chord (e.g. Right Option + J), not dictating.
    public mutating func handleOtherKeyOrModifierPressed() -> DictationAction? {
        guard isHolding else { return nil }
        isHolding = false
        phase = .idle
        recordingStartedAt = nil
        return .cancel
    }

    public mutating func handleToggle(now: TimeInterval) -> DictationAction? {
        switch phase {
        case .idle:
            isHolding = false
            phase = .recording
            recordingStartedAt = now
            return .startRecording
        case .recording:
            isHolding = false
            phase = .transcribing
            recordingStartedAt = nil
            return .stopAndTranscribe
        case .transcribing:
            return nil
        }
    }

    public mutating func handleCancel() -> DictationAction? {
        guard phase != .idle else { return nil }
        isHolding = false
        phase = .idle
        recordingStartedAt = nil
        return .cancel
    }

    public mutating func markTranscriptionFinished() {
        isHolding = false
        phase = .idle
        recordingStartedAt = nil
    }

    public mutating func markRecordingFailed() {
        isHolding = false
        phase = .idle
        recordingStartedAt = nil
    }

    private mutating func finishRecording(now: TimeInterval, minHold: TimeInterval) -> DictationAction? {
        guard phase == .recording else { return nil }
        let elapsed = recordingStartedAt.map { now - $0 } ?? 0
        recordingStartedAt = nil
        if elapsed < minHold {
            phase = .idle
            return .cancel
        }
        phase = .transcribing
        return .stopAndTranscribe
    }
}
