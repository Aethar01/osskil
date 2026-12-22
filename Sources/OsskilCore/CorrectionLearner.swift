import AppKit
import ApplicationServices
import Foundation

public struct DetectedCorrection: Equatable, Sendable {
    public let spoken: String
    public let replacement: String

    public init(spoken: String, replacement: String) {
        self.spoken = spoken
        self.replacement = replacement
    }

    /// Whether `spoken` can be rewritten to `replacement` everywhere from now on. When `spoken` is a
    /// normal word ("cloud" -> "Claude"), only the new term should be remembered.
    public var isSafeAsRule: Bool {
        spoken.contains(" ")
            || CorrectionDetector.compactAlphanumeric(spoken) == CorrectionDetector.compactAlphanumeric(replacement)
            || !CommonWords.isCommon(spoken)
    }

    /// True if the edit only removes characters from the end, as when the user paused mid-correction.
    public var looksUnfinished: Bool {
        replacement.count < spoken.count && spoken.lowercased().hasPrefix(replacement.lowercased())
    }
}

/// Pure word-level diff & similarity detector that identifies when a user edits
/// a misheard word or capitalization right after dictation.
public enum CorrectionDetector {
    private static let ignoredWords: Set<String> = [
        "a", "an", "the", "and", "or", "but", "in", "on", "at", "to", "for",
        "of", "is", "are", "was", "were", "be", "it", "this", "that", "i", "we", "you",
    ]

    /// Extracts the edited region corresponding to `inserted` inside `afterField`
    /// using surrounding context anchors captured immediately after insertion.
    public static func extractEditedSlice(
        postInsertField: String,
        inserted: String,
        afterField: String
    ) -> String? {
        guard let range = postInsertField.range(of: inserted, options: .backwards) else {
            return nil
        }

        let prefixStart = postInsertField.index(
            range.lowerBound,
            offsetBy: -min(24, postInsertField.distance(from: postInsertField.startIndex, to: range.lowerBound))
        )
        let suffixEnd = postInsertField.index(
            range.upperBound,
            offsetBy: min(24, postInsertField.distance(from: range.upperBound, to: postInsertField.endIndex))
        )

        let prefixAnchor = String(postInsertField[prefixStart..<range.lowerBound])
        let suffixAnchor = String(postInsertField[range.upperBound..<suffixEnd])

        let startIdx: String.Index
        if prefixAnchor.isEmpty {
            startIdx = afterField.startIndex
        } else if let foundPrefix = afterField.range(of: prefixAnchor, options: .backwards) {
            startIdx = foundPrefix.upperBound
        } else {
            return nil
        }

        let endIdx: String.Index
        if suffixAnchor.isEmpty {
            endIdx = afterField.endIndex
        } else if let foundSuffix = afterField.range(of: suffixAnchor, range: startIdx..<afterField.endIndex) {
            endIdx = foundSuffix.lowerBound
        } else {
            return nil
        }

        guard startIdx <= endIdx else { return nil }
        return String(afterField[startIdx..<endIdx])
    }

