import Foundation
import OsskilCore

/// Turns raw transcripts into the text to insert, using the settings and context captured when the
/// recording started.
@MainActor
struct TextPipeline {
    let language: String
    let prompt: String?
    let trimSilence: Bool
    let cleanupConfig: CleanupConfig
    let vocabularyTerms: [String]
    let insertionMode: TextInsertionMode
    let keepClipboard: Bool
    let voiceCommandsEnabled: Bool

    private let vocabulary: VocabularyStore
    private let codeIdentifiers: [String]
    private let protectedWords: Set<String>
    private let phoneticMatching: Bool
    private let smartSpacing: Bool
    private let perAppStyle: Bool

    init(settings: SettingsStore, vocabulary: VocabularyStore, context: AppContextSnapshot) {
        let isOwnWindow = context.bundleID == Bundle.main.bundleIdentifier
        let hints = settings.enableContextPrompt && !isOwnWindow ? context.promptHints : []
        let prompt = ([vocabulary.buildWhisperPrompt(basePrompt: settings.prompt)] + hints)
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        let extraTerms = settings.prompt
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        self.vocabulary = vocabulary
        self.language = settings.language
        self.prompt = prompt.isEmpty ? nil : prompt
        self.trimSilence = settings.enableVADTrimming
        self.cleanupConfig = settings.cleanupConfig
        self.vocabularyTerms = vocabulary.entries.map(\.replacement) + extraTerms
        self.codeIdentifiers = settings.enableDevContext && !isOwnWindow ? context.codeIdentifiers : []
        self.protectedWords = Set((vocabularyTerms + hints + codeIdentifiers).map { $0.lowercased() })
        self.phoneticMatching = settings.enablePhoneticMatching
        self.smartSpacing = settings.enableSmartSpacing
        self.perAppStyle = settings.enablePerAppStyle
        self.insertionMode = settings.insertionMode
        self.keepClipboard = settings.keepClipboard
        self.voiceCommandsEnabled = settings.enableVoiceCommands
    }

    /// Applies the user's dictionary, then phonetic matching against it and nearby code identifiers.
    func correct(_ text: String) -> String {
        let replaced = vocabulary.applyReplacements(to: text)
        guard phoneticMatching else { return replaced }
        return PhoneticVocabularyMatcher.apply(
            to: replaced,
            vocabularyTerms: vocabularyTerms,
            contextIdentifiers: codeIdentifiers
        )
    }

    /// Fast cleanup for live previews.
    func cleanLive(_ raw: String) -> String {
        let corrected = correct(raw)
        guard cleanupConfig.backend != .off else { return corrected }
        return RuleBasedCleanup.clean(
            corrected,
            removeFillers: cleanupConfig.removeFillers,
            resolveSelfCorrections: cleanupConfig.resolveSelfCorrections,
            language: language
        )
    }

    /// Full cleanup, including the LLM when one is configured.
    func clean(_ raw: String, style: AppStyleProfile) async -> CleanupOutcome {
        let outcome = await TextCleanupEngine.cleanup(
            correct(raw),
            style: style,
            vocabularyTerms: vocabularyTerms,
            config: cleanupConfig
        )
        return CleanupOutcome(text: correct(outcome.text), usedFallback: outcome.usedFallback)
    }

    /// `atCaret` is false when the text replaces something, so spacing around the caret doesn't apply.
    func format(_ text: String, context: AppContextSnapshot, atCaret: Bool = true) -> String {
        ContextFormatter.format(
            text,
            context: context,
            enableSmartSpacing: smartSpacing && atCaret,
            enablePerAppStyle: perAppStyle,
            protectedWords: protectedWords
        )
    }
}
