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
    private var cleanupItem: NSMenuItem!
    private var ready = false
    private var commandMode = false
    private var context = AppContext()
    private var lastText = ""

    func applicationDidFinishLaunching(_ note: Notification) {
        buildMenu()
        transcriber.onLevel = { [weak self] l in DispatchQueue.main.async { self?.overlay.state.push(l) } }
        hotkey.onEvent = { [weak self] e in self?.on(e) }
        hotkey.configure(config.hotkey)

        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        let trusted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        startHotkey(retrying: !trusted)

        setStatus("Loading speech model…")
        Task { await prepareModel() }
    }

    private func startHotkey(retrying: Bool) {
        if hotkey.start() { return }
        setStatus("Grant Accessibility in System Settings")
        // Poll until the user grants permission.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.startHotkey(retrying: true) }
    }

    @MainActor private func prepareModel() async {
        do {
            try await transcriber.prepare(localeID: config.locale, contextualWords: config.dictionary)
            ready = true
            setStatus("Ready: hold \(hotkeyName) to dictate")
        } catch {
            setStatus("Speech error: \(error.localizedDescription)")
        }
    }

    private var hotkeyName: String {
        switch config.hotkey {
        case "rightOption": return "Right ⌥"
        case "rightCommand": return "Right ⌘"
        default: return "fn"
        }
    }

    // MARK: Flow

    private func on(_ e: HotkeyMonitor.Event) {
        switch e {
        case .start(let command):
            guard ready else { overlay.flash("Speech model still loading"); hotkey.reset(); return }
            commandMode = command
            context = AppContext.capture()
            do {
                try transcriber.start()
                sound("Tink")
                overlay.show(command ? .command : .listening)
            } catch {
                hotkey.reset()
                overlay.flash(error.localizedDescription)
            }
        case .lockHandsFree:
            overlay.show(commandMode ? .command : .handsFree)
        case .cancel:
            transcriber.cancel()
            overlay.hide()
        case .finish:
            sound("Pop")
            overlay.show(.working)
            Task { @MainActor in await finish() }
        }
    }

    @MainActor private func finish() async {
        let raw: String
        do { raw = try await transcriber.finish() } catch {
            overlay.flash("Transcription failed"); return
        }
        guard !raw.isEmpty else { overlay.flash("Didn't catch that"); return }

        var text: String
        var mode = commandMode ? "command" : "dictation"
        if commandMode {
            guard config.apiKey != nil else { overlay.flash("Command mode needs an API key"); return }
            do { text = try await Cleanup.command(raw, ctx: context, config: config) } catch {
                overlay.flash("Command failed"); return
            }
        } else if let s = Cleanup.snippet(raw, config: config) {
            text = s; mode = "snippet"
        } else {
            text = Cleanup.local(raw, config: config)
            if config.aiCleanup, config.apiKey != nil {
                do {
                    text = Cleanup.local(try await Cleanup.dictation(raw, ctx: context, config: config), config: config)
                } catch {
                    NSLog("Murmur: cleanup failed, using local text: \(error)")
                }
            }
            // Join naturally with text already in the field.
            if let last = context.fieldText.last, !last.isWhitespace, context.selectedText.isEmpty {
                text = " " + text
            }
        }

        overlay.hide()
        Paster.paste(text)
        lastText = text
        History.append(HistoryEntry(date: Date(), app: context.appName, raw: raw, text: text, mode: mode))
    }

    // MARK: Menu

    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Murmur")
        let m = NSMenu()
        statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        m.addItem(statusLine)
        m.addItem(.separator())
        m.addItem(withTitle: "Hold hotkey: dictate", action: nil, keyEquivalent: "")
        m.addItem(withTitle: "Hotkey + Space: hands-free", action: nil, keyEquivalent: "")
        m.addItem(withTitle: "Control + hotkey: edit selection", action: nil, keyEquivalent: "")
        m.addItem(.separator())
        cleanupItem = item("AI cleanup", #selector(toggleCleanup))
        cleanupItem.state = config.aiCleanup ? .on : .off
        m.addItem(cleanupItem)
        m.addItem(item("Paste last dictation", #selector(pasteLast)))
        m.addItem(item("Open settings file", #selector(openConfig)))
        m.addItem(item("Reload settings", #selector(reloadConfig)))
        m.addItem(item("Open history", #selector(openHistory)))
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
        NSSound(named: name)?.play()
    }

    @objc private func toggleCleanup() {
        config.aiCleanup.toggle()
        cleanupItem.state = config.aiCleanup ? .on : .off
        config.save()
        if config.aiCleanup && config.apiKey == nil { overlay.flash("Add anthropicApiKey in settings") }
    }
    @objc private func pasteLast() { if !lastText.isEmpty { Paster.paste(lastText) } }
    @objc private func openConfig() { NSWorkspace.shared.open(Config.url) }
    @objc private func openHistory() {
        if !FileManager.default.fileExists(atPath: Config.historyURL.path) { try? Data().write(to: Config.historyURL) }
        NSWorkspace.shared.open(Config.historyURL)
    }
    @objc private func reloadConfig() {
        config = Config.load()
        hotkey.configure(config.hotkey)
        cleanupItem.state = config.aiCleanup ? .on : .off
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
