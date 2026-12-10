import Carbon
import Cocoa

/// Global hotkey via a CGEventTap (needs Accessibility permission).
///  - Hold hotkey: record, release to type what you said.
///  - Double-tap hotkey: lock recording on. Press it once more to type.
///  - Esc while recording: cancel.
///  - Hotkey used with another key while held (e.g. Cmd+C): ignored, normal shortcut.
///
/// The hotkey can be a modifier (right ⌘, fn, ...) or any ordinary key (F5, §, ...).
/// An ordinary key is swallowed so it does not also type.
final class HotkeyMonitor {
    enum Event { case start, lock, finish, cancel }

    var onEvent: ((Event) -> Void)?
    /// Set while waiting for the user to press a new hotkey. Called on the main thread
    /// with the key code, or nil if the user pressed Esc.
    private var onRecorded: ((Int64?) -> Void)?
    private var tap: CFMachPort?
    private var keyCode: Int64 = 54

    /// Modifier key codes and the flag each one sets.
    static let modifiers: [Int64: CGEventFlags] = [
        54: .maskCommand, 55: .maskCommand, 56: .maskShift, 60: .maskShift,
        58: .maskAlternate, 61: .maskAlternate, 59: .maskControl, 62: .maskControl, 63: .maskSecondaryFn,
    ]
    private static let presets: [String: Int64] = [
        "rightCommand": 54, "leftCommand": 55, "rightOption": 61, "leftOption": 58,
        "rightControl": 62, "rightShift": 60, "fn": 63,
    ]
    private static let escape: Int64 = 53, capsLock: Int64 = 57

    private enum State { case idle, held(since: Date, secondTap: Bool), locked, stopping }
    private var state: State = .idle
    private var lastQuickTap = Date.distantPast

    /// Press shorter than this counts as a tap, not a hold.
    private let tapMax: TimeInterval = 0.3
    /// Max gap between the two taps of a double-tap.
    private let doubleTapGap: TimeInterval = 0.4

    /// Key code for a config value: a preset name ("rightCommand") or "keycode:96".
    static func code(for setting: String) -> Int64 {
        if let c = presets[setting] { return c }
        if setting.hasPrefix("keycode:"), let c = Int64(setting.dropFirst(8)), c != escape, c != capsLock { return c }
        return 54
    }

    static func setting(for code: Int64) -> String {
        presets.first { $0.value == code }?.key ?? "keycode:\(code)"
    }

    /// Human name for a key code, e.g. "right ⌘", "F5", "§". Call on the main thread.
    static func name(for code: Int64) -> String {
        let fixed: [Int64: String] = [
            54: "right ⌘", 55: "left ⌘", 56: "left ⇧", 60: "right ⇧", 58: "left ⌥", 61: "right ⌥",
            59: "left ⌃", 62: "right ⌃", 63: "fn",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
            106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
            49: "Space", 36: "Return", 76: "Enter", 48: "Tab", 51: "Delete", 117: "Forward Delete",
            115: "Home", 119: "End", 116: "Page Up", 121: "Page Down", 71: "Clear",
            123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        if let n = fixed[code] { return n }
        return typedCharacter(for: code).map { $0.uppercased() } ?? "key \(code)"
    }

    /// The character the key types on the current keyboard layout.
    private static func typedCharacter(for code: Int64) -> String? {
        guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var len = 0
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &len, &chars)
        }
        guard status == noErr, len > 0 else { return nil }
        let s = String(utf16CodeUnits: chars, count: len).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    func configure(_ setting: String) {
        keyCode = Self.code(for: setting)
        state = .idle
    }

    /// The next key the user presses becomes the result (Esc gives nil). That key press is swallowed.
    func recordNextKey(_ done: @escaping (Int64?) -> Void) {
        state = .idle
        onRecorded = done
    }

    func reset() { state = .idle }

    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
        let ref = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: CGEventMask(mask), callback: { _, type, event, ref in
            let me = Unmanaged<HotkeyMonitor>.fromOpaque(ref!).takeUnretainedValue()
            return me.handle(type, event)
        }, userInfo: ref) else { return false }
        tap = t
        let src = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        // Ignore the Cmd+V that Murmur itself posts.
        if event.getIntegerValueField(.eventSourceUserData) == Paster.marker {
            return Unmanaged.passUnretained(event)
        }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let pass = Unmanaged.passUnretained(event)

        if let done = onRecorded {
            var picked: Int64??
            if type == .flagsChanged, let f = Self.modifiers[code], event.flags.contains(f) {
                picked = .some(code)
            } else if type == .keyDown, code != Self.capsLock {
                picked = .some(code == Self.escape ? nil : code)
            }
            guard let result = picked else { return pass }
            onRecorded = nil
            DispatchQueue.main.async { done(result) }
            return nil
        }

        if let flag = Self.modifiers[keyCode] {
            if type == .flagsChanged, code == keyCode {
                press(down: event.flags.contains(flag))
                return pass
            }
        } else if code == keyCode && (type == .keyDown || type == .keyUp) {
            // Ordinary key as hotkey: swallow it so it does not type.
            if type == .keyUp {
                if case .idle = state { return pass }
                press(down: false)
                return nil
            }
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return nil }
            // With ⌘/⌥/⌃ held it is somebody's shortcut: leave it alone.
            if case .idle = state, !event.flags.intersection([.maskCommand, .maskAlternate, .maskControl]).isEmpty {
                return pass
            }
            press(down: true)
            return nil
        }

        if type == .keyDown {
            switch state {
            case .held:
                state = .idle
                lastQuickTap = .distantPast
                emit(.cancel)
                if code == Self.escape { return nil } // swallow the Esc that cancelled
                // Any other key: the user is pressing a shortcut, let it through.
            case .locked where code == Self.escape:
                state = .idle
                emit(.cancel)
                return nil
            default:
                break
            }
        }
        return pass
    }

    private func press(down: Bool) {
        let now = Date()
        switch (state, down) {
        case (.idle, true):
            let second = now.timeIntervalSince(lastQuickTap) < doubleTapGap
            lastQuickTap = .distantPast
            state = .held(since: now, secondTap: second)
            emit(.start)
        case (.held(let since, let second), false):
            let quick = now.timeIntervalSince(since) < tapMax
            if second && quick {
                state = .locked
                emit(.lock)
            } else if quick {
                state = .idle
                lastQuickTap = now
                emit(.cancel)
            } else {
                state = .idle
                emit(.finish)
            }
        case (.locked, true):
            state = .stopping
            emit(.finish)
        case (.stopping, false):
            state = .idle
        default:
            break
        }
    }

    private func emit(_ e: Event) {
        DispatchQueue.main.async { self.onEvent?(e) }
    }
}
