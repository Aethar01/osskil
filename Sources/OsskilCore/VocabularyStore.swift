import Foundation

public struct VocabularyEntry: Identifiable, Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable {
        case manual
        case learned
    }

    public var id: UUID
    /// Optional misheard/spoken phrase to replace (e.g. "os skill").
    /// When `nil` or empty, the entry biases Whisper via `initial_prompt` only.
    public var spoken: String?
    /// Canonical spelling (e.g. "Osskil", "Wispr Flow", "SwiftUI").
    public var replacement: String
    public var source: Source
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        spoken: String? = nil,
        replacement: String,
        source: Source = .manual,
        createdAt: Date = Date()
    ) {
        let trimmedSpoken = spoken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = id
        self.spoken = (trimmedSpoken?.isEmpty == false) ? trimmedSpoken : nil
        self.replacement = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        self.source = source
        self.createdAt = createdAt
    }

    public var isReplacementRule: Bool {
        spoken != nil
    }
}

/// Manages user vocabulary terms and spoken → canonical spelling replacements.
/// Persists locally as JSON in `~/Library/Application Support/Osskil/dictionary.json`.
@MainActor
public final class VocabularyStore: ObservableObject {
    @Published public private(set) var entries: [VocabularyEntry] = []

    private let fileURL: URL

    public static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Osskil/dictionary.json")
    }

    public init(fileURL: URL = VocabularyStore.defaultFileURL) {
        self.fileURL = fileURL
        load()
    }

    @discardableResult
    public func add(
        spoken: String? = nil,
        replacement: String,
        source: VocabularyEntry.Source = .manual
    ) -> VocabularyEntry? {
        let cleanReplacement = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanReplacement.isEmpty else { return nil }
        let cleanSpoken = spoken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedSpoken = (cleanSpoken?.isEmpty == false) ? cleanSpoken : nil

        // Deduplicate / update existing rule for the same spoken phrase or pure word.
        if let spokenKey = normalizedSpoken?.lowercased() {
            if let idx = entries.firstIndex(where: { $0.spoken?.lowercased() == spokenKey }) {
                entries[idx].replacement = cleanReplacement
                if source == .manual { entries[idx].source = .manual }
                save()
                return entries[idx]
            }
        } else {
            if let idx = entries.firstIndex(where: {
                $0.spoken == nil && $0.replacement.lowercased() == cleanReplacement.lowercased()
            }) {
                entries[idx].replacement = cleanReplacement
                save()
                return entries[idx]
            }
        }

        let entry = VocabularyEntry(spoken: normalizedSpoken, replacement: cleanReplacement, source: source)
        entries.insert(entry, at: 0)
        save()
        return entry
    }

    public func remove(id: UUID) {
        entries.removeAll { $0.id == id }
        save()
    }

    public func remove(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) where entries.indices.contains(index) {
            entries.remove(at: index)
        }
        save()
    }

    /// Combines the user's manual prompt with dictionary terms so Whisper biases
    /// towards your spellings during decoding.
    public func buildWhisperPrompt(basePrompt: String) -> String {
        Self.buildPrompt(basePrompt: basePrompt, entries: entries)
    }

    /// Applies all spoken → replacement rules to a transcript.
    public func applyReplacements(to text: String) -> String {
        Self.apply(entries: entries, to: text)
    }

    public static func buildPrompt(basePrompt: String, entries: [VocabularyEntry]) -> String {
        var seen = Set<String>()
        var terms: [String] = []

        let trimmedBase = basePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBase.isEmpty {
            terms.append(trimmedBase)
        }

        for entry in entries {
            let key = entry.replacement.lowercased()
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            terms.append(entry.replacement)
            if terms.count >= 80 { break }
        }

        return terms.joined(separator: ", ")
    }

    public static func apply(entries: [VocabularyEntry], to text: String) -> String {
        guard !text.isEmpty else { return text }

        // Apply longest spoken patterns first so multi-word rules win over single words.
        let rules = entries
            .compactMap { entry -> (spoken: String, replacement: String)? in
                guard let spoken = entry.spoken, !spoken.isEmpty else { return nil }
                return (spoken, entry.replacement)
            }
            .sorted { $0.spoken.count > $1.spoken.count }

        guard !rules.isEmpty else { return text }

        var result = text
        for rule in rules {
            let escaped = NSRegularExpression.escapedPattern(for: rule.spoken)
            // Use unicode-aware word boundaries when pattern starts/ends with word chars.
            let prefix = rule.spoken.first.map { $0.isLetter || $0.isNumber } == true ? "\\b" : ""
            let suffix = rule.spoken.last.map { $0.isLetter || $0.isNumber } == true ? "\\b" : ""
            let pattern = "\(prefix)\(escaped)\(suffix)"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            let escapedTemplate = NSRegularExpression.escapedTemplate(for: rule.replacement)
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(
                in: result,
                options: [],
                range: range,
                withTemplate: escapedTemplate
            )
        }
        return result
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([VocabularyEntry].self, from: data) else {
            return
        }
        self.entries = decoded
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(entries)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Non-fatal persistence failure.
        }
    }
}
