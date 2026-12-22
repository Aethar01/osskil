import CWhisper
import Foundation
import os

public enum SpeechEngineKind: String, Codable, Sendable {
    case whisper
    case parakeet

    public var displayName: String {
        switch self {
        case .whisper: "Whisper"
        case .parakeet: "Parakeet TDT"
        }
    }

    public static func detect(fromModelPath path: String) -> SpeechEngineKind {
        let filename = URL(fileURLWithPath: path).lastPathComponent.lowercased()
        if filename.contains("parakeet") {
            return .parakeet
        }
        return .whisper
    }
}

private let parakeetLogger = Logger(subsystem: "com.osskil.app", category: "parakeet")

private let parakeetLogCallback: @convention(c) (ggml_log_level, UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void = { level, text, _ in
    guard let text else { return }
    let message = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !message.isEmpty else { return }
    switch level {
    case GGML_LOG_LEVEL_ERROR:
        parakeetLogger.error("\(message, privacy: .public)")
    case GGML_LOG_LEVEL_WARN:
        parakeetLogger.warning("\(message, privacy: .public)")
    default:
        break
    }
}

private let parakeetAbortCallback: @convention(c) (UnsafeMutableRawPointer?) -> Bool = { userData in
    guard let userData else { return false }
    return Unmanaged<AbortToken>.fromOpaque(userData).takeUnretainedValue().isCancelled
}

/// In-process NVIDIA Parakeet TDT engine (via `libparakeet` + Metal GPU).
/// Delivers ~5–10x faster local transcription than Whisper large-v3-turbo.
public final class ParakeetEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.osskil.parakeet", qos: .userInitiated)

    private nonisolated(unsafe) static var logInitialized = false
    private static let logInitLock = OSAllocatedUnfairLock()

    private var context: OpaquePointer?
    private var loadedModelPath: String?

    public init() {
        Self.logInitLock.withLock {
            guard !Self.logInitialized else { return }
            Self.logInitialized = true
            parakeet_log_set(parakeetLogCallback, nil)
        }
        WhisperEngine.ensureBackendsLoaded()
    }

    deinit {
        if let ctx = context {
            parakeet_free(ctx)
        }
    }

    public func loadModel(at path: String) async throws {
        let expanded = NSString(string: path).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: expanded) else {
            throw WhisperEngineError.modelNotFound(expanded)
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                if self.loadedModelPath == expanded, self.context != nil {
                    continuation.resume()
                    return
                }

                if let existing = self.context {
                    parakeet_free(existing)
                    self.context = nil
                    self.loadedModelPath = nil
                }

                var cparams = parakeet_context_default_params()
                cparams.use_gpu = true

                let ctx = expanded.withCString { cPath in
                    parakeet_init_from_file_with_params(cPath, cparams)
                }

                guard let ctx else {
                    continuation.resume(throwing: WhisperEngineError.failedToLoadModel(expanded))
                    return
                }

                self.context = ctx
                self.loadedModelPath = expanded
                continuation.resume()
            }
        }
    }

    /// Frees the model, waiting for any running transcription to stop.
    func unloadModelAndWait() {
        queue.sync {
            guard let ctx = context else { return }
            parakeet_free(ctx)
            context = nil
            loadedModelPath = nil
        }
    }

    public func unloadModel() async {
        await withCheckedContinuation { continuation in
            queue.async {
                if let ctx = self.context {
                    parakeet_free(ctx)
                    self.context = nil
                    self.loadedModelPath = nil
                }
                continuation.resume()
            }
        }
    }

    public func transcribe(samples: [Float]) async throws -> String {
        guard !samples.isEmpty else { return "" }
        let abortToken = AbortToken()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    guard let ctx = self.context else {
                        continuation.resume(throwing: WhisperEngineError.modelNotLoaded)
                        return
                    }

                    if abortToken.isCancelled {
                        continuation.resume(throwing: WhisperEngineError.cancelled)
                        return
                    }

                    var params = parakeet_full_default_params(PARAKEET_SAMPLING_GREEDY)
                    params.n_threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
                    params.no_context = true
                    params.abort_callback = parakeetAbortCallback
                    params.abort_callback_user_data = Unmanaged.passUnretained(abortToken).toOpaque()

                    let code: Int32 = samples.withUnsafeBufferPointer { buf in
                        guard let base = buf.baseAddress else { return -1 }
                        return parakeet_full(ctx, params, base, Int32(buf.count))
                    }

                    if abortToken.isCancelled {
                        continuation.resume(throwing: WhisperEngineError.cancelled)
                        return
                    }

                    guard code == 0 else {
                        continuation.resume(throwing: WhisperEngineError.transcriptionFailed(code))
                        return
                    }

                    let nSegments = parakeet_full_n_segments(ctx)
                    var pieces: [String] = []
                    pieces.reserveCapacity(Int(nSegments))
                    for i in 0..<nSegments {
                        if let cText = parakeet_full_get_segment_text(ctx, i) {
                            pieces.append(String(cString: cText))
                        }
                    }

                    let cleaned = TranscriptCleaner.clean(pieces.joined(separator: " "))
                    continuation.resume(returning: cleaned)
                }
            }
        } onCancel: {
            abortToken.cancel()
        }
    }
}

/// Unified in-process speech engine that automatically routes to either
/// `WhisperEngine` or `ParakeetEngine` based on the loaded model file.
public final class SpeechEngine: @unchecked Sendable {
    private let whisper = WhisperEngine()
    private let parakeet = ParakeetEngine()
    private let activeKindLock = OSAllocatedUnfairLock<SpeechEngineKind>(initialState: .whisper)

    public init() {}

    public var activeKind: SpeechEngineKind {
        activeKindLock.withLock { $0 }
    }

    public func loadModel(at path: String) async throws -> SpeechEngineKind {
        let kind = SpeechEngineKind.detect(fromModelPath: path)
        switch kind {
        case .whisper:
            await parakeet.unloadModel()
            try await whisper.loadModel(at: path)
        case .parakeet:
            await whisper.unloadModel()
            try await parakeet.loadModel(at: path)
        }
        activeKindLock.withLock { $0 = kind }
        return kind
    }

    public func unloadAll() async {
        await whisper.unloadModel()
        await parakeet.unloadModel()
    }

    /// Blocking version for app termination. ggml aborts the process on exit if a model is still
    /// loaded on the GPU.
    public func unloadAllAndWait() {
        whisper.unloadModelAndWait()
        parakeet.unloadModelAndWait()
    }

    public func transcribe(
        samples: [Float],
        language: String = "en",
        prompt: String? = nil,
        trimSilence: Bool = true
    ) async throws -> String {
        let prepared = trimSilence ? AudioTrimmer.trimSilence(samples) : samples
        guard !prepared.isEmpty else { return "" }

        switch activeKind {
        case .whisper:
            return try await whisper.transcribe(samples: prepared, language: language, prompt: prompt)
        case .parakeet:
            return try await parakeet.transcribe(samples: prepared)
        }
    }
}
