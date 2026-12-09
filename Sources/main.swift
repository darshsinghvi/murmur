import Cocoa
import AVFoundation
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var config = Config.load()
    private let transcriber = Transcriber()
    private let hotkey = HotkeyMonitor()
    private let overlay = Overlay()
    private var statusItem: NSStatusItem!
    private var statusLine: NSMenuItem!
    private var ready = false
    private var lastText = ""
    private var leadingSpace: Task<Bool, Never>?
    private var releasedAt = Date()
    private lazy var sounds: [String: NSSound] = ["Tink": NSSound(named: "Tink"), "Pop": NSSound(named: "Pop")]
        .compactMapValues { $0 }

    func applicationDidFinishLaunching(_ note: Notification) {
        buildMenu()
        transcriber.onLevel = { [weak self] l in DispatchQueue.main.async { self?.overlay.state.push(l) } }
        hotkey.onEvent = { [weak self] e in self?.on(e) }
        hotkey.configure(config.hotkey)

        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        startHotkey()

        setStatus("Loading speech model…")
        Task { await prepareModel() }
    }

    private func startHotkey() {
        if hotkey.start() { return }
        setStatus("Grant Accessibility in System Settings")
        // Poll until the user grants permission.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.startHotkey() }
    }

    @MainActor private func prepareModel() async {
        do {
            try await transcriber.prepare(localeID: config.locale, contextualWords: config.dictionary)
            ready = true
            setStatus("Ready: hold \(hotkeyName) and talk")
        } catch {
            setStatus("Speech error: \(error.localizedDescription)")
        }
    }

    private var hotkeyName: String {
        switch config.hotkey {
        case "leftCommand": return "left ⌘"
        case "rightOption": return "right ⌥"
        case "fn": return "fn"
        default: return "right ⌘"
        }
    }

    // MARK: Flow

    private func on(_ e: HotkeyMonitor.Event) {
        switch e {
        case .start:
            guard ready else { overlay.flash("Speech model still loading"); hotkey.reset(); return }
            // Look at the cursor now, in the background, so it costs nothing after release.
            leadingSpace = Task.detached(priority: .userInitiated) { Paster.needsLeadingSpace() }
            do {
                try transcriber.start()
                sound("Tink")
                overlay.show(.listening)
            } catch {
                hotkey.reset()
                overlay.flash(error.localizedDescription)
            }
        case .cancel:
            transcriber.cancel()
            overlay.hide()
        case .finish:
            releasedAt = Date()
            sound("Pop")
            overlay.show(.working)
            Task { @MainActor in await finish() }
        }
    }

    @MainActor private func finish() async {
        var text: String
        do { text = try await transcriber.finish() } catch {
            overlay.flash("Transcription failed"); return
        }
        guard !text.isEmpty else { overlay.flash("Didn't catch that"); return }
        if await leadingSpace?.value == true { text = " " + text }
        overlay.hide()
        Paster.paste(text)
        lastText = text
        setStatus(String(format: "Ready. Last: %.2fs from release to text", Date().timeIntervalSince(releasedAt)))
    }

    // MARK: Menu

    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Murmur")
        let m = NSMenu()
        statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        m.addItem(statusLine)
        m.addItem(.separator())
        m.addItem(item("Paste last dictation", #selector(pasteLast)))
        m.addItem(item("Open settings file", #selector(openConfig)))
        m.addItem(item("Reload settings", #selector(reloadConfig)))
        m.addItem(.separator())
        m.addItem(item("Quit Murmur", #selector(quit), key: "q"))
        statusItem.menu = m
    }

    private func item(_ title: String, _ sel: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        return i
    }

    private func setStatus(_ s: String) {
        DispatchQueue.main.async { self.statusLine.title = s }
    }

    private func sound(_ name: String) {
        guard config.playSounds else { return }
        guard let s = sounds[name] else { return }
        s.stop()
        s.play()
    }

    @objc private func pasteLast() { if !lastText.isEmpty { Paster.paste(lastText) } }
    @objc private func openConfig() { NSWorkspace.shared.open(Config.url) }
    @objc private func reloadConfig() {
        config = Config.load()
        hotkey.configure(config.hotkey)
        ready = false
        setStatus("Reloading…")
        Task { await prepareModel() }
    }
    @objc private func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
