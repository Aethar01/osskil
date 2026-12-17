@preconcurrency import AVFoundation
import CoreMedia
import Foundation
import os

public enum AudioRecorderError: LocalizedError {
    case permissionDenied
    case noInputDevice
    case failedToConfigureSession(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "Microphone access is denied. Enable Osskil in System Settings -> Privacy & Security -> Microphone."
        case .noInputDevice:
            "No microphone input device is available."
        case .failedToConfigureSession(let detail):
            "Failed to start audio capture: \(detail)"
        }
    }
}

/// Thread-safe PCM sample accumulator receiving 16 kHz mono Float32 buffers from `AVCaptureAudioDataOutput`.
private final class CaptureDelegate: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private struct State {
        var samples: [Float] = []
        var onLevel: (@Sendable (Float) -> Void)?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setLevelHandler(_ handler: (@Sendable (Float) -> Void)?) {
        lock.withLock { $0.onLevel = handler }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var length = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        let status = CMBlockBufferGetDataPointer(
            blockBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &length,
            dataPointerOut: &dataPointer
        )
        guard status == kCMBlockBufferNoErr, let dataPointer, length > 0 else { return }

        let count = length / MemoryLayout<Float>.size
        guard count > 0 else { return }

        let floats = UnsafeRawPointer(dataPointer).bindMemory(to: Float.self, capacity: count)
        let slice = UnsafeBufferPointer(start: floats, count: count)

        var sumSquares: Float = 0
        for sample in slice {
            sumSquares += sample * sample
        }
        let rms = sqrt(sumSquares / Float(count))
        let normalized = min(max((rms - 0.002) / 0.12, 0), 1)

        let levelHandler = lock.withLockUnchecked { state -> (@Sendable (Float) -> Void)? in
            state.samples.append(contentsOf: slice)
            return state.onLevel
        }
        levelHandler?(normalized)
    }

    func snapshot() -> [Float] {
        lock.withLock { $0.samples }
    }

    func drain() -> [Float] {
        lock.withLock { state in
            let copy = state.samples
            state.samples.removeAll(keepingCapacity: false)
            state.onLevel = nil
            return copy
        }
    }

    func clear() {
        lock.withLock { state in
            state.samples.removeAll(keepingCapacity: false)
            state.onLevel = nil
        }
    }
}

/// Captures microphone audio natively via `AVCaptureSession` + `AVCaptureAudioDataOutput`
/// directly as 16 kHz mono Float32 PCM in memory.
/// Pre-configures and caches the capture graph (`prepare(deviceUID:)`) while stopped so
/// starting recording skips graph setup overhead and avoids clipping the first syllable,
/// without holding the microphone open when idle.
public final class AudioRecorder: @unchecked Sendable {
    public static let whisperSampleRate: Double = 16_000

    private let captureQueue = DispatchQueue(label: "com.osskil.audio.capture", qos: .userInteractive)
    private let stateLock = OSAllocatedUnfairLock<PreparedSession?>(initialState: nil)

    private final class PreparedSession: @unchecked Sendable {
        let resolvedUID: String
        let session: AVCaptureSession
        let delegate: CaptureDelegate

        init(resolvedUID: String, session: AVCaptureSession, delegate: CaptureDelegate) {
            self.resolvedUID = resolvedUID
            self.session = session
            self.delegate = delegate
        }
    }

    public init() {}

    /// Pre-builds the `AVCaptureSession` graph for `deviceUID` (without starting capture)
    /// so subsequent `start()` calls begin recording with minimal latency.
    public func prepare(deviceUID: String? = nil) {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        guard status == .authorized else { return }
        _ = try? ensurePreparedSession(deviceUID: deviceUID)
    }

    /// Drops any cached capture session (e.g., after audio hardware hot-swap).
    public func invalidatePreparedSession() {
        let old = stateLock.withLock { current -> PreparedSession? in
            let s = current
            current = nil
            return s
        }
        if let old {
            if old.session.isRunning { old.session.stopRunning() }
            captureQueue.sync { old.delegate.clear() }
        }
    }

    public func start(
        deviceUID: String? = nil,
        onLevel: (@Sendable (Float) -> Void)? = nil
    ) throws {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .denied || status == .restricted {
            throw AudioRecorderError.permissionDenied
        }

        let prepared = try ensurePreparedSession(deviceUID: deviceUID)
        if prepared.session.isRunning {
            prepared.session.stopRunning()
        }
        captureQueue.sync {
            prepared.delegate.clear()
            prepared.delegate.setLevelHandler(onLevel)
        }

        prepared.session.startRunning()
        guard prepared.session.isRunning else {
            invalidatePreparedSession()
            throw AudioRecorderError.failedToConfigureSession("Capture session failed to start.")
        }
    }

    /// Returns a non-destructive copy of all 16 kHz mono Float32 samples captured so far.
    public func snapshot() -> [Float] {
        let prepared = stateLock.withLock { $0 }
        guard let prepared, prepared.session.isRunning else { return [] }
        return prepared.delegate.snapshot()
    }

    /// Stops recording immediately and returns the captured 16 kHz mono Float32 samples.
    public func stop() -> [Float] {
        let prepared = stateLock.withLock { $0 }
        guard let prepared else { return [] }
        if prepared.session.isRunning {
            prepared.session.stopRunning()
        }
        return captureQueue.sync {
            prepared.delegate.drain()
        }
    }

    public func stopAndDiscard() {
        let prepared = stateLock.withLock { $0 }
        guard let prepared else { return }
        if prepared.session.isRunning {
            prepared.session.stopRunning()
        }
        captureQueue.sync {
            prepared.delegate.clear()
        }
    }

    private func ensurePreparedSession(deviceUID: String?) throws -> PreparedSession {
        guard let device = resolveCaptureDevice(uid: deviceUID) else {
            throw AudioRecorderError.noInputDevice
        }

        if let existing = stateLock.withLock({ $0 }), existing.resolvedUID == device.uniqueID {
            return existing
        }

        invalidatePreparedSession()

        let session = AVCaptureSession()
        session.beginConfiguration()

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            session.commitConfiguration()
            throw AudioRecorderError.failedToConfigureSession(error.localizedDescription)
        }

        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw AudioRecorderError.failedToConfigureSession("Could not attach \(device.localizedName).")
        }
        session.addInput(input)

        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.whisperSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]

        let delegate = CaptureDelegate()
        output.setSampleBufferDelegate(delegate, queue: captureQueue)

        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            throw AudioRecorderError.failedToConfigureSession("Could not attach audio output.")
        }
        session.addOutput(output)
        session.commitConfiguration()

        let prepared = PreparedSession(resolvedUID: device.uniqueID, session: session, delegate: delegate)
        stateLock.withLock { $0 = prepared }
        return prepared
    }

    private func resolveCaptureDevice(uid: String?) -> AVCaptureDevice? {
        if let uid, !uid.isEmpty, let exact = AVCaptureDevice(uniqueID: uid) {
            return exact
        }
        if let defaultMic = AVCaptureDevice.default(for: .audio) {
            return defaultMic
        }
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        return discovery.devices.first
    }
}
