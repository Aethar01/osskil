import Foundation

/// Lightweight Metaphone-inspired phonetic encoder for matching misheard speech
/// (especially from Parakeet TDT, which does not take an `initial_prompt`) against
/// custom vocabulary entries and developer code identifiers.
public enum PhoneticEncoder {
    public static func encode(_ input: String) -> String {
        let letters = input.lowercased().filter { $0 >= "a" && $0 <= "z" }
        guard !letters.isEmpty else { return "" }

        let chars = Array(letters)
        let n = chars.count
        var out = ""
        out.reserveCapacity(n)

        var i = 0
        // Drop silent leading letters in common English clusters.
        if n >= 2 {
            let pair = String(chars[0...1])
            if pair == "kn" || pair == "gn" || pair == "pn" || pair == "ae" || pair == "wr" || pair == "ps" {
                i = 1
            } else if pair == "wh" {
                out.append("W")
                i = 2
            }
        }

        func isVowel(_ c: Character) -> Bool {
            c == "a" || c == "e" || c == "i" || c == "o" || c == "u"
        }

        while i < n {
            let c = chars[i]
            let prev: Character? = i > 0 ? chars[i - 1] : nil
            let next: Character? = i + 1 < n ? chars[i + 1] : nil
            let next2: Character? = i + 2 < n ? chars[i + 2] : nil

            // Collapse adjacent identical consonants (except 'c' which can be 'cc' -> KS).
            if c != "c", let prev, prev == c {
                i += 1
                continue
            }

            switch c {
            case "a", "e", "i", "o", "u":
                if i == 0 {
                    out.append(Character(c.uppercased()))
                }
            case "b":
                if !(i == n - 1 && prev == "m") {
                    out.append("P")
                }
            case "c":
                if next == "h" {
                    out.append("X")
                    i += 1
                } else if next == "i" && (next2 == "a" || next2 == "o") {
                    out.append("X")
                } else if next == "e" || next == "i" || next == "y" {
                    out.append("S")
                } else if next == "k" {
                    out.append("K")
                    i += 1
                } else {
                    out.append("K")
                }
            case "d":
                if next == "g" && (next2 == "e" || next2 == "i" || next2 == "y") {
                    out.append("J")
                    i += 1
                } else {
                    out.append("T")
                }
            case "f":
                out.append("F")
            case "g":
                if next == "h" {
                    if i + 2 < n && isVowel(chars[i + 2]) {
                        out.append("K")
                    }
                    i += 1
                } else if next == "n" && (i + 2 == n) {
                    // Silent trailing 'gn'
                } else if next == "e" || next == "i" || next == "y" {
                    out.append("J")
                } else {
                    out.append("K")
                }
            case "h":
                if let next, isVowel(next), !(prev.map(isVowel) ?? false) {
                    out.append("H")
                }
            case "j":
                out.append("J")
            case "k":
                if prev != "c" {
                    out.append("K")
                }
            case "l":
                out.append("L")
            case "m":
                out.append("M")
            case "n":
                out.append("N")
            case "p":
                if next == "h" {
                    out.append("F")
                    i += 1
                } else {
                    out.append("P")
                }
            case "q":
                out.append("K")
            case "r":
                out.append("R")
            case "s":
                if next == "h" {
                    out.append("X")
                    i += 1
                } else if next == "i" && (next2 == "o" || next2 == "a") {
                    out.append("X")
                } else {
                    out.append("S")
                }
            case "t":
                if next == "h" {
                    out.append("0")
                    i += 1
                } else if next == "i" && (next2 == "o" || next2 == "a") {
                    out.append("X")
                } else if next == "c" && next2 == "h" {
                    // Silent 't' before 'ch'
                } else {
                    out.append("T")
                }
            case "v":
                out.append("F")
            case "w":
                if let next, isVowel(next) {
                    out.append("W")
                }
            case "x":
                out.append("KS")
            case "y":
                if let next, isVowel(next) {
                    out.append("Y")
                }
            case "z":
                out.append("S")
            default:
                break
            }

            i += 1
        }

        // Collapse adjacent duplicate phonetic symbols.
        var collapsed = ""
        collapsed.reserveCapacity(out.count)
        for ch in out {
            if collapsed.last != ch {
                collapsed.append(ch)
            }
        }
        return collapsed
    }
}

