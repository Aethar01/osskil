import Foundation

public struct TranscriptRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let timestamp: Date
    public let durationSeconds: TimeInterval
    public let appName: String
    public let wordCount: Int
    public let wasRewrite: Bool

    public init(
        id: UUID = UUID(),
        text: String,
        timestamp: Date = Date(),
        durationSeconds: TimeInterval,
        appName: String = "",
        wasRewrite: Bool = false
    ) {
        self.id = id
        self.text = text
        self.timestamp = timestamp
        self.durationSeconds = durationSeconds
        self.appName = appName
        self.wordCount = text.split(whereSeparator: \.isWhitespace).count
        self.wasRewrite = wasRewrite
    }
}

public struct UsageStats: Codable, Equatable, Sendable {
    public var totalDictations: Int = 0
    public var totalWords: Int = 0
    public var totalRecordingSeconds: TimeInterval = 0

    public var averageWPM: Int {
        guard totalRecordingSeconds >= 2, totalWords > 0 else { return 0 }
        return Int((Double(totalWords) / (totalRecordingSeconds / 60.0)).rounded())
    }
}

/// Persists recent dictation history (up to 100 entries) and lifetime usage statistics
/// at `~/Library/Application Support/Osskil/history.json`.
@MainActor
public final class HistoryStore: ObservableObject {
    @Published public private(set) var records: [TranscriptRecord] = []
    @Published public private(set) var stats = UsageStats()

    private struct DiskPayload: Codable {
        var records: [TranscriptRecord]
        var stats: UsageStats
    }

    private let fileURL: URL
    private let maxRecords: Int

    public static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Osskil/history.json")
    }

    public init(fileURL: URL = HistoryStore.defaultFileURL, maxRecords: Int = 100) {
        self.fileURL = fileURL
        self.maxRecords = maxRecords
        load()
    }

    public func append(_ record: TranscriptRecord) {
        records.insert(record, at: 0)
        if records.count > maxRecords {
            records.removeLast(records.count - maxRecords)
        }
        stats.totalDictations += 1
        stats.totalWords += record.wordCount
        stats.totalRecordingSeconds += max(0, record.durationSeconds)
        save()
    }

    public func clearHistory() {
        records.removeAll()
        save()
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let payload = try? JSONDecoder().decode(DiskPayload.self, from: data) else {
            return
        }
        self.records = payload.records
        self.stats = payload.stats
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let payload = DiskPayload(records: records, stats: stats)
            let data = try JSONEncoder().encode(payload)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Non-fatal persistence failure.
        }
    }
}
