import AppKit
import Carbon.HIToolbox
import Foundation
import os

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

/// Owns the event tap on a dedicated thread. macOS holds every keystroke until the tap callback
/// returns, so it only decides whether to swallow the key and leaves the work to the main thread.
/// Otherwise a slow microphone start would freeze typing system-wide, and macOS could disable the
/// tap and lose the key release that ends a recording.
private final class EventTap: @unchecked Sendable {
    typealias Handler = @Sendable (HotkeyEvent?, KeystrokeEvent?, TimeInterval) -> Void

    private struct State {
        var config: HotkeyConfiguration
        var isPaused = false
        var isDictationActive = false
        var tap: CFMachPort?
        var runLoop: CFRunLoop?
        /// Key whose press was swallowed, so its auto-repeats are too.
        var swallowedKey: UInt16?
    }

    private let state: OSAllocatedUnfairLock<State>
    private let handler: Handler

    init(config: HotkeyConfiguration, handler: @escaping Handler) {
        state = OSAllocatedUnfairLock(uncheckedState: State(config: config))
        self.handler = handler
    }

    var isRunning: Bool { state.withLockUnchecked { $0.tap != nil } }

    func setConfig(_ config: HotkeyConfiguration) { state.withLockUnchecked { $0.config = config } }
    func setPaused(_ paused: Bool) { state.withLockUnchecked { $0.isPaused = paused } }
    func setDictationActive(_ active: Bool) { state.withLockUnchecked { $0.isDictationActive = active } }

    func start() -> Bool {
        if isRunning { return true }

        let mask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.keyDown.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let owner = Unmanaged<EventTap>.fromOpaque(userInfo).takeUnretainedValue()
                return owner.handle(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            return false
        }

        state.withLockUnchecked { $0.tap = tap }

        // The thread keeps `self` alive for as long as callbacks can arrive.
        nonisolated(unsafe) let runLoopSource = source
        nonisolated(unsafe) let port = tap
        let thread = Thread { [self] in
            let runLoop = CFRunLoopGetCurrent()!
            CFRunLoopAddSource(runLoop, runLoopSource, .commonModes)
            state.withLockUnchecked { if $0.tap === port { $0.runLoop = runLoop } }
            CGEvent.tapEnable(tap: port, enable: true)
            while CFMachPortIsValid(port) {
                CFRunLoopRunInMode(.defaultMode, 60, false)
            }
        }
        thread.name = "com.osskil.hotkeys"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    func stop() {
        let (tap, runLoop) = state.withLockUnchecked { state in
            defer { state.tap = nil; state.runLoop = nil }
            return (state.tap, state.runLoop)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoop { CFRunLoopStop(runLoop) }
    }

    /// Returns `true` if the event should be swallowed.
    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let (tap, config) = state.withLockUnchecked { ($0.tap, $0.config) }
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            // The release of the hold key may have been missed while the tap was off.
            if config.holdKey != .none,
               !CGEventSource.flagsState(.hidSystemState).contains(config.holdKey.modifierMask) {
                handler(.holdModifierChanged(isDown: false), nil, now)
            }
            return false
        }

        guard event.getIntegerValueField(.eventSourceUserData) != TextInjector.syntheticEventTag else {
            return false
        }
        let snapshot = state.withLockUnchecked { $0 }
        if snapshot.isPaused { return false }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let config = snapshot.config

        if type == .keyDown {
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
                if keyCode == snapshot.swallowedKey { return true }
            } else {
                // Escape cancels active dictation and is swallowed so it doesn't dismiss app UI.
                let isEscape = keyCode == UInt16(kVK_Escape) && snapshot.isDictationActive
                let isToggle = config.toggleEnabled
                    && keyCode == config.toggleShortcut.keyCode
                    && flags.intersection(ShortcutCombo.relevantMask) == config.toggleShortcut.modifiers
                let swallow = isEscape || isToggle
                state.withLockUnchecked { $0.swallowedKey = swallow ? keyCode : nil }
                if swallow {
                    handler(isEscape ? .escapePressed : .toggleTriggered, nil, now)
                    return true
                }
            }

            var length = 0
            var buffer = [UniChar](repeating: 0, count: 8)
            event.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &length, unicodeString: &buffer)
            let characters = String(utf16CodeUnits: buffer, count: min(length, buffer.count))

            // Any other keyDown while holding the hold-modifier cancels hold-to-talk (it's a chord).
            handler(
                .otherKeyOrModifierPressed,
                KeystrokeEvent(keyCode: keyCode, flags: flags, characters: characters),
                now
            )
            return false
        }

        if type == .flagsChanged, let holdKeyCode = config.holdKey.keyCode {
            let isDown = flags.contains(config.holdKey.modifierMask)
            // If another modifier is already held alongside the hold key, treat as chord rather than solo hold.
            let otherModifiers = ShortcutCombo.relevantMask.subtracting(config.holdKey.modifierMask)
            if keyCode != holdKeyCode || (isDown && !flags.intersection(otherModifiers).isEmpty) {
                handler(.otherKeyOrModifierPressed, nil, now)
            } else {
                handler(.holdModifierChanged(isDown: isDown), nil, now)
            }
        }
        return false
    }
}

/// Global keyboard monitor driving hold-to-talk modifier detection, chord cancellation,
/// hands-free toggle shortcut, and Escape cancellation. Callbacks arrive on the main thread, in order.
@MainActor
public final class HotkeyMonitor {
    /// The time is when the key was pressed (system uptime), not when the callback runs.
    public var onEvent: ((HotkeyEvent, TimeInterval) -> Void)?
    public var onKeystroke: ((KeystrokeEvent) -> Void)?
    public var isPaused: Bool = false {
        didSet { tap.setPaused(isPaused) }
    }

    private var tap: EventTap!

    public var isRunning: Bool { tap.isRunning }

    public init(config: HotkeyConfiguration) {
        tap = EventTap(config: config) { [weak self] event, keystroke, time in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let event { self.onEvent?(event, time) }
                    if let keystroke { self.onKeystroke?(keystroke) }
                }
            }
        }
    }

    deinit {
        tap.stop()
    }

    public func updateConfiguration(_ newConfig: HotkeyConfiguration) {
        tap.setConfig(newConfig)
    }

    /// While active, Escape is swallowed and reported as a cancellation.
    public func setDictationActive(_ active: Bool) {
        tap.setDictationActive(active)
    }

    @discardableResult
    public func start() -> Bool {
        tap.start()
    }

    public func stop() {
        tap.stop()
    }

    @discardableResult
    public func restart() -> Bool {
        stop()
        return start()
    }
}
