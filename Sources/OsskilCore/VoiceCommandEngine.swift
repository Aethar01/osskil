import Foundation

/// High-level user intents recognized from natural spoken voice commands
/// (both offline heuristic intent parsing and optional LLM intent routing).
public enum VoiceCommandIntent: Equatable, Sendable {
    case undoLast
    case replaceLast(newText: String)
    case rewriteLast(instruction: String)
    case deleteLastWord
    case deleteLastSentence
    case selectLast
    case selectLastSentence
    case insertBullet(text: String?)
    case insertNewParagraph
}

/// Resolves natural-language voice commands by intent rather than brittle exact phrases.
/// Commands edit or delete text the user already has, so an utterance that could plausibly be
/// ordinary dictation is typed rather than executed.
/// Uses a zero-latency offline intent parser first, and optionally consults the configured LLM
/// for ambiguous short utterances right after a dictation.
public enum VoiceCommandEngine {
    private static let leadingFillers: [String] = [
        "um ", "uh ", "erm ", "hmm ", "oops ", "whoops ", "wait ", "wait a second ",
        "actually ", "nah ", "no ", "sorry ", "hey ", "hey osskil ", "osskil ",
        "please ", "can you ", "could you ", "just ", "go ahead and ", "never mind ", "nevermind ",
    ]

    private static let undoVerbs: [String] = [
        "scratch", "undo", "revert", "discard", "forget", "scrap", "erase",
        "delete", "remove", "clear", "drop", "cancel", "kill", "nix",
    ]

    private static let deicticLastTargets: [String] = [
        "last dictation", "the last dictation", "my last dictation",
        "last message", "the last message", "my last message",
        "last line", "the last line",
        "last part", "the last part",
        "last bit", "the last bit",
        "last thing", "the last thing",
        "what i just said", "what i just wrote", "what i just typed", "what i just dictated",
        "everything i just said", "everything i just wrote",
    ]

    /// Verbs that count as undo when followed by a bare "that". "Remove that" or "cancel that" are
    /// just as likely to be something the user is dictating to someone else.
    private static let undoThatVerbs: Set<String> = [
        "scratch", "undo", "scrap", "erase", "delete", "forget",
    ]

    /// Quick check used during live streaming so likely voice commands don't flicker into the cursor.
    public static func looksLikeCommandPrefix(_ raw: String, hasRecentDictation: Bool) -> Bool {
        let normalized = normalizeForIntent(raw)
        guard !normalized.isEmpty else { return false }
        if parseOffline(raw, hasRecentDictation: hasRecentDictation) != nil {
            return true
        }
        let stripped = stripLeadingFillers(normalized)
        let suppressPrefixes = [
            "scratch that", "undo", "delete the last", "delete last", "remove the last", "remove last",
            "select the last", "select last", "highlight the last", "highlight last",
            "new bullet", "add a bullet", "add bullet", "bullet point",
            "new paragraph", "start a new paragraph",
        ]
        if suppressPrefixes.contains(where: { stripped.hasPrefix($0) }) {
            return true
        }
        if hasRecentDictation {
            let contextualPrefixes = [
                "replace that", "change that", "swap that", "rewrite that", "rephrase that", "reword that",
                "make that", "make what i just", "turn that", "translate that", "shorten that",
                "get rid of that", "take that back", "forget that", "scrap that",
            ]
            if contextualPrefixes.contains(where: { stripped.hasPrefix($0) }) {
                return true
            }
        }
        return false
    }

