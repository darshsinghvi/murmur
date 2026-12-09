import Foundation

/// User settings, stored as JSON at ~/.murmur/config.json.
struct Config: Codable {
    /// "fn" (Globe key), "rightOption" or "rightCommand".
    var hotkey: String = "fn"
    /// Locale identifier for speech recognition, e.g. "en-US". Empty = system locale.
    var locale: String = ""
    /// Rewrite transcripts with Claude (removes fillers, applies self-corrections, formats lists).
    var aiCleanup: Bool = true
    /// Anthropic API key. Falls back to the ANTHROPIC_API_KEY environment variable.
    var anthropicApiKey: String = ""
    var model: String = "claude-haiku-5-5"
    /// Words and names you use often. Sent to the recognizer and to the cleanup model.
    var dictionary: [String] = []
    /// Literal find -> replace fixes applied after recognition (case-insensitive).
    var replacements: [String: String] = [:]
    /// Say the trigger phrase on its own to paste the expansion.
    var snippets: [String: String] = [:]
    /// Extra writing-style instructions per app bundle id, e.g. {"com.apple.mail": "formal"}.
    var appStyles: [String: String] = [
        "com.apple.MobileSMS": "casual, lowercase is fine, no trailing period",
        "com.tinyspeck.slackmacgap": "casual and concise",
        "com.apple.mail": "polished email prose",
    ]
    var playSounds: Bool = true

    static let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".murmur")
    static let url = dir.appendingPathComponent("config.json")
    static let historyURL = dir.appendingPathComponent("history.jsonl")

    var apiKey: String? {
        let k = anthropicApiKey.isEmpty ? (ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"] ?? "") : anthropicApiKey
        return k.isEmpty ? nil : k
    }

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

struct HistoryEntry: Codable {
    let date: Date
    let app: String
    let raw: String
    let text: String
    let mode: String
}

enum History {
    static func append(_ e: HistoryEntry) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard var line = try? enc.encode(e) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: Config.historyURL) {
            h.seekToEndOfFile(); h.write(line); try? h.close()
        } else {
            try? line.write(to: Config.historyURL)
        }
    }
}
