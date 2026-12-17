import CoreAudio
import Foundation

public struct AudioInputDevice: Identifiable, Hashable, Sendable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String

    public init(id: AudioDeviceID, uid: String, name: String) {
        self.id = id
        self.uid = uid
        self.name = name
    }
}

/// Enumerates macOS CoreAudio input devices and resolves the user's preferred mic
/// (with automatic clamshell fallback when a MacBook built-in mic is selected and lid is closed).
public enum AudioDeviceManager {
    public static func listInputDevices() -> [AudioInputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }

        return deviceIDs.compactMap { id -> AudioInputDevice? in
            guard isDeviceAlive(id),
                  !isDeviceHidden(id),
                  inputChannelCount(for: id) > 0,
                  let name = stringProperty(kAudioDevicePropertyDeviceNameCFString, for: id),
                  let uid = stringProperty(kAudioDevicePropertyDeviceUID, for: id),
                  !isInternalAggregateDevice(name: name, uid: uid)
            else {
                return nil
            }
            return AudioInputDevice(id: id, uid: uid, name: name)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func defaultInputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else {
            return nil
        }
        return deviceID
    }

    /// Resolves the preferred input device UID (matching `AVCaptureDevice.uniqueID`).
    /// Returns `nil` to indicate using the system default microphone.
    public static func resolveDeviceUID(
        preferredName: String,
        fallbackOnClamshell: Bool
    ) -> String? {
        if preferredName.isEmpty || preferredName == "default" {
            return nil
        }
        if fallbackOnClamshell && preferredName.hasPrefix("MacBook") && ClamshellMonitor.isLidClosed() {
            return nil
        }
        let devices = listInputDevices()
        if let exact = devices.first(where: { $0.name == preferredName }) {
            return exact.uid
        }
        if let partial = devices.first(where: { $0.name.localizedCaseInsensitiveContains(preferredName) }) {
            return partial.uid
        }
        return nil
    }

    /// Resolves the CoreAudio `AudioDeviceID` to capture from.
    /// Returns `nil` to indicate using the system default input device.
    public static func resolveDeviceID(
        preferredName: String,
        fallbackOnClamshell: Bool
    ) -> AudioDeviceID? {
        if preferredName.isEmpty || preferredName == "default" {
            return nil
        }
        if fallbackOnClamshell && preferredName.hasPrefix("MacBook") && ClamshellMonitor.isLidClosed() {
            return nil
        }
        let devices = listInputDevices()
        if let exact = devices.first(where: { $0.name == preferredName }) {
            return exact.id
        }
        if let partial = devices.first(where: { $0.name.localizedCaseInsensitiveContains(preferredName) }) {
            return partial.id
        }
        return nil
    }

    private static func isDeviceAlive(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var alive: UInt32 = 1
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &alive) == noErr else {
            return true
        }
        return alive != 0
    }

    private static func isDeviceHidden(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIsHidden,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var hidden: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &hidden) == noErr else {
            return false
        }
        return hidden != 0
    }

    /// Filters out transient CoreAudio aggregate devices (e.g. `CADefaultDeviceAggregate-48925-3`)
    /// created automatically by AVAudioEngine / VoiceProcessingIO.
    private static func isInternalAggregateDevice(name: String, uid: String) -> Bool {
        let internalPrefixes = [
            "CADefaultDeviceAggregate",
            "VPIOAggregate",
            "com.apple.audio.CoreAudio.Aggregate",
        ]
        return internalPrefixes.contains { prefix in
            name.hasPrefix(prefix) || uid.hasPrefix(prefix)
        }
    }

    private static func inputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return 0
        }

        let bufferListPointer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { bufferListPointer.deallocate() }

        guard AudioObjectGetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            &dataSize,
            bufferListPointer
        ) == noErr else {
            return 0
        }

        let audioBufferList = UnsafeMutableAudioBufferListPointer(
            bufferListPointer.assumingMemoryBound(to: AudioBufferList.self)
        )
        return audioBufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(_ selector: AudioObjectPropertySelector, for deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfStr) == noErr,
              let value = cfStr?.takeRetainedValue() else {
            return nil
        }
        return value as String
    }
}

/// Watches CoreAudio for microphone connect/disconnect and default input changes.
@MainActor
public final class AudioDeviceWatcher {
    private let onChange: @MainActor () -> Void
    private nonisolated(unsafe) var devicesListener: AudioObjectPropertyListenerBlock?
    private nonisolated(unsafe) var defaultListener: AudioObjectPropertyListenerBlock?

    public init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        start()
    }

    deinit {
        let systemObj = AudioObjectID(kAudioObjectSystemObject)
        if let block = devicesListener {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObj, &addr, DispatchQueue.main, block)
        }
        if let block = defaultListener {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObj, &addr, DispatchQueue.main, block)
        }
    }

    private func start() {
        let systemObj = AudioObjectID(kAudioObjectSystemObject)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.onChange()
            }
        }

        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectAddPropertyListenerBlock(systemObj, &devicesAddr, DispatchQueue.main, block) == noErr {
            devicesListener = block
        }

        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectAddPropertyListenerBlock(systemObj, &defaultAddr, DispatchQueue.main, block) == noErr {
            defaultListener = block
        }
    }
}
