import Foundation
import NaturalLanguage

/// Fast deterministic cleanup (zero latency, works offline everywhere).
///
/// Runs on every dictation, so each rule must be safe on ordinary sentences: when it is unclear
/// whether words are filler or content, they are kept.
public enum RuleBasedCleanup {
    public static func clean(
        _ raw: String,
        removeFillers: Bool = true,
        resolveSelfCorrections: Bool = true,
        language: String = "en"
    ) -> String {
        let original = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return "" }

        var text = applySpokenBreaks(original)

        // "um", "er" and friends are real words in other languages (pt "um carro", de "er ist").
        if (removeFillers || resolveSelfCorrections) && isEnglish(original, language: language) {
            if removeFillers {
                text = stripHesitations(text)
                text = replace(text, #"(?i),\s*you know,\s*"#, ", ")
                text = replace(text, #"(?i)^you know,\s*"#, "")
                // Only function words that are never legitimately doubled ("that that", "had had" and
                // "555 555" are all valid).
                text = replace(
                    text,
                    #"(?i)\b(the|a|an|i|i'm|we|they|he|she|my|our|their|to|of|for|with|from|and|but|or|if|because)(?:[ \t]+\1\b)+"#,
                    "$1"
                )
            }
            if resolveSelfCorrections {
                text = applySelfCorrections(text)
            }
        }

        // Tidy spaces and punctuation orphaned by the removals above.
        text = replace(text, #"[ \t]{2,}"#, " ")
        text = replace(text, #"[ \t]+([.,!?;:]+)(?=\s|$)"#, "$1")
        text = replace(text, #",+([.!?])"#, "$1")
        text = replace(text, #"^[,;:\s]+"#, "")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if original.first?.isUppercase == true, let first = text.first, first.isLowercase {
            text = first.uppercased() + text.dropFirst()
        }
        return text
    }

    // MARK: - Language

    static func isEnglish(_ text: String, language: String) -> Bool {
        guard language.isEmpty || language == "auto" || language.hasPrefix("en") else { return false }

        // Parakeet detects the language itself and ignores the setting, so also look at the text.
        // Hesitations are dropped first because "um" alone makes English look Portuguese.
        let sample = replace(text, #"(?i)\b(?:um+|uh+|er+m*|hm+)\b[,.]?"#, " ")
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let top = recognizer.languageHypotheses(withMaximum: 1).first else { return true }
        return top.key == .english || top.value < 0.8
    }

    // MARK: - Spoken line breaks

    private static func applySpokenBreaks(_ input: String) -> String {
        // "a new line of products" is prose; "first line new line second line" is a command.
        let notAfter = #"(?<!\b(?:a|an|the|this|that|each|every|another|one|per|our|your|my|their|its|his|her|any|some|no|brand|whole|entire)\s{1,3})"#
        let notBefore = #"(?!\s+(?:of|items?|characters?|breaks?|managers?)\b)"#
        func rule(_ phrase: String) -> String {
            #"(?i)\s*"# + notAfter + #"\b"# + phrase + #"\b"# + notBefore + #"[.,:]?\s*"#
        }
        var text = replace(input, rule("new paragraph"), "\n\n")
        text = replace(text, rule(#"new bullet(?:\s+point)?"#), "\n- ")
        return replace(text, rule("new line"), "\n")
    }

    // MARK: - Hesitations

    private static let hesitation = try! NSRegularExpression(
        pattern: #"(?i)(^|[\s,(])(u+m+|u+h+m*|e+r+m*|h+m+)([,.]?)(?=\s|$|[.,!?])"#
    )

    private static func stripHesitations(_ input: String) -> String {
        rewriteMatches(of: hesitation, in: input) { match, source in
            let word = source.substring(with: match.range(at: 2))
            // Acronyms such as the ER or UM.
            if word.count >= 2 && word == word.uppercased() { return nil }

            let lead = source.substring(with: match.range(at: 1))
            guard source.substring(with: match.range(at: 3)) == "." else { return lead }
            // Keep the period unless the hesitation was a sentence of its own ("Good. Um. Then").
            let before = source.substring(to: match.range(at: 2).location)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let wasWholeSentence = before.last.map { ".!?".contains($0) } ?? true
            return wasWholeSentence ? lead : lead + "."
        }
    }

    // MARK: - Self-corrections

    private enum WordKind { case digits, numberWord, date, name, other }

    private static let numberWords: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen",
        "nineteen", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety",
        "hundred", "thousand", "million",
    ]

    private static let dateWords: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "march", "april", "may", "june", "july", "august",
        "september", "october", "november", "december", "today", "tomorrow", "yesterday", "tonight",
    ]

    private static func kind(of word: String) -> WordKind {
        let lower = word.lowercased()
        if word.contains(where: \.isNumber) { return .digits }
        if numberWords.contains(lower) { return .numberWord }
        if dateWords.contains(lower) { return .date }
        if word.first?.isUppercase == true && lower != "i" && !lower.hasPrefix("i'") { return .name }
        return .other
    }

    /// The cue must follow a pause, so "I can actually make that work" and "what I mean" are left alone.
    private static let correction = try! NSRegularExpression(
        pattern: #"(?i)([\p{L}\p{N}']+)\s*[,–—-]+\s*(actually,?\s+make\s+that|no,?\s+wait,|sorry,?\s+i\s+mean,?|i\s+mean,?)\s+([\p{L}\p{N}']+)"#
    )

    /// Swaps one word for the like-for-like word that corrects it ("Tuesday, actually make that
    /// Wednesday" -> "Wednesday"). Anything less clear-cut is left for the LLM.
    private static func applySelfCorrections(_ input: String) -> String {
        rewriteMatches(of: correction, in: input) { match, source in
            let wrong = source.substring(with: match.range(at: 1))
            let cue = source.substring(with: match.range(at: 2)).lowercased()
            let right = source.substring(with: match.range(at: 3))
            let wrongKind = kind(of: wrong)
            guard wrongKind == kind(of: right) else { return nil }

            let before = source.substring(to: match.range(at: 1).location)
                .split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
            let after = source.substring(from: match.range.location + match.range.length)

            switch wrongKind {
            case .digits, .numberWord:
                // "five thirty, actually make that six": unclear how much is being replaced.
                let previous = kind(of: before)
                if previous == .digits || previous == .numberWord { return nil }
            case .date, .name:
                break
            case .other:
                let endsClause = after.first.map { ".,!?;\n".contains($0) } ?? true
                guard cue.hasSuffix("that"), endsClause else { return nil }
            }
            return right
        }
    }

    // MARK: - Regex helpers

    private static func replace(_ input: String, _ pattern: String, _ template: String) -> String {
        input.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
    }

    /// Replaces each match with the closure's result, or keeps it when the closure returns nil.
    private static func rewriteMatches(
        of regex: NSRegularExpression,
        in input: String,
        _ transform: (NSTextCheckingResult, NSString) -> String?
    ) -> String {
        let source = input as NSString
        let result = NSMutableString(string: input)
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: source.length))
        for match in matches.reversed() {
            if let replacement = transform(match, source) {
                result.replaceCharacters(in: match.range, with: replacement)
            }
        }
        return result as String
    }
}
