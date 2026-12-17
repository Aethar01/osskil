import Foundation

/// Lightweight energy-based Voice Activity Detection (VAD) trimmer for 16 kHz mono Float32 PCM.
/// Trims leading/trailing silence (keeping natural padding) and collapses long dead-air gaps
/// (>1.5s) to speed up inference and eliminate Whisper pause hallucinations.
public enum AudioTrimmer {
    public static func trimSilence(
        _ samples: [Float],
        sampleRate: Int = 16_000,
        frameMs: Int = 20,
        energyThreshold: Float = 0.006,
        paddingMs: Int = 140,
        maxInternalSilenceMs: Int = 900
    ) -> [Float] {
        let frameSize = max(1, (sampleRate * frameMs) / 1000)
        guard samples.count >= frameSize else { return samples }

        let numFrames = samples.count / frameSize
        var frameRMS = [Float](repeating: 0, count: numFrames)
        var maxRMS: Float = 0

        for f in 0..<numFrames {
            let start = f * frameSize
            var sumSq: Float = 0
            for i in start..<(start + frameSize) {
                let s = samples[i]
                sumSq += s * s
            }
            let rms = sqrt(sumSq / Float(frameSize))
            frameRMS[f] = rms
            if rms > maxRMS { maxRMS = rms }
        }

        // Pure digital silence / dead mic -> return empty immediately.
        if maxRMS < 0.0005 {
            return []
        }

        // Adaptive threshold: stays sensitive to quiet voices while filtering steady room floor.
        let threshold = min(energyThreshold, max(0.0015, maxRMS * 0.12))
        let isSpeech = frameRMS.map { $0 >= threshold }

        guard let firstSpeech = isSpeech.firstIndex(of: true),
              let lastSpeech = isSpeech.lastIndex(of: true) else {
            return []
        }

        let padFrames = max(1, paddingMs / frameMs)
        let startFrame = max(0, firstSpeech - padFrames)
        let endFrame = min(numFrames - 1, lastSpeech + padFrames)
        let maxSilentFrames = max(padFrames * 2, maxInternalSilenceMs / frameMs)

        var output: [Float] = []
        output.reserveCapacity((endFrame - startFrame + 1) * frameSize)

        var consecutiveSilent = 0
        for f in startFrame...endFrame {
            if isSpeech[f] {
                consecutiveSilent = 0
            } else {
                consecutiveSilent += 1
                if consecutiveSilent > maxSilentFrames {
                    continue
                }
            }
            let start = f * frameSize
            output.append(contentsOf: samples[start..<(start + frameSize)])
        }

        return output
    }
}
