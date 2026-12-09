import Cocoa

/// Global hotkey via a CGEventTap (needs Accessibility permission).
///  - Hold hotkey: record, release to type what you said.
///  - Double-tap hotkey: lock recording on. Press it once more to type.
///  - Esc while recording: cancel.
///  - Hotkey used with another key while held (e.g. Cmd+C): ignored, normal shortcut.
final class HotkeyMonitor {
    enum Event { case start, lock, finish, cancel }

    var onEvent: ((Event) -> Void)?
    private var tap: CFMachPort?
    private var keyCode: Int64 = 54
    private var flag: CGEventFlags = .maskCommand

    private enum State { case idle, held(since: Date, secondTap: Bool), locked, stopping }
    private var state: State = .idle
    private var lastQuickTap = Date.distantPast

    /// Press shorter than this counts as a tap, not a hold.
    private let tapMax: TimeInterval = 0.3
    /// Max gap between the two taps of a double-tap.
    private let doubleTapGap: TimeInterval = 0.4

    func configure(_ name: String) {
        switch name {
        case "leftCommand": keyCode = 55; flag = .maskCommand
        case "rightOption": keyCode = 61; flag = .maskAlternate
        case "fn": keyCode = 63; flag = .maskSecondaryFn
        default: keyCode = 54; flag = .maskCommand
        }
    }

    func reset() { state = .idle }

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
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown {
            switch state {
            case .held:
                state = .idle
                lastQuickTap = .distantPast
                emit(.cancel)
                if code == 53 { return nil } // swallow the Esc that cancelled
                // Any other key: the user is pressing a shortcut, let it through.
            case .locked where code == 53:
                state = .idle
                emit(.cancel)
                return nil
            default:
                break
            }
        }
        return Unmanaged.passUnretained(event)
    }

    private func emit(_ e: Event) {
        DispatchQueue.main.async { self.onEvent?(e) }
    }
}
