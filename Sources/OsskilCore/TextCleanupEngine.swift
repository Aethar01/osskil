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
        case .localLLM: "LLM Endpoint (Local / Cloud API)"
        case .rulesOnly: "Fast Rules Only (Zero Latency)"
        case .off: "Off (Raw Transcript)"
        }
    }
}

public enum LLMProviderPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case ollama
    case lmStudio
    case groq
    case openAI
    case anthropic
    case openRouter
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ollama: "Ollama (Local)"
        case .lmStudio: "LM Studio (Local)"
        case .groq: "Groq"
        case .openAI: "OpenAI"
        case .anthropic: "Anthropic"
        case .openRouter: "OpenRouter"
        case .custom: "Custom Endpoint"
        }
    }

    public var defaultEndpoint: String {
        switch self {
        case .ollama: "http://127.0.0.1:11434/v1/chat/completions"
        case .lmStudio: "http://127.0.0.1:1234/v1/chat/completions"
        case .groq: "https://api.groq.com/openai/v1/chat/completions"
        case .openAI: "https://api.openai.com/v1/chat/completions"
        case .anthropic: "https://api.anthropic.com/v1/messages"
        case .openRouter: "https://openrouter.ai/api/v1/chat/completions"
        case .custom: "http://127.0.0.1:11434/v1/chat/completions"
        }
    }

    public var defaultModel: String {
        switch self {
        case .ollama: "qwen2.5:3b"
        case .lmStudio: "local-model"
        case .groq: "llama-3.3-70b-versatile"
        case .openAI: "gpt-4o-mini"
        case .anthropic: "claude-3-5-haiku-latest"
        case .openRouter: "google/gemini-2.5-flash"
        case .custom: "qwen2.5:3b"
        }
    }

    public var requiresAPIKey: Bool {
        switch self {
        case .ollama, .lmStudio: false
        case .groq, .openAI, .anthropic, .openRouter, .custom: true
        }
    }

    public var apiKeyPlaceholder: String {
        switch self {
        case .ollama, .lmStudio: "API Key (optional)"
        case .groq: "gsk_..."
        case .openAI: "sk-..."
        case .anthropic: "sk-ant-..."
        case .openRouter: "sk-or-..."
        case .custom: "Bearer token (optional)"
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
    public var apiKey: String

    public init(
        backend: CleanupBackend = .appleIntelligence,
        removeFillers: Bool = true,
        resolveSelfCorrections: Bool = true,
        formatLists: Bool = true,
        localEndpoint: String = "http://127.0.0.1:11434/v1/chat/completions",
        localModel: String = "qwen2.5:3b",
        apiKey: String = ""
    ) {
        self.backend = backend
        self.removeFillers = removeFillers
        self.resolveSelfCorrections = resolveSelfCorrections
        self.formatLists = formatLists
        self.localEndpoint = localEndpoint
        self.localModel = localModel
        self.apiKey = apiKey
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
        text = replaceRegex(text, pattern: #"(?i)\s*\bnew bullet(?:\s+point)?\b[.,:]?\s*"#, with: "\n- ")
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

    /// Returns true if an LLM backend is configured or Apple Intelligence is available.
    public static func hasUsableLLM(config: CleanupConfig) -> Bool {
        switch config.backend {
        case .appleIntelligence:
            return isAppleIntelligenceAvailable
        case .localLLM:
            return URL(string: config.localEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)) != nil
                && !config.localModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .rulesOnly, .off:
            return isAppleIntelligenceAvailable
        }
    }

    public enum ConnectionTestError: LocalizedError {
        case invalidEndpoint
        case httpError(Int, String)
        case emptyResponse
        case unavailable(String)

        public var errorDescription: String? {
            switch self {
            case .invalidEndpoint: "Invalid endpoint URL"
            case .httpError(let code, let detail):
                detail.isEmpty ? "HTTP \(code)" : "HTTP \(code): \(detail)"
            case .emptyResponse: "Empty response from model"
            case .unavailable(let reason): reason
            }
        }
    }

    /// Sends a lightweight probe to verify the configured LLM endpoint and measures latency.
    public static func testConnection(config: CleanupConfig) async -> Result<TimeInterval, Error> {
        let start = Date()
        switch config.backend {
        case .appleIntelligence:
            guard isAppleIntelligenceAvailable else {
                return .failure(ConnectionTestError.unavailable(appleIntelligenceStatusDescription))
            }
            if let reply = await runAppleFoundationModel(
                instructions: "Reply with OK.",
                prompt: "Ping"
            ), !reply.isEmpty {
                return .success(Date().timeIntervalSince(start))
            }
            return .failure(ConnectionTestError.emptyResponse)

        case .localLLM:
            do {
                let reply = try await runHTTPChatOrThrow(
                    endpoint: config.localEndpoint,
                    model: config.localModel,
                    apiKey: config.apiKey,
                    instructions: "Reply with OK.",
                    prompt: "Ping"
                )
                guard !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return .failure(ConnectionTestError.emptyResponse)
                }
                return .success(Date().timeIntervalSince(start))
            } catch {
                return .failure(error)
            }

        case .rulesOnly, .off:
            return .success(0)
        }
    }

    internal static func runLLM(
        backend: CleanupBackend,
        instructions: String,
        prompt: String,
        config: CleanupConfig
    ) async -> String? {
        switch backend {
        case .appleIntelligence:
            return await runAppleFoundationModel(instructions: instructions, prompt: prompt)
        case .localLLM:
            return try? await runHTTPChatOrThrow(
                endpoint: config.localEndpoint,
                model: config.localModel,
                apiKey: config.apiKey,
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

    internal static func isAnthropicEndpoint(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return host.contains("anthropic.com") || url.path.lowercased().hasSuffix("/v1/messages")
    }

    private static func runHTTPChatOrThrow(
        endpoint: String,
        model: String,
        apiKey: String,
        instructions: String,
        prompt: String
    ) async throws -> String {
        guard let url = URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ConnectionTestError.invalidEndpoint
        }
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        if isAnthropicEndpoint(url) {
            return try await runAnthropicMessages(
                url: url,
                model: model,
                apiKey: cleanKey,
                instructions: instructions,
                prompt: prompt
            )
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
        if !cleanKey.isEmpty {
            request.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        }

        let payload = ChatRequest(
            model: model,
            temperature: 0.1,
            messages: [
                ChatMessage(role: "system", content: instructions),
                ChatMessage(role: "user", content: prompt),
            ]
        )

        request.httpBody = try JSONEncoder().encode(payload)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ConnectionTestError.emptyResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let snippet = String(data: data.prefix(160), encoding: .utf8) ?? ""
            throw ConnectionTestError.httpError(http.statusCode, snippet)
        }
        let decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
        guard let content = decoded.choices.first?.message.content else {
            throw ConnectionTestError.emptyResponse
        }
        return content
    }

    private static func runAnthropicMessages(
        url: URL,
        model: String,
        apiKey: String,
        instructions: String,
        prompt: String
    ) async throws -> String {
        struct AnthropicMessage: Encodable {
            let role: String
            let content: String
        }
        struct AnthropicRequest: Encodable {
            let model: String
            let max_tokens: Int
            let temperature: Double
            let system: String
            let messages: [AnthropicMessage]
        }
        struct AnthropicResponse: Decodable {
            struct Block: Decodable {
                let type: String
                let text: String?
            }
            let content: [Block]
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        if !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        }

        let payload = AnthropicRequest(
            model: model,
            max_tokens: 1024,
            temperature: 0.1,
            system: instructions,
            messages: [AnthropicMessage(role: "user", content: prompt)]
        )
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ConnectionTestError.emptyResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let snippet = String(data: data.prefix(160), encoding: .utf8) ?? ""
            throw ConnectionTestError.httpError(http.statusCode, snippet)
        }
        let decoded = try JSONDecoder().decode(AnthropicResponse.self, from: data)
        let text = decoded.content
            .filter { $0.type == "text" }
            .compactMap(\.text)
            .joined()
        guard !text.isEmpty else {
            throw ConnectionTestError.emptyResponse
        }
        return text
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
