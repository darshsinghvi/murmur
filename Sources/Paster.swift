import Cocoa
import ApplicationServices

/// Runs the leading-space check off the main thread. `result` is nil until it finishes.
final class SpaceCheck {
    private let lock = NSLock()
    private var value: Bool?
    private var started = Date()
    private var finished: Date?

    func begin() {
        started = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            let v = Paster.needsLeadingSpace()
            self.lock.lock(); self.value = v; self.finished = Date(); self.lock.unlock()
        }
    }
    var result: Bool? { lock.lock(); defer { lock.unlock() }; return value }
    /// How long the check took, or nil if still running.
    var duration: TimeInterval? { lock.lock(); defer { lock.unlock() }; return finished.map { $0.timeIntervalSince(started) } }
}

/// Appends one line per dictation to ~/.murmur/timing.log, to find where delay comes from.
enum Timing {
    static let url = Config.dir.appendingPathComponent("timing.log")
    static func log(app: String, spoke: TimeInterval, recognize: TimeInterval, total: TimeInterval,
                    space: Bool?, spaceCheck: TimeInterval?) {
        let f = ISO8601DateFormatter()
        let sc = spaceCheck.map { String(format: "%.0fms", $0 * 1000) } ?? "unfinished"
        let line = String(format: "%@ app=%@ spoke=%.1fs recognize=%.0fms total=%.0fms space=%@ spaceCheck=%@\n",
                          f.string(from: Date()), app.replacingOccurrences(of: " ", with: "_"),
                          spoke, recognize * 1000, total * 1000, space.map { "\($0)" } ?? "skipped", sc)
        guard let data = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        else { try? data.write(to: url) }
    }
}

/// Types text at the cursor of whatever field is focused.
enum Paster {
    /// Tag on events Murmur posts, so its own hotkey monitor ignores them.
    static let marker: Int64 = 0x4D55524D

    /// True when the character before the cursor is not whitespace (so we need a leading space).
    /// Reads only that one character, with a short timeout: some apps (Chrome, Slack, Docs)
    /// answer Accessibility queries slowly, and reading the whole field can take seconds.
    static func needsLeadingSpace() -> Bool {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.15)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let el = focused, CFGetTypeID(el) == AXUIElementGetTypeID() else { return false }
        let element = el as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.15)
        var range: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success,
              let r = range, CFGetTypeID(r) == AXValueGetTypeID() else { return false }
        var cf = CFRange()
        guard AXValueGetValue(r as! AXValue, .cfRange, &cf), cf.location > 0 else { return false }
        var prevRange = CFRange(location: cf.location - 1, length: 1)
        guard let axRange = AXValueCreate(.cfRange, &prevRange) else { return false }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                         axRange, &out) == .success,
              let prev = out as? String else { return false }
        return prev.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
    }

    /// Puts text on the clipboard, presses Cmd+V, then restores the clipboard.
    static func paste(_ text: String) {
        let pb = NSPasteboard.general
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
        }
        pb.clearContents()
        pb.setString(text, forType: .string)
        let changeAfterSet = pb.changeCount

        let src = CGEventSource(stateID: .hidSystemState)
        for isDown in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: isDown)
            e?.flags = .maskCommand
            e?.setIntegerValueField(.eventSourceUserData, value: marker)
            e?.post(tap: .cghidEventTap)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            // Do not clobber something the user copied in the meantime.
            guard pb.changeCount == changeAfterSet else { return }
            pb.clearContents()
            let items: [NSPasteboardItem] = saved.map { pairs in
                let it = NSPasteboardItem()
                for (t, d) in pairs { it.setData(d, forType: t) }
                return it
            }
            if !items.isEmpty { pb.writeObjects(items) }
        }
    }
}
