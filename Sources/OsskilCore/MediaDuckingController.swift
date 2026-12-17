import AppKit
import CoreAudio
import Foundation

/// Automatically pauses active media playback while recording and resumes it on release.
/// Checks CoreAudio `kAudioDevicePropertyDeviceIsRunningSomewhere` first so it never
/// accidentally starts music when nothing was playing.
@MainActor
public final class MediaDuckingController {
    private var pausedByUs = false

    public init() {}

    public func pauseIfPlaying() {
        guard !pausedByUs, Self.isOutputAudioPlaying() else { return }
        pausedByUs = true
        Self.sendPlayPauseMediaKey()
    }

    public func resumeIfPausedByUs() {
        guard pausedByUs else { return }
        pausedByUs = false
        Self.sendPlayPauseMediaKey()
    }

    private static func isOutputAudioPlaying() -> Bool {
        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultAddr,
            0,
            nil,
            &size,
            &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else {
            return false
        }

        var runningAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var isRunning: UInt32 = 0
        var runSize = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &runningAddr, 0, nil, &runSize, &isRunning) == noErr else {
            return false
        }
        return isRunning != 0
    }

    private static func sendPlayPauseMediaKey() {
        // NX_KEYTYPE_PLAY = 16
        let keyCode: Int32 = 16
        postAuxKey(keyCode: keyCode, keyDown: true)
        postAuxKey(keyCode: keyCode, keyDown: false)
    }

    private static func postAuxKey(keyCode: Int32, keyDown: Bool) {
        let flags = NSEvent.ModifierFlags(rawValue: keyDown ? 0xa00 : 0xb00)
        let data1 = Int((keyCode << 16) | ((keyDown ? 0xa : 0xb) << 8))
        guard let nsEvent = NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            subtype: 8,
            data1: data1,
            data2: -1
        ), let cgEvent = nsEvent.cgEvent else {
            return
        }
        cgEvent.post(tap: .cghidEventTap)
    }
}