    /// Resolves a spoken transcript into a `VoiceCommandIntent`, returning `nil` for normal dictation.
    public static func resolve(
        transcript: String,
        lastDictation: String?,
        cleanupConfig: CleanupConfig
    ) async -> VoiceCommandIntent? {
        let hasRecent = !(lastDictation?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

        if let offline = parseOffline(transcript, hasRecentDictation: hasRecent) {
            return offline
        }

        // Only invoke LLM intent classification when we have a recent dictation, a usable LLM,
        // and the utterance is short and contains a deictic/editing cue (zero overhead for normal speech).
        guard hasRecent,
              let lastDictation,
              TextCleanupEngine.hasUsableLLM(config: cleanupConfig),
              shouldAskLLMForIntent(transcript) else {
            return nil
        }

        return await classifyWithLLM(
            transcript: transcript,
            lastDictation: lastDictation,
            config: cleanupConfig
        )
    }

    /// Zero-latency offline intent parser supporting natural variations in phrasing.
    public static func parseOffline(
        _ rawTranscript: String,
        hasRecentDictation: Bool = true
    ) -> VoiceCommandIntent? {
        let trimmedOriginal = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOriginal.isEmpty else { return nil }

        let normalized = normalizeForIntent(trimmedOriginal)
        guard !normalized.isEmpty else { return nil }

        // Keep explicit classic undo phrases always recognized even without tracked session state.
        if BuiltInVoiceCommand.detect(in: trimmedOriginal) == .scratchThat {
            return .undoLast
        }

        let stripped = stripLeadingFillers(normalized)
        let wordCount = stripped.split(separator: " ").count
        guard wordCount <= 22 else { return nil }

        // 1. New paragraph / bullet formatting commands.
        if stripped == "new paragraph" || stripped == "start a new paragraph"
            || stripped == "start new paragraph" || stripped == "next paragraph" {
            return .insertNewParagraph
        }

        if let bulletPayload = extractBulletIntent(original: trimmedOriginal, normalized: stripped) {
            return .insertBullet(text: bulletPayload.isEmpty ? nil : bulletPayload)
        }

        // 2. Delete last word / sentence.
        if matchesRegex(stripped, pattern: #"^(?:delete|remove|erase|clear|cut|drop|get rid of)\s+(?:the\s+)?(?:last|previous)\s+word$"#) {
            return .deleteLastWord
        }
        if matchesRegex(stripped, pattern: #"^(?:delete|remove|erase|clear|cut|drop|get rid of)\s+(?:the\s+|that\s+)?(?:last|previous)\s+sentence$"#) {
            return .deleteLastSentence
        }

        // 3. Select last sentence / last dictation.
        if matchesRegex(stripped, pattern: #"^(?:select|highlight)\s+(?:the\s+|that\s+)?(?:last|previous)\s+sentence$"#) {
            return .selectLastSentence
        }
        if hasRecentDictation && matchesRegex(
            stripped,
            pattern: #"^(?:select|highlight)\s+(?:that|what i just (?:said|wrote|typed|dictated)|(?:the\s+|my\s+)?last\s+(?:dictation|message|line|thing|bit))$"#
        ) {
            return .selectLast
        }

        // 4. Undo / scratch intent by natural phrasing.
        if stripped == "undo" {
            return .undoLast
        }
        if hasRecentDictation {
            if ["take that back", "get rid of that", "get rid of what i just said", "get rid of what i just wrote"]
                .contains(stripped) {
                return .undoLast
            }
            for verb in undoVerbs where stripped.hasPrefix(verb + " ") {
                let rest = String(stripped.dropFirst(verb.count + 1))
                if deicticLastTargets.contains(rest) || (rest == "that" && undoThatVerbs.contains(verb)) {
                    return .undoLast
                }
            }
        }

        // Remaining intents operate specifically on the just-dictated text.
        guard hasRecentDictation else { return nil }

        // 5. Replace last dictation intent:
        //    "replace that with ...", "change what I just said to ...", "no I meant say ..."
        if let replacement = extractReplacementPayload(from: trimmedOriginal) {
            return .replaceLast(newText: replacement)
        }

        // 6. Rewrite last dictation intent (without needing manual text selection):
        //    "make that more formal", "turn what I just said into bullet points",
        //    "shorten that", "translate that to Spanish", "rephrase that more casually"
        if let instruction = extractRewriteInstruction(from: trimmedOriginal) {
            return .rewriteLast(instruction: instruction)
        }

        return nil
    }

    private static func normalizeForIntent(_ text: String) -> String {
        let cleaned = text.lowercased().map { ch -> Character in
            if ch.isLetter || ch.isNumber || ch == "'" {
                return ch
            }
            return " "
        }
        return String(cleaned)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func stripLeadingFillers(_ normalized: String) -> String {
        var s = normalized
        var changed = true
        while changed {
            changed = false
            for filler in leadingFillers {
                if s.hasPrefix(filler), s.count > filler.count {
                    s = String(s.dropFirst(filler.count))
                    changed = true
                    break
                }
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractBulletIntent(original: String, normalized: String) -> String? {
        let prefixes = [
            "new bullet point ", "new bullet ", "add a bullet point ", "add bullet point ",
            "add a bullet ", "add bullet ", "bullet point ", "next bullet ",
        ]
        let exactOnly: Set<String> = [
            "new bullet", "new bullet point", "add a bullet", "add bullet", "add a bullet point", "next bullet",
        ]
        if exactOnly.contains(normalized) {
            return ""
        }
        for prefix in prefixes {
            if normalized.hasPrefix(prefix) {
                // Extract the payload preserving original casing from `original`.
                let pattern = #"(?i)^(?:(?:um|uh|wait|actually|please|just|and)\s+)*"#
                    + NSRegularExpression.escapedPattern(for: prefix.trimmingCharacters(in: .whitespaces))
                    + #"(?:\s*(?:saying|for|that says|:|-)\s*|\s+)(.+)$"#
                if let captured = firstCaptureGroup(in: original, pattern: pattern) {
                    return captured.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return String(normalized.dropFirst(prefix.count))
            }
        }
        return nil
    }

    /// Phrases that can only mean the previous dictation, unlike a bare "that" or "it".
    private static let explicitTarget =
        #"(?:what i just (?:said|wrote|typed|dictated)|(?:the\s+|my\s+)?last\s+(?:dictation|message|line|sentence|thing))"#
    private static let politeLead = #"(?i)^(?:(?:um|uh|wait|actually|no|sorry|oops|please|can you|could you|just)[,\s]+)*"#
    private static let correctiveLead = #"(?i)^(?:(?:um|uh)[,\s]+)*(?:(?:wait|actually|no|sorry|oops)[,\s]+)+"#

    private static func extractReplacementPayload(from original: String) -> String? {
        let patterns: [String] = [
            politeLead + #"(?:replace|change|swap|switch)\s+"# + explicitTarget + #"\s+(?:with|to|for)\s+(.+)$"#,
            politeLead + #"(?:replace|swap)\s+that\s+with\s+(.+)$"#,
            // "Change that to Tuesday" is often dictated to someone else, so require "no, ..." or similar.
            correctiveLead + #"(?:change|switch)\s+that\s+to\s+(.+)$"#,
            correctiveLead + #"(?:i meant to say|make that say)\s+(.+)$"#,
        ]
        for pattern in patterns {
            if let captured = firstCaptureGroup(in: original, pattern: pattern) {
                let cleaned = captured.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    return cleaned
                }
            }
        }
        return nil
    }

    /// Words that show the request is about the writing itself, not about whatever "that" refers to.
    private static let writingWord =
        #"(?:(?:in)?formal(?:ly)?|casual(?:ly)?|concise(?:ly)?|short(?:er)?|longer|brief(?:er)?|friendl(?:y|ier)|polite(?:ly|r)?|professional(?:ly)?|warmer|bullets?|bulleted|numbered|list|e-?mail|tweet|paragraphs?|sentences?|grammar|spelling|tone|punctuation|phrasing|wording|typos?|casing|capitali[sz]ation|uppercase|lowercase|title case)"#

    private static func extractRewriteInstruction(from original: String) -> String? {
        let verbs = #"(?:rewrite|rephrase|reword|translate|shorten|tighten|expand|polish|clean up|fix|summarize|simplify)"#
        // Only small connecting words may sit between "that" and the writing word, so
        // "make that button shorter" is dictation while "make that a bit shorter" is a command.
        let connectors = #"(?:(?:a|an|the|bit|little|lot|more|less|much|even|slightly|sound|be|into|to|in|as|so|for|with|its|clean|nice|proper|and)\s+)*"#
        let patterns: [String] = [
            politeLead + #"(make\s+"# + explicitTarget + #"\s+.+)$"#,
            politeLead + #"((?:turn|convert|format)\s+"# + explicitTarget + #"\s+(?:into|to|as)\s+.+)$"#,
            politeLead + "(" + verbs + #"\s+"# + explicitTarget + #"(?:\s+.*|[.!?]*))$"#,
            politeLead + #"((?:make|turn|convert|format|"# + verbs + #")\s+(?:that|it)\s+"# + connectors + writingWord + #"(?:\s+"# + writingWord + #")*\b(?:\s+points?)?(?:\s+(?:and|please)\b.*)?[.!?]?)$"#,
            politeLead + #"(translate\s+(?:that|it)\s+(?:to|into|in)\s+[\p{L} ]+[.!?]?)$"#,
            politeLead + #"((?:rewrite|rephrase|reword|shorten|polish)\s+that[.!?]?)$"#,
        ]
        for pattern in patterns {
            if let captured = firstCaptureGroup(in: original, pattern: pattern) {
                return captured.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    private static func shouldAskLLMForIntent(_ transcript: String) -> Bool {
        let lower = BuiltInVoiceCommand.normalizeTrigger(transcript)
        let words = lower.split(separator: " ")
        guard words.count >= 2, words.count <= 16 else { return false }

        let deicticCues = ["that", "what i just", "last sentence", "last word", "last line", "last dictation", "last thing", "sound ", "tone", "bullet"]
        let actionCues = [
            "actually", "wait", "never mind", "nevermind", "oops", "undo", "scratch", "scrap",
            "delete", "remove", "replace", "change", "rewrite", "rephrase", "reword", "shorten",
            "translate", "formal", "casual", "friendlier", "polite", "concise", "shorter", "longer",
            "bullet", "list", "select", "highlight", "meant", "instead",
        ]

        let hasDeictic = deicticCues.contains { lower.contains($0) }
        let hasAction = actionCues.contains { lower.contains($0) }
        return hasDeictic && hasAction
    }

    private static func classifyWithLLM(
        transcript: String,
        lastDictation: String,
        config: CleanupConfig
    ) async -> VoiceCommandIntent? {
        let effectiveBackend: CleanupBackend
        switch config.backend {
        case .appleIntelligence, .localLLM:
            effectiveBackend = config.backend
        case .rulesOnly, .off:
            guard TextCleanupEngine.isAppleIntelligenceAvailable else { return nil }
            effectiveBackend = .appleIntelligence
        }

        let systemPrompt = """
        You classify whether a short spoken utterance right after a dictation is a VOICE EDITING COMMAND or NORMAL DICTATION.
        Respond with ONLY compact JSON: {"intent":"...","payload":"..."}
        Valid intents:
        - "dictate": normal text the user wants typed (DEFAULT whenever unsure!)
        - "undo_last": user wants to undo/erase/cancel the last dictation
        - "replace_last": user wants to replace the last dictation with new text (put replacement text in payload)
        - "rewrite_last": user wants to rewrite/restyle/translate/format the last dictation (put editing instruction in payload)
        - "delete_last_word": user wants to delete the last word
        - "delete_last_sentence": user wants to delete the last sentence
        - "select_last": user wants to select/highlight the last dictation
        - "select_last_sentence": user wants to select/highlight the last sentence
        - "insert_bullet": user wants to insert a bullet point (optional bullet text in payload)
        Be conservative: only choose a command when the user is clearly commanding the dictation tool rather than continuing their message.
        """

        let userPrompt = """
        Last dictated text:
        \(lastDictation.prefix(400))

        New spoken utterance:
        \(transcript)
        """

        guard let reply = try? await TextCleanupEngine.runLLM(
            backend: effectiveBackend,
            instructions: systemPrompt,
            prompt: userPrompt,
            timeout: 5,
            config: config
        ) else {
            return nil
        }

        return parseLLMIntentJSON(reply)
    }

    internal static func parseLLMIntentJSON(_ raw: String) -> VoiceCommandIntent? {
        guard let start = raw.firstIndex(of: "{"),
              let end = raw.lastIndex(of: "}"),
              start <= end else {
            return nil
        }
        let jsonSlice = String(raw[start...end])
        guard let data = jsonSlice.data(using: .utf8) else { return nil }

        struct IntentReply: Decodable {
            let intent: String
            let payload: String?
        }

        guard let decoded = try? JSONDecoder().decode(IntentReply.self, from: data) else {
            return nil
        }

        let payload = decoded.payload?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch decoded.intent.lowercased() {
        case "undo_last":
            return .undoLast
        case "replace_last":
            return payload.isEmpty ? nil : .replaceLast(newText: payload)
        case "rewrite_last":
            return payload.isEmpty ? nil : .rewriteLast(instruction: payload)
        case "delete_last_word":
            return .deleteLastWord
        case "delete_last_sentence":
            return .deleteLastSentence
        case "select_last":
            return .selectLast
        case "select_last_sentence":
            return .selectLastSentence
        case "insert_bullet":
            return .insertBullet(text: payload.isEmpty ? nil : payload)
        default:
            return nil
        }
    }

    private static func matchesRegex(_ text: String, pattern: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return false
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    private static func firstCaptureGroup(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let swiftRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }
}