/// Splits camelCase, PascalCase, snake_case, kebab-case, and file names into spoken word parts.
public enum CodeIdentifierSplitter {
    public static func split(_ identifier: String) -> [String] {
        var parts: [String] = []
        var current = ""
        let chars = Array(identifier)

        for i in 0..<chars.count {
            let ch = chars[i]
            if ch == "_" || ch == "-" || ch == "." || ch == "/" || ch == " " {
                if !current.isEmpty {
                    parts.append(current.lowercased())
                    current = ""
                }
                continue
            }

            if ch.isUppercase && !current.isEmpty {
                let prev = chars[i - 1]
                let nextIsLower = (i + 1 < chars.count) && chars[i + 1].isLowercase
                if prev.isLowercase || prev.isNumber || (prev.isUppercase && nextIsLower) {
                    parts.append(current.lowercased())
                    current = String(ch)
                    continue
                }
            }
            if ch.isLetter || ch.isNumber {
                current.append(ch)
            }
        }

        if !current.isEmpty {
            parts.append(current.lowercased())
        }
        return parts.filter { !$0.isEmpty }
    }

    public static func isCompoundCodeIdentifier(_ token: String) -> Bool {
        guard token.count >= 4, token.contains(where: \.isLetter) else { return false }
        if token.contains("_") || token.contains("-") { return true }
        if token.contains(".") && !token.hasPrefix(".") && !token.hasSuffix(".") { return true }
        // camelCase or PascalCase with at least 2 words (e.g. DictationController, liveStream)
        let hasLower = token.contains(where: \.isLowercase)
        let hasInternalUpper = token.dropFirst().contains(where: \.isUppercase)
        return hasLower && hasInternalUpper
    }
}

/// Conservative phonetic + fuzzy post-processor that corrects misheard custom vocabulary
/// and developer code identifiers in transcripts (works for both Parakeet and Whisper).
public enum PhoneticVocabularyMatcher {
    private struct Candidate {
        let canonical: String
        let compact: String
        let phonetic: String
        let components: [String]
        let componentPhonetics: [String]
        let isExplicitVocabulary: Bool
        let isCompoundIdentifier: Bool
    }

    private struct TokenSlice {
        let raw: String
        let leadingPunct: String
        let core: String
        let trailingPunct: String
        let trailingWhitespace: String
    }

    /// High-frequency English words that must never be fuzzily overwritten by single-word candidates.
    static let stopWords: Set<String> = [
        "a", "about", "after", "all", "also", "an", "and", "any", "are", "as", "at",
        "back", "be", "because", "been", "before", "build", "but", "by",
        "call", "can", "change", "check", "class", "clear", "close", "code", "come", "could",
        "data", "day", "delete", "do", "does", "done", "down",
        "edit", "else", "end", "even", "every",
        "file", "find", "first", "fix", "for", "from", "full",
        "get", "give", "go", "good", "great",
        "had", "has", "have", "he", "help", "her", "here", "him", "his", "how",
        "if", "in", "into", "is", "it", "its",
        "just", "keep", "key", "know",
        "last", "let", "like", "line", "list", "live", "load", "local", "log", "long", "look",
        "made", "main", "make", "many", "may", "me", "mode", "model", "more", "most", "move", "much", "my",
        "name", "need", "new", "next", "no", "not", "note", "now",
        "of", "off", "ok", "okay", "on", "one", "only", "open", "or", "other", "our", "out", "over",
        "page", "part", "pass", "path", "play", "point", "post", "pull", "push", "put",
        "read", "ready", "right", "run",
        "said", "same", "save", "say", "see", "send", "set", "she", "ship", "should", "show", "so", "some", "start", "state", "still", "stop", "store", "such", "sure",
        "take", "talk", "tell", "test", "text", "than", "that", "the", "their", "them", "then", "there", "these", "they", "thing", "think", "this", "those", "three", "through", "time", "to", "today", "too", "try", "two", "type",
        "under", "up", "update", "us", "use", "user", "using",
        "value", "very", "view",
        "wait", "want", "was", "way", "we", "well", "were", "what", "when", "where", "which", "while", "who", "why", "will", "with", "word", "work", "would", "write",
        "yeah", "year", "yes", "yet", "you", "your",
    ]

