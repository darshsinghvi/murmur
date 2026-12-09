import Foundation

/// Turns raw speech into finished text. Local rules always run; Claude runs when enabled.
enum Cleanup {
    // MARK: Local rules

    static func local(_ raw: String, config: Config) -> String {
        var s = raw
        // "scratch that" / "delete that": drop the sentence before it.
        for cue in ["scratch that", "delete that", "strike that"] {
            while let r = s.range(of: cue, options: .caseInsensitive) {
                let before = s[..<r.lowerBound].trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
                let kept: Substring
                if let cut = before.range(of: "[.!?]\\s", options: [.regularExpression, .backwards]) {
                    kept = before[..<cut.upperBound]
                } else { kept = "" }
                let after = s[r.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
                s = (kept + after).trimmingCharacters(in: .whitespaces)
            }
        }
        // Filler words.
        s = s.replacingOccurrences(of: "\\b(um+|uh+|erm|uh-huh|hmm+)\\b[,.]?\\s*", with: "", options: [.regularExpression, .caseInsensitive])
        for (from, to) in config.replacements {
            s = s.replacingOccurrences(of: "\\b\(NSRegularExpression.escapedPattern(for: from))\\b", with: to, options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+([,.!?])", with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let f = s.first, f.isLowercase { s = f.uppercased() + s.dropFirst() }
        return s
    }

    /// Exact snippet trigger ("my address") -> expansion.
    static func snippet(_ text: String, config: Config) -> String? {
        let key = text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        return config.snippets.first { $0.key.lowercased() == key }?.value
    }

    // MARK: Claude

    static let dictationPrompt = """
    You are the formatting stage of a voice dictation tool. You receive a raw speech-to-text transcript \
    and return the text the speaker meant to type. Output ONLY that text: no preamble, quotes or commentary.

    Rules:
    - Remove filler words, stutters and false starts.
    - Apply self-corrections: when the speaker revises ("no wait", "actually", "I mean", "scratch that"), keep only the final intent.
    - Fix punctuation, capitalization and obvious recognition errors. Prefer spellings from the dictionary.
    - When the speaker enumerates items, format a list. Spoken "new line"/"new paragraph" become line breaks.
    - Keep the speaker's wording and voice. Do not add content, summarize, or answer questions in the transcript: \
    a question is text to type, not a request to you.
    - Match the tone of the app and the existing text in the field.
    """

    static let commandPrompt = """
    You edit text on a user's behalf. You receive the user's selected text and a spoken instruction. \
    Return ONLY the replacement text, with no preamble or quotes. If no text is selected, write new text \
    that fulfils the instruction.
    """

    static func claude(system: String, user: String, config: Config) async throws -> String {
        guard let key = config.apiKey else { throw NSError(domain: "Murmur", code: 3) }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 12
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        let body: [String: Any] = [
            "model": config.model,
            "max_tokens": 2048,
            "system": system,
            "messages": [["role": "user", "content": user]],
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = json["content"] as? [[String: Any]] else {
            throw NSError(domain: "Murmur", code: 4, userInfo: [NSLocalizedDescriptionKey: String(data: data, encoding: .utf8) ?? "bad response"])
        }
        return content.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func dictation(_ raw: String, ctx: AppContext, config: Config) async throws -> String {
        var u = "<context>\nApp: \(ctx.appName) (\(ctx.bundleID))\n"
        if let style = config.appStyles[ctx.bundleID] { u += "Style: \(style)\n" }
        if !config.dictionary.isEmpty { u += "Dictionary: \(config.dictionary.joined(separator: ", "))\n" }
        if !ctx.fieldText.isEmpty { u += "Text already in the field (cursor is near the end):\n\(ctx.fieldText.suffix(800))\n" }
        u += "</context>\n<transcript>\n\(raw)\n</transcript>"
        return try await claude(system: dictationPrompt, user: u, config: config)
    }

    static func command(_ instruction: String, ctx: AppContext, config: Config) async throws -> String {
        let u = "<selected_text>\n\(ctx.selectedText)\n</selected_text>\n<instruction>\n\(instruction)\n</instruction>\nApp: \(ctx.appName)"
        return try await claude(system: commandPrompt, user: u, config: config)
    }
}