    /// Detects a single focused spelling/capitalization correction between the
    /// inserted transcript and the user's edited version of it.
    public static func detect(inserted: String, edited: String) -> DetectedCorrection? {
        guard inserted != edited else { return nil }

        let origTokens = tokenize(inserted)
        let newTokens = tokenize(edited)
        guard !origTokens.isEmpty, !newTokens.isEmpty else { return nil }

        // Strip matching prefix tokens.
        var lead = 0
        while lead < origTokens.count && lead < newTokens.count && origTokens[lead] == newTokens[lead] {
            lead += 1
        }

        // Strip matching suffix tokens.
        var origTail = origTokens.count
        var newTail = newTokens.count
        while origTail > lead && newTail > lead && origTokens[origTail - 1] == newTokens[newTail - 1] {
            origTail -= 1
            newTail -= 1
        }

        let oldSlice = Array(origTokens[lead..<origTail])
        let newSlice = Array(newTokens[lead..<newTail])

        // Must be a concise 1–3 word replacement (not a deletion or newly appended sentence).
        guard !oldSlice.isEmpty, !newSlice.isEmpty,
              oldSlice.count <= 3, newSlice.count <= 3 else {
            return nil
        }

        let spoken = stripEdgePunctuation(oldSlice.joined(separator: " "))
        let replacement = stripEdgePunctuation(newSlice.joined(separator: " "))

        guard !spoken.isEmpty, !replacement.isEmpty,
              spoken != replacement,
              spoken.count <= 40, replacement.count <= 40 else {
            return nil
        }

        // Reject trivial function-word rewrites unless it's a pure casing fix.
        let spokenCompact = compactAlphanumeric(spoken)
        let replacementCompact = compactAlphanumeric(replacement)
        guard !spokenCompact.isEmpty, !replacementCompact.isEmpty else { return nil }

        if spokenCompact != replacementCompact {
            if oldSlice.count == 1 && newSlice.count == 1 {
                if ignoredWords.contains(spokenCompact) && ignoredWords.contains(replacementCompact) {
                    return nil
                }
                // Ignore simple plural/tense/adverb edits on plain lowercase words (e.g. file -> files, work -> worked).
                if spoken == spoken.lowercased() && replacement == replacement.lowercased()
                    && isSimpleInflection(spokenCompact, replacementCompact) {
                    return nil
                }
            }
            // "15" -> "16" is a change of mind, never a spelling fix.
            if (spokenCompact + replacementCompact).contains(where: \.isNumber) { return nil }
            guard similarity(spokenCompact, replacementCompact) >= 0.45,
                  isSpellingFix(spoken: spoken, replacement: replacement) else {
                return nil
            }
        } else {
            // Pure capitalization / punctuation / spacing change (e.g. "osskil" -> "Osskil", "swift ui" -> "SwiftUI").
            // Ignore plain sentence-start capitalization of common words.
            let isFirstWord = (lead == 0)
            if isFirstWord && spoken.lowercased() == replacement.lowercased()
                && replacement == spoken.capitalized && !spoken.contains(" ") {
                return nil
            }
            if CommonWords.isCommon(spoken) {
                // "can not" -> "cannot", "apple" -> "Apple": one edit says nothing about the next use.
                let capitals = replacement.filter(\.isUppercase).count
                let isDistinctive = capitals >= 2 && !PhoneticVocabularyMatcher.stopWords.contains(spokenCompact)
                guard isDistinctive || (capitals >= 1 && spoken.contains(" ") && !replacement.contains(" ")) else {
                    return nil
                }
            }
        }

        return DetectedCorrection(spoken: spoken, replacement: replacement)
    }

    /// Separates fixing a misheard term ("oskil" -> "Osskil") from choosing a different word
    /// ("Tuesday" -> "Thursday", "can" -> "can't"), which must never become a rule.
    private static func isSpellingFix(spoken: String, replacement: String) -> Bool {
        let isKnown = replacement.split(separator: " ").allSatisfy { CommonWords.isSpelledCorrectly(String($0)) }
        guard isKnown else {
            // An unknown lowercase word replacing a real one is more likely a typo than a term.
            let looksLikeTypo = replacement == replacement.lowercased()
                && !spoken.contains(" ") && CommonWords.isCommon(spoken)
            return !looksLikeTypo
        }

        // Both are real words, so only accept names that sound the same ("Elliot" -> "Elliott").
        let from = compactAlphanumeric(spoken)
        let to = compactAlphanumeric(replacement)
        let stopWords = PhoneticVocabularyMatcher.stopWords
        guard replacement.first?.isUppercase == true,
              !stopWords.contains(from), !stopWords.contains(to),
              PhoneticEncoder.encode(from) == PhoneticEncoder.encode(to) else {
            return false
        }
        if spoken.first?.isUppercase == true {
            return similarity(from, to) >= 0.8 && !CommonWords.isCommon(replacement)
        }
        return similarity(from, to) >= 0.6
    }

    private static func isSimpleInflection(_ a: String, _ b: String) -> Bool {
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        guard short.count >= 2 else { return false }

        let suffixes = ["s", "es", "ed", "d", "ing", "ly", "er", "est"]
        for suffix in suffixes {
            if long == short + suffix {
                return true
            }
            // Doubled final consonant: run -> running, stop -> stopped
            if let last = short.last, long == short + String(last) + suffix {
                return true
            }
            // Silent 'e' drop: make -> making, move -> moved
            if short.hasSuffix("e"), long == String(short.dropLast()) + suffix {
                return true
            }
            // 'y' -> 'ies' / 'ied' / 'ier': try -> tried, copy -> copies
            if short.hasSuffix("y"), (suffix == "es" || suffix == "ed" || suffix == "er"),
               long == String(short.dropLast()) + "i" + suffix {
                return true
            }
        }
        return false
    }

