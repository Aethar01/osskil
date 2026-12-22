import Foundation

public struct WhisperModelSpec: Identifiable, Hashable, Sendable {
    public let id: String
    public let displayName: String
    public let engine: SpeechEngineKind
    public let filename: String
    public let sizeDescription: String
    public let notes: String
    public let downloadURL: URL

    public static let catalog: [WhisperModelSpec] = [
        WhisperModelSpec(
            id: "parakeet-tdt-0.6b-v3-q8_0",
            displayName: "Parakeet TDT 0.6B v3 (Q8_0)",
            engine: .parakeet,
            filename: "ggml-parakeet-tdt-0.6b-v3-q8_0.bin",
            sizeDescription: "~637 MB",
            notes: "Fast and accurate, 25 languages",
            downloadURL: URL(string: "https://huggingface.co/ggml-org/parakeet-GGUF/resolve/main/ggml-parakeet-tdt-0.6b-v3-q8_0.bin")!
        ),
        WhisperModelSpec(
            id: "parakeet-tdt-0.6b-v3-q4_k",
            displayName: "Parakeet TDT 0.6B v3 (Q4_K)",
            engine: .parakeet,
            filename: "ggml-parakeet-tdt-0.6b-v3-q4_k.bin",
            sizeDescription: "~396 MB",
            notes: "Smaller and lighter, 25 languages",
            downloadURL: URL(string: "https://huggingface.co/ggml-org/parakeet-GGUF/resolve/main/ggml-parakeet-tdt-0.6b-v3-q4_k.bin")!
        ),
        WhisperModelSpec(
            id: "parakeet-tdt-0.6b-v3-f16",
            displayName: "Parakeet TDT 0.6B v3 (F16)",
            engine: .parakeet,
            filename: "ggml-parakeet-tdt-0.6b-v3-f16.bin",
            sizeDescription: "~1.2 GB",
            notes: "Full precision Parakeet, 25 languages",
            downloadURL: URL(string: "https://huggingface.co/ggml-org/parakeet-GGUF/resolve/main/ggml-parakeet-tdt-0.6b-v3-f16.bin")!
        ),
        WhisperModelSpec(
            id: "large-v3-turbo-q5_0",
            displayName: "Whisper Large v3 Turbo (Q5_0)",
            engine: .whisper,
            filename: "ggml-large-v3-turbo-q5_0.bin",
            sizeDescription: "~547 MB",
            notes: "Strong custom word biasing, 99 languages",
            downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin")!
        ),
        WhisperModelSpec(
            id: "large-v3-turbo-q8_0",
            displayName: "Whisper Large v3 Turbo (Q8_0)",
            engine: .whisper,
            filename: "ggml-large-v3-turbo-q8_0.bin",
            sizeDescription: "~833 MB",
            notes: "Higher precision Turbo, 99 languages",
            downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q8_0.bin")!
        ),
        WhisperModelSpec(
            id: "large-v3-q5_0",
            displayName: "Whisper Large v3 (Q5_0)",
            engine: .whisper,
            filename: "ggml-large-v3-q5_0.bin",
            sizeDescription: "~1.03 GB",
            notes: "Best for accents and rare words, slower",
            downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-q5_0.bin")!
        ),
        WhisperModelSpec(
            id: "small.en",
            displayName: "Whisper Small (English)",
            engine: .whisper,
            filename: "ggml-small.en.bin",
            sizeDescription: "~466 MB",
            notes: "Compact English-only Whisper model",
            downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en.bin")!
        ),
        WhisperModelSpec(
            id: "base.en",
            displayName: "Whisper Base (English)",
            engine: .whisper,
            filename: "ggml-base.en.bin",
            sizeDescription: "~142 MB",
            notes: "Tiny English-only model, lower accuracy",
            downloadURL: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin")!
        ),
    ]
}

/// Rejects responses that aren't the requested file, such as an error page.
func validateDownload(_ task: URLSessionTask, at location: URL, minimumBytes: Int) throws {
    let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else {
        throw DownloadError.badStatus(status)
    }
    let size = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    guard size >= minimumBytes else { throw DownloadError.incomplete }
}

enum DownloadError: LocalizedError {
    case badStatus(Int)
    case incomplete

    var errorDescription: String? {
        switch self {
        case .badStatus(let code): "Download failed (HTTP \(code))"
        case .incomplete: "The downloaded file is incomplete. Try again."
        }
    }
}

@MainActor
public final class ModelManager: NSObject, ObservableObject {
    @Published public private(set) var downloadingModelID: String?
    @Published public private(set) var downloadProgress: Double = 0
    @Published public private(set) var downloadError: String?
    @Published public private(set) var catalogRevision: Int = 0

    private var downloadTask: URLSessionDownloadTask?
    private var downloadSession: URLSession?
    private var activeTargetURL: URL?
    private var activeCompletion: ((Result<URL, Error>) -> Void)?

