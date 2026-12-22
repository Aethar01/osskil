import Foundation

/// Cleans whisper.cpp transcription output by stripping non-speech markers
/// like `[BLANK_AUDIO]` and `(wind blowing)` and normalizing whitespace.
public enum TranscriptCleaner {
    public static func clean(_ raw: String) -> String {
        // Only complete pairs: a stray "(" must not swallow the rest of the transcript.
        let text = raw.replacingOccurrences(
            of: #"\[[^\[\]]*\]|\([^()]*\)"#,
            with: "",
            options: .regularExpression
        )
        let collapsed = text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
