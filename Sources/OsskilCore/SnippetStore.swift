import Foundation

public struct VoiceSnippet: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    /// Spoken trigger phrase (matched case-insensitively, ignoring trailing punctuation).
    public var trigger: String
    /// Expanded text to insert instead.
    public var expansion: String

    public init(id: UUID = UUID(), trigger: String, expansion: String) {
        self.id = id
        self.trigger = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        self.expansion = expansion
    }
}

public enum BuiltInVoiceCommand: Equatable, Sendable {
    case scratchThat

    private static let scratchPhrases: Set<String> = [
        "scratch that",
        "undo that",
        "undo last dictation",
        "delete that",
    ]

    public static func detect(in transcript: String) -> BuiltInVoiceCommand? {
        let normalized = normalizeTrigger(transcript)
        if scratchPhrases.contains(normalized) {
            return .scratchThat
        }
        return nil
    }

    public static func normalizeTrigger(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(
            in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)
        )
        return trimmed
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

/// Manages user-defined voice snippets persisted at `~/Library/Application Support/Osskil/snippets.json`.
@MainActor
public final class SnippetStore: ObservableObject {
    @Published public private(set) var snippets: [VoiceSnippet] = []

    private let fileURL: URL

    public static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Osskil/snippets.json")
    }

    public init(fileURL: URL = SnippetStore.defaultFileURL) {
        self.fileURL = fileURL
        load()
    }

    @discardableResult
    public func add(trigger: String, expansion: String) -> VoiceSnippet? {
        let cleanTrigger = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTrigger.isEmpty, !expansion.isEmpty else { return nil }

        let key = BuiltInVoiceCommand.normalizeTrigger(cleanTrigger)
        if let idx = snippets.firstIndex(where: { BuiltInVoiceCommand.normalizeTrigger($0.trigger) == key }) {
            snippets[idx].expansion = expansion
            save()
            return snippets[idx]
        }

        let item = VoiceSnippet(trigger: cleanTrigger, expansion: expansion)
        snippets.insert(item, at: 0)
        save()
        return item
    }

    public func remove(id: UUID) {
        snippets.removeAll { $0.id == id }
        save()
    }

    /// Returns the snippet expansion if the spoken transcript matches a configured trigger.
    public func match(transcript: String) -> String? {
        Self.match(snippets: snippets, transcript: transcript)
    }

    public static func match(snippets: [VoiceSnippet], transcript: String) -> String? {
        let normalized = BuiltInVoiceCommand.normalizeTrigger(transcript)
        guard !normalized.isEmpty else { return nil }
        return snippets.first(where: {
            BuiltInVoiceCommand.normalizeTrigger($0.trigger) == normalized
        })?.expansion
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([VoiceSnippet].self, from: data) else {
            return
        }
        self.snippets = decoded
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(snippets)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Non-fatal persistence failure.
        }
    }
}
