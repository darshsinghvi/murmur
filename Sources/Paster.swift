import Cocoa
import ApplicationServices

/// Types text at the cursor of whatever field is focused.
enum Paster {
    /// Tag on events Murmur posts, so its own hotkey monitor ignores them.
    static let marker: Int64 = 0x4D55524D

    /// True when the character before the cursor is not whitespace (so we need a leading space).
    static func needsLeadingSpace() -> Bool {
        let sys = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let el = focused, CFGetTypeID(el) == AXUIElementGetTypeID() else { return false }
        let element = el as! AXUIElement
        var value: CFTypeRef?
        var range: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
              let text = value as? String,
              AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success,
              let r = range, CFGetTypeID(r) == AXValueGetTypeID() else { return false }
        var cf = CFRange()
        guard AXValueGetValue(r as! AXValue, .cfRange, &cf), cf.location > 0 else { return false }
        let ns = text as NSString
        guard cf.location <= ns.length else { return false }
        let prev = ns.substring(with: NSRange(location: cf.location - 1, length: 1))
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