    public static var appSupportModelsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Osskil/Models", isDirectory: true)
    }

    public static var legacyWhisperDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share/whisper", isDirectory: true)
    }

    public static var defaultExpectedModelPath: String {
        appSupportModelsDirectory.appendingPathComponent("ggml-parakeet-tdt-0.6b-v3-q8_0.bin").path
    }

    public static func discoverDefaultModelPath() -> String? {
        for spec in WhisperModelSpec.catalog {
            if let path = localPath(for: spec) {
                return path
            }
        }
        for dir in [legacyWhisperDirectory, appSupportModelsDirectory] {
            if let contents = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil
            ) {
                if let bin = contents.first(where: { $0.pathExtension == "bin" }) {
                    return bin.path
                }
            }
        }
        return nil
    }

    public static func localPaths(for spec: WhisperModelSpec) -> [URL] {
        [
            appSupportModelsDirectory.appendingPathComponent(spec.filename),
            legacyWhisperDirectory.appendingPathComponent(spec.filename),
        ].filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    public static func localPath(for spec: WhisperModelSpec) -> String? {
        localPaths(for: spec).first?.path
    }

    @discardableResult
    public func delete(_ spec: WhisperModelSpec) -> Bool {
        downloadError = nil
        let urls = Self.localPaths(for: spec)
        guard !urls.isEmpty else { return false }

        for url in urls {
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            } catch {
                do {
                    try FileManager.default.removeItem(at: url)
                } catch {
                    downloadError = error.localizedDescription
                    catalogRevision += 1
                    return false
                }
            }
        }

        catalogRevision += 1
        return true
    }

    public func download(
        _ spec: WhisperModelSpec,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        cancelDownload()
        downloadError = nil

        do {
            try FileManager.default.createDirectory(
                at: Self.appSupportModelsDirectory,
                withIntermediateDirectories: true
            )
        } catch {
            downloadError = error.localizedDescription
            completion(.failure(error))
            return
        }

        let targetURL = Self.appSupportModelsDirectory.appendingPathComponent(spec.filename)
        activeTargetURL = targetURL
        activeCompletion = completion
        downloadingModelID = spec.id
        downloadProgress = 0

        let session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        downloadSession = session
        let task = session.downloadTask(with: spec.downloadURL)
        downloadTask = task
        task.resume()
    }

    public func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        downloadSession?.invalidateAndCancel()
        downloadSession = nil
        downloadingModelID = nil
        downloadProgress = 0
        activeTargetURL = nil
        activeCompletion = nil
    }
}

extension ModelManager: URLSessionDownloadDelegate {
    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        Task { @MainActor in
            guard downloadTask === self.downloadTask else { return }
            self.downloadProgress = min(max(fraction, 0), 1)
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let tempCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".bin")
        let copyResult: Result<URL, Error>
        do {
            // The smallest model in the catalog is over 100 MB.
            try validateDownload(downloadTask, at: location, minimumBytes: 50_000_000)
            try FileManager.default.moveItem(at: location, to: tempCopy)
            copyResult = .success(tempCopy)
        } catch {
            copyResult = .failure(error)
        }

        Task { @MainActor in
            // Ignore a cancelled download finishing late, or it would be saved under the new name.
            guard downloadTask === self.downloadTask, let targetURL = self.activeTargetURL else {
                try? FileManager.default.removeItem(at: tempCopy)
                return
            }
            let completion = self.activeCompletion
            self.downloadingModelID = nil
            self.downloadProgress = 0
            self.downloadTask = nil
            self.downloadSession?.finishTasksAndInvalidate()
            self.downloadSession = nil
            self.activeTargetURL = nil
            self.activeCompletion = nil

            switch copyResult {
            case .success(let movedTemp):
                do {
                    if FileManager.default.fileExists(atPath: targetURL.path) {
                        try FileManager.default.removeItem(at: targetURL)
                    }
                    try FileManager.default.moveItem(at: movedTemp, to: targetURL)
                    self.catalogRevision += 1
                    completion?(.success(targetURL))
                } catch {
                    try? FileManager.default.removeItem(at: movedTemp)
                    self.downloadError = error.localizedDescription
                    completion?(.failure(error))
                }
            case .failure(let error):
                self.downloadError = error.localizedDescription
                completion?(.failure(error))
            }
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        Task { @MainActor in
            guard task === self.downloadTask else { return }
            let completion = self.activeCompletion
            self.downloadingModelID = nil
            self.downloadProgress = 0
            self.downloadTask = nil
            self.downloadSession?.finishTasksAndInvalidate()
            self.downloadSession = nil
            self.activeTargetURL = nil
            self.activeCompletion = nil
            self.downloadError = error.localizedDescription
            completion?(.failure(error))
        }
    }
}
