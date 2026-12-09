import Cocoa
import ApplicationServices

/// What the user is typing into, read through the Accessibility API.
struct AppContext {
    var appName = ""
    var bundleID = ""
    var fieldText = ""
    var selectedText = ""

    static func capture() -> AppContext {
        var c = AppContext()
        if let app = NSWorkspace.shared.frontmostApplication {
            c.appName = app.localizedName ?? ""
            c.bundleID = app.bundleIdentifier ?? ""
        }
        let sys = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let el = focused, CFGetTypeID(el) == AXUIElementGetTypeID() else { return c }
        let element = el as! AXUIElement
        c.fieldText = string(element, kAXValueAttribute)
        c.selectedText = string(element, kAXSelectedTextAttribute)
        // Keep only the tail of long documents: it is the part nearest the cursor.
        if c.fieldText.count > 2000 { c.fieldText = String(c.fieldText.suffix(2000)) }
        return c
    }

    private static func string(_ el: AXUIElement, _ attr: String) -> String {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return "" }
        return v as? String ?? ""
    }
}

/// Inserts text by putting it on the clipboard, pressing Cmd+V, then restoring the clipboard.
enum Paster {
    static func paste(_ text: String) {
        let pb = NSPasteboard.general
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
        }
        pb.clearContents()
        pb.setString(text, forType: .string)
        let changeAfterSet = pb.changeCount

        let src = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)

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
