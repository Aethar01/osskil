import AppKit
import Carbon.HIToolbox
import Foundation

public struct HotkeyConfiguration: Equatable, Sendable {
    public var holdKey: HoldKeyOption
    public var toggleEnabled: Bool
    public var toggleShortcut: ShortcutCombo

    public init(
        holdKey: HoldKeyOption,
        toggleEnabled: Bool,
        toggleShortcut: ShortcutCombo
    ) {
        self.holdKey = holdKey
        self.toggleEnabled = toggleEnabled
        self.toggleShortcut = toggleShortcut
    }
}

public enum HotkeyEvent: Sendable {
    case holdModifierChanged(isDown: Bool)
    case otherKeyOrModifierPressed
    case toggleTriggered
    case escapePressed
}

/// Global keyboard event tap (`CGEventTap`) driving hold-to-talk modifier detection,
/// chord cancellation, hands-free toggle shortcut, and Escape cancellation.
@MainActor
public final class HotkeyMonitor {
    public var onEvent: ((HotkeyEvent) -> Void)?
    public var onKeystroke: ((KeystrokeEvent) -> Void)?
    public var isDictationActive: () -> Bool = { false }
    public var shouldTrackKeystrokes: () -> Bool = { false }
    public var isPaused: Bool = false

    private var config: HotkeyConfiguration
    private nonisolated(unsafe) var eventTap: CFMachPort?
    private nonisolated(unsafe) var runLoopSource: CFRunLoopSource?

    public var isRunning: Bool { eventTap != nil }

    public init(config: HotkeyConfiguration) {
        self.config = config
    }

    deinit {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    public func updateConfiguration(_ newConfig: HotkeyConfiguration) {
        self.config = newConfig
    }

    @discardableResult
    public func start() -> Bool {
        if eventTap != nil { return true }

        let mask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.keyDown.rawValue)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { proxy, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()
                let userData = event.getIntegerValueField(.eventSourceUserData)
                let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                let flags = event.flags
                var unicodeChars = ""
                if type == .keyDown && userData != TextInjector.syntheticEventTag {
                    var length = 0
                    var buffer = [UniChar](repeating: 0, count: 8)
                    event.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &length, unicodeString: &buffer)
                    if length > 0 {
                        unicodeChars = String(utf16CodeUnits: buffer, count: length)
                    }
                }
                let shouldConsume = MainActor.assumeIsolated {
                    monitor.handleEvent(
                        type: type,
                        userData: userData,
                        keyCode: keyCode,
                        isRepeat: isRepeat,
                        flags: flags,
                        characters: unicodeChars
                    )
                }
                return shouldConsume ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        return true
    }

    public func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            eventTap = nil
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
    }

    @discardableResult
    public func restart() -> Bool {
        stop()
        return start()
    }

    /// Returns `true` if the event should be swallowed.
    private func handleEvent(
        type: CGEventType,
        userData: Int64,
        keyCode: UInt16,
        isRepeat: Bool,
        flags: CGEventFlags,
        characters: String
    ) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return false
        }

        if isPaused {
            return false
        }

        if userData == TextInjector.syntheticEventTag {
            return false
        }

        if type == .keyDown {
            // Escape cancels active dictation and is swallowed so it doesn't dismiss app UI.
            if keyCode == UInt16(kVK_Escape), !isRepeat, isDictationActive() {
                onEvent?(.escapePressed)
                return true
            }

            // Global hands-free toggle shortcut.
            if config.toggleEnabled, !isRepeat,
               keyCode == config.toggleShortcut.keyCode,
               flags.intersection(ShortcutCombo.relevantMask) == config.toggleShortcut.modifiers {
                onEvent?(.toggleTriggered)
                return true
            }

            // Any other keyDown while holding the hold-modifier cancels hold-to-talk (it's a chord).
            onEvent?(.otherKeyOrModifierPressed)

            if shouldTrackKeystrokes() {
                onKeystroke?(KeystrokeEvent(keyCode: keyCode, flags: flags, characters: characters))
            }
            return false
        }

        if type == .flagsChanged {
            guard let holdKeyCode = config.holdKey.keyCode else {
                return false
            }
            if keyCode != holdKeyCode {
                onEvent?(.otherKeyOrModifierPressed)
                return false
            }
            let isDown = flags.contains(config.holdKey.modifierMask)
            // If another modifier is already held alongside the hold key, treat as chord rather than solo hold.
            let otherModifiers = ShortcutCombo.relevantMask.subtracting(config.holdKey.modifierMask)
            if isDown && !flags.intersection(otherModifiers).isEmpty {
                onEvent?(.otherKeyOrModifierPressed)
                return false
            }
            onEvent?(.holdModifierChanged(isDown: isDown))
            return false
        }

        return false
    }
}
