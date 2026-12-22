import AppKit
import Foundation
import os

/// Answers "is this an ordinary dictionary word?" using the system spell checker, so features that
/// rewrite text (auto-learn, phonetic matching, casing) never overwrite real words.
public enum CommonWords {
    private static let cache = OSAllocatedUnfairLock(initialState: [String: Bool]())

    /// English plus whichever of the user's preferred languages the system can spell check.
    private static let languages: [String] = {
        let available = NSSpellChecker.shared.availableLanguages
        var result = ["en"]
        for preferred in Locale.preferredLanguages {
            let base = String(preferred.prefix(while: { $0 != "-" && $0 != "_" }))
            if base != "en", !result.contains(base), available.contains(base) {
                result.append(base)
            }
        }
        return result
    }()

    /// True if `word` is a dictionary word exactly as written ("Tuesday" yes, "tuesday" no).
    public static func isSpelledCorrectly(_ word: String) -> Bool {
        let key = word.replacingOccurrences(of: "’", with: "'")
        guard !key.isEmpty else { return false }
        if let hit = cache.withLock({ $0[key] }) { return hit }

        let known = languages.contains { language in
            NSSpellChecker.shared.checkSpelling(
                of: key,
                startingAt: 0,
                language: language,
                wrap: false,
                inSpellDocumentWithTag: 0,
                wordCount: nil
            ).location == NSNotFound
        }
        cache.withLock { cache in
            if cache.count > 5_000 { cache.removeAll() }
            cache[key] = known
        }
        return known
    }

    /// True if every word in `phrase` is an ordinary lowercase dictionary word (not a proper noun).
    public static func isCommon(_ phrase: String) -> Bool {
        let words = phrase.lowercased().split(whereSeparator: \.isWhitespace)
        return !words.isEmpty && words.allSatisfy { isSpelledCorrectly(String($0)) }
    }
}
