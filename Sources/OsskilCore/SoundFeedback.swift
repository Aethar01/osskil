import AppKit
import Foundation

/// Ultra-subtle synthesized audio micro-cues for start, stop, and cancel—
/// generated in memory as tiny PCM WAV buffers (no external asset files).
@MainActor
public final class SoundFeedback {
    public enum Cue {
        case start
        case stop
        case cancel
        case rewriteStart
    }

    private lazy var startSound = makeToneSound(freqStart: 620, freqEnd: 880, durationMs: 42, gain: 0.14)
    private lazy var rewriteSound = makeToneSound(freqStart: 740, freqEnd: 1040, durationMs: 48, gain: 0.14)
    private lazy var stopSound = makeToneSound(freqStart: 640, freqEnd: 480, durationMs: 36, gain: 0.12)
    private lazy var cancelSound = makeToneSound(freqStart: 420, freqEnd: 280, durationMs: 45, gain: 0.11)

    public init() {}

    public func play(_ cue: Cue) {
        let sound: NSSound?
        switch cue {
        case .start: sound = startSound
        case .rewriteStart: sound = rewriteSound
        case .stop: sound = stopSound
        case .cancel: sound = cancelSound
        }
        sound?.stop()
        sound?.play()
    }

    private func makeToneSound(
        freqStart: Double,
        freqEnd: Double,
        durationMs: Int,
        gain: Double
    ) -> NSSound? {
        let sampleRate = 44_100
        let sampleCount = max(1, (sampleRate * durationMs) / 1000)
        var pcm = [Int16](repeating: 0, count: sampleCount)

        var phase = 0.0
        for i in 0..<sampleCount {
            let progress = Double(i) / Double(sampleCount)
            let freq = freqStart + (freqEnd - freqStart) * progress
            // Smooth Hann-like envelope to eliminate any clicks.
            let env = sin(.pi * progress)
            let sample = sin(phase) * env * gain
            phase += 2.0 * .pi * freq / Double(sampleRate)
            let clamped = max(-1.0, min(1.0, sample))
            pcm[i] = Int16(clamped * Double(Int16.max))
        }

        let wav = encodeWAV(pcm: pcm, sampleRate: sampleRate)
        return NSSound(data: wav)
    }

    private func encodeWAV(pcm: [Int16], sampleRate: Int) -> Data {
        let dataSize = UInt32(pcm.count * 2)
        let chunkSize = UInt32(36) + dataSize
        var data = Data()
        data.reserveCapacity(44 + Int(dataSize))

        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendU16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: "RIFF".utf8)
        appendU32(chunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendU32(16) // PCM chunk size
        appendU16(1)  // PCM format
        appendU16(1)  // Mono
        appendU32(UInt32(sampleRate))
        appendU32(UInt32(sampleRate * 2))
        appendU16(2)  // Block align
        appendU16(16) // Bits per sample
        data.append(contentsOf: "data".utf8)
        appendU32(dataSize)

        pcm.withUnsafeBufferPointer { buf in
            data.append(UnsafeBufferPointer(
                start: UnsafeRawPointer(buf.baseAddress)?.assumingMemoryBound(to: UInt8.self),
                count: Int(dataSize)
            ))
        }
        return data
    }
}