    public static func apply(
        to text: String,
        vocabularyTerms: [String],
        contextIdentifiers: [String] = []
    ) -> String {
        guard !text.isEmpty, (!vocabularyTerms.isEmpty || !contextIdentifiers.isEmpty) else {
            return text
        }

        let candidates = buildCandidates(
            vocabularyTerms: vocabularyTerms,
            contextIdentifiers: contextIdentifiers
        )
        guard !candidates.isEmpty else { return text }

        let tokens = tokenizePreservingWhitespace(text)
        guard !tokens.isEmpty else { return text }

        var output = ""
        output.reserveCapacity(text.count + 16)

        var idx = 0
        while idx < tokens.count {
            var matchedSpan = 0
            var replacementText: String?

            // Try 3-word and 2-word spans first so multi-word names and compound identifiers snap cleanly.
            for span in [3, 2] where idx + span <= tokens.count {
                let slice = tokens[idx..<(idx + span)]
                // Don't cross sentence-ending punctuation inside a multi-word match.
                let hasInternalSentenceBreak = slice.dropLast().contains { tok in
                    tok.trailingPunct.contains(where: { ".!?;:\n".contains($0) }) || tok.trailingWhitespace.contains("\n")
                }
                if hasInternalSentenceBreak { continue }

                let cores = slice.map(\.core)
                guard cores.allSatisfy({ !$0.isEmpty }) else { continue }

                if let match = bestMultiWordMatch(words: cores, candidates: candidates) {
                    matchedSpan = span
                    replacementText = match
                    break
                }
            }

            if matchedSpan > 0, let replacementText {
                let first = tokens[idx]
                let last = tokens[idx + matchedSpan - 1]
                output.append(first.leadingPunct)
                output.append(replacementText)
                output.append(last.trailingPunct)
                output.append(last.trailingWhitespace)
                idx += matchedSpan
                continue
            }

            // Single-word fuzzy/phonetic match.
            let tok = tokens[idx]
            if !tok.core.isEmpty,
               let match = bestSingleWordMatch(word: tok.core, candidates: candidates) {
                output.append(tok.leadingPunct)
                output.append(match)
                output.append(tok.trailingPunct)
                output.append(tok.trailingWhitespace)
            } else {
                output.append(tok.raw)
                output.append(tok.trailingWhitespace)
            }
            idx += 1
        }

        return output
    }

    private static func buildCandidates(
        vocabularyTerms: [String],
        contextIdentifiers: [String]
    ) -> [Candidate] {
        var seen = Set<String>()
        var result: [Candidate] = []

        func appendCandidate(_ raw: String, isExplicitVocabulary: Bool) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, trimmed.count <= 64 else { return }
            let key = trimmed.lowercased()
            guard seen.insert(key).inserted else { return }

            let compact = compactAlphanumeric(trimmed)
            guard compact.count >= 2 else { return }

            let isCompound = CodeIdentifierSplitter.isCompoundCodeIdentifier(trimmed)
            // For context identifiers (not explicit user vocabulary), only consider compound
            // developer identifiers or filename tokens to avoid replacing ordinary words.
            if !isExplicitVocabulary && !isCompound {
                return
            }

            let components = CodeIdentifierSplitter.split(trimmed)
            let componentPhonetics = components.map { PhoneticEncoder.encode($0) }

            result.append(
                Candidate(
                    canonical: trimmed,
                    compact: compact,
                    phonetic: PhoneticEncoder.encode(compact),
                    components: components,
                    componentPhonetics: componentPhonetics,
                    isExplicitVocabulary: isExplicitVocabulary,
                    isCompoundIdentifier: isCompound
                )
            )
        }

