import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum CleanupBackend: String, CaseIterable, Identifiable, Codable, Sendable {
    case appleIntelligence
    case localLLM
    case rulesOnly
    case off

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleIntelligence: "Apple On-Device LLM"
        case .localLLM: "Local LLM (Ollama / OpenAI API)"
        case .rulesOnly: "Fast Rules Only (Zero Latency)"
        case .off: "Off (Raw Transcript)"
        }
    }
}

public struct CleanupConfig: Sendable {
    public var backend: CleanupBackend
    public var removeFillers: Bool
    public var resolveSelfCorrections: Bool
    public var formatLists: Bool
    public var localEndpoint: String
    public var localModel: String

    public init(
        backend: CleanupBackend = .appleIntelligence,
        removeFillers: Bool = true,
        resolveSelfCorrections: Bool = true,
        formatLists: Bool = true,
        localEndpoint: String = "http://127.0.0.1:11434/v1/chat/completions",
        localModel: String = "qwen2.5:3b"
    ) {
        self.backend = backend
        self.removeFillers = removeFillers
        self.resolveSelfCorrections = resolveSelfCorrections
        self.formatLists = formatLists
        self.localEndpoint = localEndpoint
        self.localModel = localModel
    }
}

/// Fast deterministic rule-based cleanup (zero latency, works offline everywhere).
public enum RuleBasedCleanup {
    public static func clean(
        _ raw: String,
        removeFillers: Bool = true,
        resolveSelfCorrections: Bool = true
    ) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // Spoken formatting commands.
        text = replaceRegex(text, pattern: #"(?i)\s*\bnew paragraph\b[.,]?\s*"#, with: "\n\n")
        text = replaceRegex(text, pattern: #"(?i)\s*\bnew line\b[.,]?\s*"#, with: "\n")

        if removeFillers {
            // Standalone hesitation fillers: "um", "uh", "erm", "uhh", "umm", "hmm".
            text = replaceRegex(text, pattern: #"(?i)(^|[\s,(])(u+m+|u+h+|e+r+m*|h+m+)[,.]?(?=\s|$|[.,!?])"#, with: "$1")
            // Mid-sentence ", you know," or leading "You know, "
            text = replaceRegex(text, pattern: #"(?i),\s*you know,\s*"#, with: ", ")
            text = replaceRegex(text, pattern: #"(?i)^you know,\s*"#, with: "")
            // Repeated stuttered words ("the the", "I I", "to to").
            text = replaceRegex(text, pattern: #"(?i)\b(\w+)\s+\1\b"#, with: "$1")
        }

        if resolveSelfCorrections {
            // Simple clause-level self-corrections:
            // "meet Tuesday, actually make that Wednesday" -> "meet Wednesday"
            // "send it to Bob, no wait, Alice" -> "send it to Alice"
            text = replaceRegex(
                text,
                pattern: #"(?i)\b\w+[,\s—–-]+(?:actually\s+make\s+that|no\s+wait[,\s]+|sorry[,\s]+i\s+mean[,\s]+|i\s+mean[,\s]+)"#,
                with: ""
            )
        }

        // Clean up double spaces and orphaned punctuation created by removals.
        text = replaceRegex(text, pattern: #"[ \t]{2,}"#, with: " ")
        text = replaceRegex(text, pattern: #"\s+([.,!?;:])"#, with: "$1")
        text = replaceRegex(text, pattern: #"^[,;:\s]+"#, with: "")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // Ensure first character is capitalized if original started capitalized.
        if let origFirst = raw.trimmingCharacters(in: .whitespacesAndNewlines).first,
           origFirst.isUppercase,
           let newFirst = text.first,
           newFirst.isLowercase {
            text = newFirst.uppercased() + text.dropFirst()
        }

        return text
    }

    private static func replaceRegex(_ input: String, pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return input
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: template)
    }
}

/// Coordinates on-device LLM cleanup (Apple FoundationModels or local OpenAI/Ollama API)
/// and Select + Speak Rewrite Mode.
public enum TextCleanupEngine {
    public static var isAppleIntelligenceAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return SystemLanguageModel.default.availability == .available
        }
        #endif
        return false
    }

    public static var appleIntelligenceStatusDescription: String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return "Available (On-Device)"
            case .unavailable(let reason):
                return "Unavailable (\(reason))"
            @unknown default:
                return "Unavailable"
            }
        }
        #endif
        return "Requires macOS 26+"
    }

    /// Cleans a dictated transcript using the configured backend.
    public static func cleanup(
        _ rawText: String,
        style: AppStyleProfile,
        vocabularyTerms: [String],
        config: CleanupConfig
    ) async -> String {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if config.backend == .off { return trimmed }

        let ruleCleaned = RuleBasedCleanup.clean(
            trimmed,
            removeFillers: config.removeFillers,
            resolveSelfCorrections: config.resolveSelfCorrections
        )
        guard !ruleCleaned.isEmpty else { return "" }

        if config.backend == .rulesOnly {
            return ruleCleaned
        }

        // Skip LLM latency for tiny 1–2 word utterances with no self-correction/list cues.
        let wordCount = ruleCleaned.split(whereSeparator: \.isWhitespace).count
        if wordCount <= 2 && !config.resolveSelfCorrections {
            return ruleCleaned
        }

        let relevantVocab = filterRelevantTerms(vocabularyTerms, for: ruleCleaned)
        let instructions = buildCleanupInstructions(
            style: style,
            vocabularyTerms: relevantVocab,
            config: config
        )

        if let llmOutput = await runLLM(
            backend: config.backend,
            instructions: instructions,
            prompt: ruleCleaned,
            config: config
        ), let sanitized = sanitizeCleanupOutput(llmOutput, original: ruleCleaned) {
            return sanitized
        }

        return ruleCleaned
    }

    /// Select + Speak Rewrite Mode: transforms `selectedText` according to the spoken `instruction`.
    public static func rewrite(
        selectedText: String,
        instruction: String,
        style: AppStyleProfile,
        config: CleanupConfig
    ) async -> String? {
        let cleanInstruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selectedText.isEmpty, !cleanInstruction.isEmpty else { return nil }

        // Prefer Apple Intelligence or Local LLM; if backend is rulesOnly/off, try Apple Intelligence if available.
        let effectiveBackend: CleanupBackend
        switch config.backend {
        case .appleIntelligence, .localLLM:
            effectiveBackend = config.backend
        case .rulesOnly, .off:
            effectiveBackend = isAppleIntelligenceAvailable ? .appleIntelligence : .localLLM
        }

        let systemPrompt = """
        You are a silent in-place text editor. Apply the user's editing instruction to the provided text.
        Style context: \(style.displayName).
        Rules:
        - Output ONLY the rewritten text.
        - Never add explanations, greetings, quotes, or markdown fences unless requested.
        - Preserve code identifiers, URLs, and technical terms accurately.
        """

        let userPrompt = """
        Instruction: \(cleanInstruction)

        Text to edit:
        \(selectedText)
        """

        guard let output = await runLLM(
            backend: effectiveBackend,
            instructions: systemPrompt,
            prompt: userPrompt,
            config: config
        ) else {
            return nil
        }

        return stripChatterWrappers(output)
    }

    private static func buildCleanupInstructions(
        style: AppStyleProfile,
        vocabularyTerms: [String],
        config: CleanupConfig
    ) -> String {
        var rules: [String] = [
            "Clean up dictated speech into ready-to-paste text.",
            "Output ONLY the cleaned text with zero commentary, quotes, or preamble.",
            "NEVER add words, names, surnames, or facts that were not spoken in the input.",
            "NEVER drop, summarize, or omit words from the end of the sentence unless they are explicit filler words or part of a self-correction.",
            "Preserve the speaker's exact meaning, wording, and technical terminology.",
        ]

        if config.removeFillers {
            rules.append("Remove filler words (um, uh, like, you know) and false starts.")
        }
        if config.resolveSelfCorrections {
            rules.append("Resolve self-corrections (e.g. 'Tuesday, actually Wednesday' -> 'Wednesday').")
        }
        if config.formatLists {
            rules.append("If the speaker clearly enumerates items ('first... second... third...'), format as a clean bulleted or numbered list.")
        }

        switch style {
        case .code:
            rules.append("Context is a code editor or terminal: preserve code identifiers, camelCase, snake_case, flags, and file paths.")
        case .chat:
            rules.append("Context is casual chat: keep phrasing natural and concise; omit trailing period on single short sentences.")
        case .prose:
            rules.append("Fix punctuation and capitalization cleanly.")
        }

        if !vocabularyTerms.isEmpty {
            let terms = vocabularyTerms.prefix(30).joined(separator: ", ")
            rules.append("Preferred spellings: \(terms).")
        }

        return rules.joined(separator: "\n")
    }

    private static func runLLM(
        backend: CleanupBackend,
        instructions: String,
        prompt: String,
        config: CleanupConfig
    ) async -> String? {
        switch backend {
        case .appleIntelligence:
            return await runAppleFoundationModel(instructions: instructions, prompt: prompt)
        case .localLLM:
            return await runLocalOpenAICompatible(
                endpoint: config.localEndpoint,
                model: config.localModel,
                instructions: instructions,
                prompt: prompt
            )
        case .rulesOnly, .off:
            return nil
        }
    }

    private static func runAppleFoundationModel(
        instructions: String,
        prompt: String
    ) async -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            guard SystemLanguageModel.default.availability == .available else { return nil }
            do {
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(to: prompt)
                return response.content
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }

    private static func runLocalOpenAICompatible(
        endpoint: String,
        model: String,
        instructions: String,
        prompt: String
    ) async -> String? {
        guard let url = URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }

        struct ChatMessage: Encodable {
            let role: String
            let content: String
        }
        struct ChatRequest: Encodable {
            let model: String
            let temperature: Double
            let messages: [ChatMessage]
        }
        struct ChatResponse: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable {
                    let content: String?
                }
                let message: Message
            }
            let choices: [Choice]
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload = ChatRequest(
            model: model,
            temperature: 0.1,
            messages: [
                ChatMessage(role: "system", content: instructions),
                ChatMessage(role: "user", content: prompt),
            ]
        )

        do {
            request.httpBody = try JSONEncoder().encode(payload)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            let decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
            return decoded.choices.first?.message.content
        } catch {
            return nil
        }
    }

