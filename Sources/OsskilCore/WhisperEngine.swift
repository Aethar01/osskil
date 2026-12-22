import CWhisper
import Foundation
import os

public enum WhisperEngineError: LocalizedError {
    case modelNotFound(String)
    case failedToLoadModel(String)
    case modelNotLoaded
    case cancelled
    case transcriptionFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .modelNotFound(let path):
            "Whisper model not found at \(path)."
        case .failedToLoadModel(let path):
            "Failed to load Whisper model at \(path)."
        case .modelNotLoaded:
            "No Whisper model is currently loaded."
        case .cancelled:
            "Transcription was cancelled."
        case .transcriptionFailed(let code):
            "Whisper transcription failed (code \(code))."
        }
    }
}

private let whisperLogger = Logger(subsystem: "com.osskil.app", category: "whisper")

private let whisperLogCallback: @convention(c) (ggml_log_level, UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void = { level, text, _ in
    guard let text else { return }
    let message = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !message.isEmpty else { return }
    switch level {
    case GGML_LOG_LEVEL_ERROR:
        whisperLogger.error("\(message, privacy: .public)")
    case GGML_LOG_LEVEL_WARN:
        whisperLogger.warning("\(message, privacy: .public)")
    default:
        break
    }
}

/// Cancellation flag polled by the C engines. One per call, so cancelling a live preview can never
/// affect the final transcription that follows it.
final class AbortToken: Sendable {
    private let flag = OSAllocatedUnfairLock(initialState: false)

    func cancel() {
        flag.withLock { $0 = true }
    }

    var isCancelled: Bool {
        flag.withLock { $0 }
    }
}

private let whisperAbortCallback: @convention(c) (UnsafeMutableRawPointer?) -> Bool = { userData in
    guard let userData else { return false }
    let token = Unmanaged<AbortToken>.fromOpaque(userData).takeUnretainedValue()
    return token.isCancelled
}

/// In-process `whisper.cpp` engine with Metal GPU acceleration.
/// Keeps the loaded model resident in memory across utterances, matching `whisper-server`
/// latency with zero IPC/HTTP overhead and native cancellation via `abort_callback`.
public final class WhisperEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.osskil.whisper", qos: .userInitiated)

    private nonisolated(unsafe) static var backendsInitialized = false
    private static let backendInitLock = OSAllocatedUnfairLock()

    private var context: OpaquePointer?
    private var loadedModelPath: String?

    public init() {
        Self.ensureBackendsLoaded()
    }

    deinit {
        if let ctx = context {
            whisper_free(ctx)
        }
    }

    internal static func ensureBackendsLoaded() {
        backendInitLock.withLock {
            guard !backendsInitialized else { return }
            backendsInitialized = true
            whisper_log_set(whisperLogCallback, nil)

            // When bundled inside Osskil.app, load Metal/CPU plugins from Contents/Frameworks/ggml.
            if let frameworksURL = Bundle.main.privateFrameworksURL {
                let bundledGGML = frameworksURL.appendingPathComponent("ggml", isDirectory: true)
                if FileManager.default.fileExists(atPath: bundledGGML.path) {
                    bundledGGML.path.withCString { cPath in
                        ggml_backend_load_all_from_path(cPath)
                    }
                    return
                }
            }
            ggml_backend_load_all()
        }
    }

    public func currentModelPath() async -> String? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.loadedModelPath)
            }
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
                    whisper_free(existing)
                    self.context = nil
                    self.loadedModelPath = nil
                }

                var cparams = whisper_context_default_params()
                cparams.use_gpu = true
                cparams.flash_attn = true

                let ctx = expanded.withCString { cPath in
                    whisper_init_from_file_with_params(cPath, cparams)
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
            whisper_free(ctx)
            context = nil
            loadedModelPath = nil
        }
    }

    public func unloadModel() async {
        await withCheckedContinuation { continuation in
            queue.async {
                if let ctx = self.context {
                    whisper_free(ctx)
                    self.context = nil
                    self.loadedModelPath = nil
                }
                continuation.resume()
            }
        }
    }

    /// Transcribes 16 kHz mono Float32 PCM audio into cleaned text. Cancelling the calling task aborts it.
    public func transcribe(
        samples: [Float],
        language: String = "en",
        prompt: String? = nil
    ) async throws -> String {
        guard !samples.isEmpty else { return "" }

        // Avoid Whisper hallucinations ("you", "Thank you.") on pure digital silence.
        var sumSquares: Float = 0
        for s in samples { sumSquares += s * s }
        let rms = sqrt(sumSquares / Float(samples.count))
        if rms < 0.0002 {
            return ""
        }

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

                    // Match dictate.lua flags: greedy best_of=1, no fallback (-nf), no timestamps (-nt).
                    var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
                    params.n_threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
                    params.translate = false
                    params.no_context = true
                    params.no_timestamps = true
                    params.single_segment = false
                    params.print_special = false
                    params.print_progress = false
                    params.print_realtime = false
                    params.print_timestamps = false
                    params.suppress_blank = true
                    params.suppress_nst = true
                    params.temperature = 0.0
                    params.temperature_inc = 0.0
                    params.greedy.best_of = 1

                    params.abort_callback = whisperAbortCallback
                    params.abort_callback_user_data = Unmanaged.passUnretained(abortToken).toOpaque()

                    let trimmedLang = language.trimmingCharacters(in: .whitespacesAndNewlines)
                    let langCStr: UnsafeMutablePointer<CChar>? =
                        (trimmedLang.isEmpty || trimmedLang == "auto") ? nil : strdup(trimmedLang)
                    defer { if let langCStr { free(langCStr) } }
                    params.language = UnsafePointer(langCStr)
                    params.detect_language = false

                    let trimmedPrompt = prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let promptCStr: UnsafeMutablePointer<CChar>? =
                        trimmedPrompt.isEmpty ? nil : strdup(trimmedPrompt)
                    defer { if let promptCStr { free(promptCStr) } }
                    params.initial_prompt = UnsafePointer(promptCStr)

                    let code: Int32 = samples.withUnsafeBufferPointer { buf in
                        guard let base = buf.baseAddress else { return -1 }
                        return whisper_full(ctx, params, base, Int32(buf.count))
                    }

                    if abortToken.isCancelled {
                        continuation.resume(throwing: WhisperEngineError.cancelled)
                        return
                    }

                    guard code == 0 else {
                        continuation.resume(throwing: WhisperEngineError.transcriptionFailed(code))
                        return
                    }

                    let nSegments = whisper_full_n_segments(ctx)
                    var pieces: [String] = []
                    pieces.reserveCapacity(Int(nSegments))
                    for i in 0..<nSegments {
                        if let cText = whisper_full_get_segment_text(ctx, i) {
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