    private static func tokenize(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    private static func stripEdgePunctuation(_ s: String) -> String {
        let trimSet = CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)
        return s.trimmingCharacters(in: trimSet)
    }

    static func compactAlphanumeric(_ s: String) -> String {
        String(s.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Normalized Levenshtein similarity in `[0, 1]`.
    static func similarity(_ a: String, _ b: String) -> Double {
        let lhs = Array(a)
        let rhs = Array(b)
        let maxLen = max(lhs.count, rhs.count)
        guard maxLen > 0 else { return 1.0 }
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }

        var prev = Array(0...rhs.count)
        var curr = [Int](repeating: 0, count: rhs.count + 1)

        for i in 1...lhs.count {
            curr[0] = i
            for j in 1...rhs.count {
                let cost = lhs[i - 1] == rhs[j - 1] ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )
            }
            swap(&prev, &curr)
        }

        return 1.0 - Double(prev[rhs.count]) / Double(maxLen)
    }
}

/// Watches the focused Accessibility text field briefly after a dictation is inserted
/// and learns spelling corrections automatically once the user finishes editing.
@MainActor
public final class CorrectionLearner {
    private var watchTask: Task<Void, Never>?

    public init() {}

    public func cancel() {
        watchTask?.cancel()
        watchTask = nil
    }

    public func observePostInsertion(
        insertedText: String,
        windowSeconds: Int = 30,
        onLearned: @escaping @MainActor (DetectedCorrection) -> Void
    ) {
        cancel()
        guard !insertedText.isEmpty, Permissions.isAccessibilityTrusted else { return }

        let initialPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let pollMs = 600
        let maxIterations = max(1, (max(5, windowSeconds) * 1000) / pollMs)

        watchTask = Task { @MainActor in
            // Wait briefly for paste / typing to settle into the target field.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }

            guard let element = FocusedTextField.focusedElement(),
                  let postInsertField = FocusedTextField.textValue(of: element),
                  postInsertField.utf16.count < 50_000,
                  postInsertField.contains(insertedText) else {
                return
            }

            var lastObserved = postInsertField
            var stableCycles = 0
            var hasSeenChange = false

            // Poll up to `windowSeconds`; exit early on app switch, or commit after 1.8s idle settle.
            for _ in 0..<maxIterations {
                try? await Task.sleep(for: .milliseconds(pollMs))
                guard !Task.isCancelled else { return }

                let switchedApp = initialPID != nil
                    && NSWorkspace.shared.frontmostApplication?.processIdentifier != initialPID

                if switchedApp {
                    // If the user already edited the field right before switching apps, commit it now.
                    if hasSeenChange,
                       let editedSlice = CorrectionDetector.extractEditedSlice(
                           postInsertField: postInsertField,
                           inserted: insertedText,
                           afterField: lastObserved
                       ),
                       let correction = CorrectionDetector.detect(
                           inserted: insertedText,
                           edited: editedSlice
                       ) {
                        onLearned(correction)
                    }
                    return
                }

                guard let current = FocusedTextField.textValue(of: element) else {
                    return
                }

                if current != lastObserved {
                    lastObserved = current
                    hasSeenChange = (current != postInsertField)
                    stableCycles = 0
                } else if hasSeenChange {
                    stableCycles += 1
                    if stableCycles >= 3 { // ~1.8s settle pause
                        let correction = CorrectionDetector.extractEditedSlice(
                            postInsertField: postInsertField,
                            inserted: insertedText,
                            afterField: current
                        ).flatMap { CorrectionDetector.detect(inserted: insertedText, edited: $0) }
                        // Paused partway through retyping a word: keep watching.
                        if let correction, correction.looksUnfinished { continue }
                        if let correction { onLearned(correction) }
                        return
                    }
                }
            }
        }
    }
}
