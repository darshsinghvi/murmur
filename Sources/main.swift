import Cocoa
import AVFoundation
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var config = Config.load()
    private let transcriber = Transcriber()
    private let hotkey = HotkeyMonitor()
    private let overlay = Overlay()
    private let updater = Updater()
    private var statusItem: NSStatusItem!
    private var statusLine: NSMenuItem!
    private var keyMenu: NSMenuItem!
    private var ready = false
    private var lastText = ""
    private var spaceCheck = SpaceCheck()
    private var releasedAt = Date()
    private var startedAt = Date()
    private var appName = ""
    /// Overlay and start sound wait until the key is clearly held, so ⌘C and friends stay silent.
    private var showTimer: DispatchWorkItem?
    private lazy var sounds: [String: NSSound] = ["Tink": NSSound(named: "Tink"), "Pop": NSSound(named: "Pop")]
        .compactMapValues { $0 }

    func applicationDidFinishLaunching(_ note: Notification) {
        buildMenu()
        transcriber.onLevel = { [weak self] l in
            DispatchQueue.main.async {
                self?.overlay.state.push(l)
                self?.overlay.keepVisible()
            }
        }
        hotkey.onEvent = { [weak self] e in self?.on(e) }
        transcriber.onError = { [weak self] err in
            self?.showTimer?.cancel()
            self?.hotkey.reset()
            self?.overlay.flash("Mic error: \(err.localizedDescription)")
        }
        hotkey.configure(config.hotkey)

        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        startHotkey()

        setStatus("Loading speech model…")
        Task { await prepareModel() }

        updater.enabled = config.autoUpdate
        updater.isBusy = { [weak self] in
            guard let self else { return false }
            if case .hidden = self.overlay.state.phase { return self.transcriber.isRunning }
            return true
        }
        updater.onStatus = { [weak self] msg in self?.overlay.flash(msg) }
        updater.start()
    }

    private func startHotkey() {
        if hotkey.start() { return }
        setStatus("Grant Accessibility in System Settings")
        // Poll until the user grants permission.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.startHotkey() }
    }

    @MainActor private func prepareModel() async {
        transcriber.avoidBluetoothMic = config.avoidBluetoothMic
        do {
            try await transcriber.prepare(localeID: config.locale, contextualWords: config.dictionary)
            ready = true
            setStatus("Ready: hold \(hotkeyName) and talk")
        } catch {
            setStatus("Speech error: \(error.localizedDescription)")
        }
    }

    private var hotkeyName: String { HotkeyMonitor.name(for: HotkeyMonitor.code(for: config.hotkey)) }

    // MARK: Flow

    private func on(_ e: HotkeyMonitor.Event) {
        switch e {
        case .start:
            guard ready else { overlay.flash("Speech model still loading"); hotkey.reset(); return }
            startedAt = Date()
            appName = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
            // Look at the cursor now, in the background, so it costs nothing after release.
            spaceCheck = SpaceCheck()
            spaceCheck.begin()
            do {
                try transcriber.start()
            } catch {
                hotkey.reset()
                overlay.flash(error.localizedDescription)
                return
            }
            let work = DispatchWorkItem { [weak self] in
                self?.sound("Tink")
                self?.overlay.show(.listening)
            }
            showTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
        case .lock:
            showTimer?.cancel()
            sound("Tink")
            overlay.state.locked = true
            overlay.show(.listening)
        case .cancel:
            showTimer?.cancel()
            transcriber.cancel()
            overlay.hide()
        case .finish:
            showTimer?.cancel()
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
        let recognized = Date()
        guard !text.isEmpty else { overlay.flash("Didn't catch that"); return }
        // Never let a slow app hold up the text: take the answer if it is in, else skip the space.
        let space = spaceCheck.result
        if space == true { text = " " + text }
        overlay.hide()
        Paster.paste(text)
        lastText = text
        let total = Date().timeIntervalSince(releasedAt)
        setStatus(String(format: "Ready. Last: %.2fs from release to text", total))
        Timing.log(app: appName, spoke: releasedAt.timeIntervalSince(startedAt),
                   recognize: recognized.timeIntervalSince(releasedAt), total: total,
                   space: space, spaceCheck: spaceCheck.duration)
    }

    // MARK: Menu

    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Murmur")
        let m = NSMenu()
        statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        m.addItem(statusLine)
        m.addItem(.separator())
        keyMenu = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        keyMenu.submenu = NSMenu()
        m.addItem(keyMenu)
        refreshKeyMenu()
        m.addItem(item("Paste last dictation", #selector(pasteLast)))
        m.addItem(item("Check for updates (v\(updater.currentVersion))", #selector(checkUpdates)))
        m.addItem(item("Open settings file", #selector(openConfig)))
        m.addItem(item("Reload settings", #selector(reloadConfig)))
        m.addItem(.separator())
        m.addItem(item("Quit Murmur", #selector(quit), key: "q"))
        statusItem.menu = m
    }

    private static let keyPresets: [(String, String)] = [
        ("rightCommand", "Right ⌘ Command"), ("leftCommand", "Left ⌘ Command"),
        ("rightOption", "Right ⌥ Option"), ("leftOption", "Left ⌥ Option"),
        ("rightControl", "Right ⌃ Control"), ("rightShift", "Right ⇧ Shift"), ("fn", "fn / 🌐"),
    ]

    private func refreshKeyMenu() {
        let current = HotkeyMonitor.setting(for: HotkeyMonitor.code(for: config.hotkey))
        keyMenu.title = "Dictation key: \(hotkeyName)"
        let sub = keyMenu.submenu!
        sub.removeAllItems()
        for (setting, title) in Self.keyPresets {
            let i = item(title, #selector(pickPreset(_:)))
            i.representedObject = setting
            i.state = setting == current ? .on : .off
            sub.addItem(i)
        }
        if !Self.keyPresets.contains(where: { $0.0 == current }) {
            let i = NSMenuItem(title: hotkeyName, action: nil, keyEquivalent: "")
            i.state = .on
            sub.addItem(i)
        }
        sub.addItem(.separator())
        sub.addItem(item("Record a key…", #selector(recordKey)))
    }

    private func setHotkey(_ setting: String) {
        config.hotkey = setting
        config.save()
        hotkey.configure(setting)
        refreshKeyMenu()
        if ready { setStatus("Ready: hold \(hotkeyName) and talk") }
        overlay.flash("Dictation key: \(hotkeyName)")
    }

    @objc private func pickPreset(_ sender: NSMenuItem) {
        if let s = sender.representedObject as? String { setHotkey(s) }
    }

    @objc private func recordKey() {
        overlay.show(.message("Press the key to use for dictation (Esc to cancel)"))
        hotkey.recordNextKey { [weak self] code in
            guard let self else { return }
            if let code { self.setHotkey(HotkeyMonitor.setting(for: code)) } else { self.overlay.flash("Kept \(self.hotkeyName)") }
        }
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

    @objc private func checkUpdates() { updater.check(manual: true) }
    @objc private func pasteLast() { if !lastText.isEmpty { Paster.paste(lastText) } }
    @objc private func openConfig() { NSWorkspace.shared.open(Config.url) }
    @objc private func reloadConfig() {
        config = Config.load()
        updater.enabled = config.autoUpdate
        hotkey.configure(config.hotkey)
        refreshKeyMenu()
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
