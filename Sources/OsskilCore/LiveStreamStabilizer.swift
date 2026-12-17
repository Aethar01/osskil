import Foundation

/// Stabilizes real-time streaming hypotheses to reduce trailing-word flicker
/// and supports sliding-window audio commits for long-form hands-free dictation.
public struct LiveStreamStabilizer: Sendable {
    private var previousWords: [String] = []
    private var committedPrefixWords: [String] = []
    public private(set) var committedText: String = ""
    public private(set) var committedSampleOffset: Int = 0

    public init() {}

    public mutating func reset() {
        previousWords = []
        committedPrefixWords = []
        committedText = ""
        committedSampleOffset = 0
    }

    /// Given the latest hypothesis for the active audio window (`samples[committedSampleOffset...]`),
    /// returns the stabilized full live string (`committedText` + stable window text).
    /// Words that agreed across two consecutive ticks are shown immediately; a brand-new trailing
    /// partial word waits one tick (or finalization) unless the utterance is still very short.
    public mutating func update(windowHypothesis: String) -> String {
        let words = windowHypothesis
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)

        guard !words.isEmpty else {
            previousWords = []
            return committedText
        }

        // Longest word prefix shared between the previous tick and this tick.
        var agreed = 0
        let minCount = min(previousWords.count, words.count)
        while agreed < minCount && previousWords[agreed] == words[agreed] {
            agreed += 1
        }

        // Advance committed prefix within the current window monotonically when words agree.
        if agreed > committedPrefixWords.count {
            committedPrefixWords = Array(words.prefix(agreed))
        }

        previousWords = words

        // Emit all agreed words plus up to `words.count - 1` (holding back only the newest
        // single trailing word while the user may still be mid-syllable).
        let emitCount: Int
        if words.count <= 2 {
            emitCount = words.count
        } else {
            emitCount = max(agreed, words.count - 1)
        }

        let windowDisplay = words.prefix(emitCount).joined(separator: " ")
        return joinCommitted(windowDisplay)
    }

    /// Checks whether the active audio window has grown long (>14s) and ends/contains a clean
    /// silence boundary we can commit past so multi-minute dictations stay sub-100ms per tick.
    public mutating func commitWindowIfLong(
        totalSamples: [Float],
        currentWindowText: String,
        sampleRate: Int = 16_000,
        windowLimitSeconds: Double = 14.0
    ) {
        let windowLen = totalSamples.count - committedSampleOffset
        let limitSamples = Int(windowLimitSeconds * Double(sampleRate))
        guard windowLen >= limitSamples else { return }

        let trimmed = currentWindowText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Look for a quiet pause (~260ms) in the last 3 seconds of the window to slice cleanly.
        let tailSearchSamples = min(windowLen, sampleRate * 3)
        let searchStart = totalSamples.count - tailSearchSamples
        guard let pauseOffset = Self.findLatestQuietBoundary(
            in: totalSamples,
            from: searchStart,
            to: totalSamples.count,
            sampleRate: sampleRate
        ) else {
            return
        }

        // Only advance if the pause is near the end (within the last 0.8s) so `currentWindowText`
        // matches the audio up to `pauseOffset`.
        guard totalSamples.count - pauseOffset <= Int(0.85 * Double(sampleRate)) else { return }

        committedText = joinCommitted(trimmed)
        committedSampleOffset = pauseOffset
        previousWords = []
        committedPrefixWords = []
    }

    public func combineWithFinalTail(_ finalTail: String) -> String {
        joinCommitted(finalTail.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func joinCommitted(_ tail: String) -> String {
        if committedText.isEmpty { return tail }
        if tail.isEmpty { return committedText }
        return committedText + " " + tail
    }

    private static func findLatestQuietBoundary(
        in samples: [Float],
        from start: Int,
        to end: Int,
        sampleRate: Int
    ) -> Int? {
        let frameSize = max(1, sampleRate / 50) // 20ms frames
        let requiredQuietFrames = 13            // 260ms quiet
        guard end - start >= frameSize * requiredQuietFrames else { return nil }

        var quietRun = 0
        var idx = end - frameSize
        while idx >= start {
            var sumSq: Float = 0
            for i in idx..<(idx + frameSize) {
                let s = samples[i]
                sumSq += s * s
            }
            let rms = sqrt(sumSq / Float(frameSize))
            if rms < 0.0045 {
                quietRun += 1
                if quietRun >= requiredQuietFrames {
                    return idx + (requiredQuietFrames * frameSize) / 2
                }
            } else {
                quietRun = 0
            }
            idx -= frameSize
        }
        return nil
    }
}
