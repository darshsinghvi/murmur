import Cocoa

/// Global hotkey via a CGEventTap (needs Accessibility permission).
///  - Hold hotkey: record, release to type what you said.
///  - Esc while recording: cancel.
///  - Hotkey used with another key (e.g. Cmd+C): ignored, normal shortcut.
final class HotkeyMonitor {
    enum Event { case start, finish, cancel }

    var onEvent: ((Event) -> Void)?
    private var tap: CFMachPort?
    private var keyCode: Int64 = 54
    private var flag: CGEventFlags = .maskCommand
    private var active = false
    private var pressedAt = Date()

    func configure(_ name: String) {
        switch name {
        case "leftCommand": keyCode = 55; flag = .maskCommand
        case "rightOption": keyCode = 61; flag = .maskAlternate
        case "fn": keyCode = 63; flag = .maskSecondaryFn
        default: keyCode = 54; flag = .maskCommand
        }
    }

    func reset() { active = false }

    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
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

        if type == .flagsChanged, code == keyCode {
            let down = event.flags.contains(flag)
            if down && !active {
                active = true
                pressedAt = Date()
                emit(.start)
            } else if !down && active {
                active = false
                // A quick tap is almost always accidental.
                emit(Date().timeIntervalSince(pressedAt) < 0.3 ? .cancel : .finish)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown, active {
            active = false
            emit(.cancel)
            if code == 53 { return nil } // swallow the Esc that cancelled
            // Any other key: the user is pressing a shortcut, let it through.
        }
        return Unmanaged.passUnretained(event)
    }

    private func emit(_ e: Event) {
        DispatchQueue.main.async { self.onEvent?(e) }
    }
}