        for term in vocabularyTerms {
            appendCandidate(term, isExplicitVocabulary: true)
        }
        for ident in contextIdentifiers {
            appendCandidate(ident, isExplicitVocabulary: false)
        }
        return result
    }

    private static func bestMultiWordMatch(words: [String], candidates: [Candidate]) -> String? {
        let lowerWords = words.map { compactAlphanumeric($0) }
        guard lowerWords.allSatisfy({ !$0.isEmpty }) else { return nil }

        let joinedCompact = lowerWords.joined()
        guard joinedCompact.count >= 4 else { return nil }
        let joinedPhonetic = PhoneticEncoder.encode(joinedCompact)
        let wordPhonetics = lowerWords.map { PhoneticEncoder.encode($0) }

        var bestScore = 0.0
        var bestCanonical: String?

        for candidate in candidates {
            // Skip exact-case no-op matches (e.g. "Wispr Flow" already spelled "Wispr Flow").
            if words.joined(separator: " ") == candidate.canonical {
                return nil
            }

            // 1. Direct component-by-component match (e.g. "dictation controller" -> DictationController,
            //    "live stream stabilizer" -> LiveStreamStabilizer, "whisper flow" -> Wispr Flow).
            //    Also allow matching file stem without extension (e.g. "dictation controller" -> DictationController.swift).
            let targetComponents: [String]
            let targetPhonetics: [String]
            if candidate.components.count == words.count {
                targetComponents = candidate.components
                targetPhonetics = candidate.componentPhonetics
            } else if candidate.canonical.contains("."),
                      candidate.components.count == words.count + 1 {
                targetComponents = Array(candidate.components.dropLast())
                targetPhonetics = Array(candidate.componentPhonetics.dropLast())
            } else {
                targetComponents = []
                targetPhonetics = []
            }

            if targetComponents.count == words.count {
                var allMatched = true
                var scoreSum = 0.0
                for i in 0..<words.count {
                    let sim = CorrectionDetector.similarity(lowerWords[i], targetComponents[i])
                    let phoneticMatch = !wordPhonetics[i].isEmpty && wordPhonetics[i] == targetPhonetics[i]
                    if sim >= 0.80 || (phoneticMatch && sim >= 0.65) {
                        scoreSum += phoneticMatch ? max(sim, 0.92) : sim
                    } else {
                        allMatched = false
                        break
                    }
                }
                if allMatched {
                    let avg = scoreSum / Double(words.count)
                    // Require at least one non-trivial component so two short stopwords don't collide.
                    let hasSubstantial = targetComponents.contains { $0.count >= 4 } || candidate.isExplicitVocabulary
                    if hasSubstantial && avg > bestScore {
                        bestScore = avg
                        bestCanonical = candidate.canonical
                    }
                    continue
                }
            }

            // 2. Joined compact match (e.g. "os skill" -> Osskil, "swift u i" -> SwiftUI, "hyper land" -> Hyprland).
            // Only apply joined-span matching to explicit vocabulary or compound identifiers with >= 6 chars.
            guard candidate.isExplicitVocabulary || candidate.compact.count >= 6 else { continue }
            let lengthDiff = abs(joinedCompact.count - candidate.compact.count)
            guard lengthDiff <= 3 else { continue }

            let sim = CorrectionDetector.similarity(joinedCompact, candidate.compact)
            let phoneticMatch = !joinedPhonetic.isEmpty && joinedPhonetic == candidate.phonetic

            // Ensure neither edge word is an unrelated hanger-on (e.g. swallowing "and" into
            // "dictation controller and" -> DictationController): dropping either edge word must
            // actually worsen the match rather than improve it.
            let dropFirstSim = CorrectionDetector.similarity(lowerWords.dropFirst().joined(), candidate.compact)
            let dropLastSim = CorrectionDetector.similarity(lowerWords.dropLast().joined(), candidate.compact)
            guard sim > dropFirstSim + 0.04, sim > dropLastSim + 0.04 else { continue }

            let thresholdMet = (sim >= 0.84) || (phoneticMatch && sim >= 0.72)
            if thresholdMet {
                let score = phoneticMatch ? max(sim, 0.90) : sim
                if score > bestScore {
                    bestScore = score
                    bestCanonical = candidate.canonical
                }
            }
        }

        return bestCanonical
    }

    private static func bestSingleWordMatch(word: String, candidates: [Candidate]) -> String? {
        let compact = compactAlphanumeric(word)
        guard compact.count >= 3 else { return nil }

        let isStop = stopWords.contains(compact)
        let phonetic = PhoneticEncoder.encode(compact)

        var bestScore = 0.0
        var bestCanonical: String?

        for candidate in candidates {
            // Single-word matcher only targets single-word vocabulary or single-token identifiers.
            guard !candidate.canonical.contains(" ") else { continue }

            // Exact case-insensitive match -> preserve canonical casing for explicit vocabulary
            // or non-stopword compound identifiers (e.g. "osskil" -> "Osskil", "swiftui" -> "SwiftUI").
            if compact == candidate.compact {
                if word == candidate.canonical {
                    return nil
                }
                if candidate.isExplicitVocabulary || (!isStop && !CommonWords.isCommon(word)) {
                    return candidate.canonical
                }
                continue
            }

            // Never fuzzily replace common English stop-words.
            if isStop { continue }

            // Require at least 4 characters for fuzzy single-word replacement to avoid short-word collisions.
            guard compact.count >= 4, candidate.compact.count >= 4 else { continue }
            guard abs(compact.count - candidate.compact.count) <= 2 else { continue }

            let sim = CorrectionDetector.similarity(compact, candidate.compact)
            let phoneticMatch = !phonetic.isEmpty && phonetic == candidate.phonetic

            let accepted: Bool
            if candidate.isExplicitVocabulary {
                accepted = (sim >= 0.80) || (phoneticMatch && sim >= 0.64)
            } else {
                // Stricter threshold for automatically discovered code identifiers.
                accepted = (sim >= 0.86) || (phoneticMatch && sim >= 0.74)
            }

            if accepted {
                let score = (phoneticMatch ? max(sim, 0.88) : sim) + (candidate.isExplicitVocabulary ? 0.05 : 0.0)
                if score > bestScore {
                    bestScore = score
                    bestCanonical = candidate.canonical
                }
            }
        }

        // Sounding alike isn't enough to overwrite a real word ("cloud" is not "Claude").
        if bestCanonical != nil && CommonWords.isCommon(word) { return nil }
        return bestCanonical
    }

    private static func compactAlphanumeric(_ s: String) -> String {
        String(s.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private static func tokenizePreservingWhitespace(_ text: String) -> [TokenSlice] {
        var result: [TokenSlice] = []
        let chars = Array(text)
        let n = chars.count
        var i = 0

        while i < n {
            // Capture any leading whitespace before the first token as an empty-core slice.
            if chars[i].isWhitespace {
                let wsStart = i
                while i < n && chars[i].isWhitespace { i += 1 }
                let ws = String(chars[wsStart..<i])
                if !result.isEmpty {
                    let last = result.removeLast()
                    result.append(
                        TokenSlice(
                            raw: last.raw,
                            leadingPunct: last.leadingPunct,
                            core: last.core,
                            trailingPunct: last.trailingPunct,
                            trailingWhitespace: last.trailingWhitespace + ws
                        )
                    )
                } else {
                    result.append(TokenSlice(raw: "", leadingPunct: "", core: "", trailingPunct: "", trailingWhitespace: ws))
                }
                continue
            }

            let wordStart = i
            while i < n && !chars[i].isWhitespace { i += 1 }
            let raw = String(chars[wordStart..<i])

            let wsStart = i
            while i < n && chars[i].isWhitespace { i += 1 }
            let trailingWS = String(chars[wsStart..<i])

            let (lead, core, trail) = splitEdgePunctuation(raw)
            result.append(
                TokenSlice(
                    raw: raw,
                    leadingPunct: lead,
                    core: core,
                    trailingPunct: trail,
                    trailingWhitespace: trailingWS
                )
            )
        }

        return result
    }

    private static func splitEdgePunctuation(_ token: String) -> (String, String, String) {
        let chars = Array(token)
        var start = 0
        var end = chars.count

        while start < end && !(chars[start].isLetter || chars[start].isNumber) {
            start += 1
        }
        while end > start && !(chars[end - 1].isLetter || chars[end - 1].isNumber) {
            end -= 1
        }

        let lead = start > 0 ? String(chars[0..<start]) : ""
        let core = start < end ? String(chars[start..<end]) : ""
        let trail = end < chars.count ? String(chars[end..<chars.count]) : ""
        return (lead, core, trail)
    }
}
