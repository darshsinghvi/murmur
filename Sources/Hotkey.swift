import Cocoa

/// Global hotkey via a CGEventTap (needs Accessibility permission).
///  - Hold hotkey: push-to-talk, release to insert.
///  - Hotkey + Space: hands-free; press hotkey again to finish.
///  - Hotkey + Control held at press: command mode (edit the selected text).
///  - Esc while recording: cancel.
final class HotkeyMonitor {
    enum Event { case start(command: Bool), lockHandsFree, finish, cancel }

    var onEvent: ((Event) -> Void)?
    private var tap: CFMachPort?
    private var keyCode: Int64 = 63
    private var flag: CGEventFlags = .maskSecondaryFn
    private var held = false
    private var active = false
    private var handsFree = false
    private var pressedAt = Date()

    func configure(_ name: String) {
        switch name {
        case "rightOption": keyCode = 61; flag = .maskAlternate
        case "rightCommand": keyCode = 54; flag = .maskCommand
        default: keyCode = 63; flag = .maskSecondaryFn
        }
    }

    /// Recording ended from outside (e.g. error). Reset state.
    func reset() { active = false; handsFree = false }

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
        let code = event.getIntegerValueField(.keyboardEventKeycode)

        if type == .flagsChanged, code == keyCode {
            let down = event.flags.contains(flag)
            if down && !held {
                held = true
                pressedAt = Date()
                if active && handsFree {
                    active = false; handsFree = false
                    emit(.finish)
                } else if !active {
                    active = true
                    emit(.start(command: event.flags.contains(.maskControl)))
                }
            } else if !down && held {
                held = false
                if active && !handsFree {
                    active = false
                    // A quick tap is almost always accidental.
                    emit(Date().timeIntervalSince(pressedAt) < 0.25 ? .cancel : .finish)
                }
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown, active {
            if code == 53 { // Esc
                active = false; handsFree = false
                emit(.cancel)
                return nil
            }
            if held && code == 49 && !handsFree { // Space
                handsFree = true
                emit(.lockHandsFree)
                return nil
            }
            if held && !handsFree {
                // Hotkey used as a modifier for some other shortcut: get out of the way.
                active = false
                emit(.cancel)
            }
        }
        return Unmanaged.passUnretained(event)
    }

    private func emit(_ e: Event) {
        DispatchQueue.main.async { self.onEvent?(e) }
    }
}