    /// Only passes vocabulary terms to the LLM when a phonetically/orthographically similar
    /// word already appears in the transcript so small LLMs never hallucinate unrelated terms.
    internal static func filterRelevantTerms(_ terms: [String], for transcript: String) -> [String] {
        guard !terms.isEmpty else { return [] }
        let words = transcript
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
        guard !words.isEmpty else { return [] }

        var matched: [String] = []
        var seen = Set<String>()
        for term in terms {
            let compact = String(term.lowercased().filter { $0.isLetter || $0.isNumber })
            guard compact.count >= 3, seen.insert(compact).inserted else { continue }
            let isNear = words.contains { word in
                CorrectionDetector.similarity(word, compact) >= 0.55
            }
            if isNear {
                matched.append(term)
            }
        }
        return matched
    }

    internal static func sanitizeCleanupOutput(_ raw: String, original: String) -> String? {
        let stripped = stripChatterWrappers(raw)
        guard !stripped.isEmpty else { return nil }
        let lower = stripped.lowercased()
        if lower.hasPrefix("i'm sorry") || lower.hasPrefix("i cannot") || lower.hasPrefix("as an ai") {
            return nil
        }

        // Cleanup should trim/polish, not invent extra words that were never spoken.
        let origWords = original.split(whereSeparator: \.isWhitespace).filter { $0.contains(where: \.isLetter) }
        let newWords = stripped.split(whereSeparator: \.isWhitespace).filter { $0.contains(where: \.isLetter) }
        if newWords.count > origWords.count {
            return nil
        }

        // Guard against small LLMs silently truncating or summarizing the end of a sentence
        // when there were no explicit self-correction or filler cues in the input.
        let origLower = original.lowercased()
        let hasCorrectionOrFillerCue = [
            "actually", "wait", "i mean", "sorry", "scratch", "rather", "instead",
            " um", " uh", "um,", "uh,", "you know", "like,",
        ].contains { origLower.contains($0) }

        if !hasCorrectionOrFillerCue && origWords.count >= 4 {
            let dropped = origWords.count - newWords.count
            if dropped >= 2 || Double(newWords.count) < Double(origWords.count) * 0.8 {
                return nil
            }
        }

        if original.count > 20 && Double(stripped.count) > Double(original.count) * 1.4 + 24 {
            return nil
        }
        return stripped
    }

    private static func stripChatterWrappers(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip accidental surrounding quotes if the LLM wrapped the whole reply.
        if s.count >= 2, s.hasPrefix("\""), s.hasSuffix("\"") {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }
}
