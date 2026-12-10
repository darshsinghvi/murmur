import Foundation

/// User settings, stored as JSON at ~/.murmur/config.json.
struct Config: Codable {
    /// Dictation key. Set it from the menu bar (Dictation key). A preset name
    /// ("rightCommand", "leftCommand", "rightOption", "leftOption", "rightControl", "rightShift", "fn")
    /// or "keycode:<n>" for any other key, e.g. "keycode:96" for F5.
    var hotkey: String = "rightCommand"
    /// Locale identifier for speech recognition, e.g. "en-US". Empty = system locale.
    var locale: String = ""
    /// Names and jargon you say often: hints for the recognizer.
    var dictionary: [String] = []
    var playSounds: Bool = true
    /// If the default mic is a Bluetooth headset, record from the Mac's built-in mic instead.
    /// Using a Bluetooth mic forces the headset into call mode and wrecks playback quality.
    var avoidBluetoothMic: Bool = true
    /// Install new releases from GitHub automatically (checked at launch and every 6 hours).
    var autoUpdate: Bool = true

    static let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".murmur")
    static let url = dir.appendingPathComponent("config.json")

    static func load() -> Config {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: url) {
            do {
                // Decode on top of defaults so new keys keep working with old files.
                let partial = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
                var base = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Config())) as! [String: Any]
                base.merge(partial) { _, new in new }
                return try JSONDecoder().decode(Config.self, from: JSONSerialization.data(withJSONObject: base))
            } catch {
                NSLog("Murmur: bad config.json, using defaults: \(error)")
                return Config()
            }
        }
        let c = Config()
        c.save()
        return c
    }

    func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(self) { try? data.write(to: Config.url) }
    }
}
