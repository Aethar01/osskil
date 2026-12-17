import Foundation

/// Cleans whisper.cpp transcription output by stripping non-speech markers
/// like `[BLANK_AUDIO]` and `(wind blowing)` and normalizing whitespace.
public enum TranscriptCleaner {
    public static func clean(_ raw: String) -> String {
        var text = stripBalanced(raw, open: "[", close: "]")
        text = stripBalanced(text, open: "(", close: ")")
        let collapsed = text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripBalanced(_ input: String, open: Character, close: Character) -> String {
        var result = String()
        result.reserveCapacity(input.count)
        var depth = 0
        for ch in input {
            if ch == open {
                depth += 1
            } else if ch == close && depth > 0 {
                depth -= 1
            } else if depth == 0 {
                result.append(ch)
            }
        }
        return result
    }
}
