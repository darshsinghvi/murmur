import AVFoundation
import Speech

/// Streams microphone audio into Apple's on-device SpeechAnalyzer (macOS 26+).
/// Audio is fed while the user speaks, so the final text is ready almost
/// immediately after the hotkey is released.
final class Transcriber {
    private let engine = AVAudioEngine()
    private var analyzerFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var session: Task<String, Error>?
    private(set) var locale = Locale.current
    var onLevel: ((Float) -> Void)?

    /// Resolve locale, download the speech model if needed, cache the audio format.
    func prepare(localeID: String, contextualWords: [String]) async throws {
        let wanted = localeID.isEmpty ? Locale.current : Locale(identifier: localeID)
        guard let loc = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else {
            throw NSError(domain: "Murmur", code: 1, userInfo: [NSLocalizedDescriptionKey: "Locale \(wanted.identifier) not supported by on-device speech"])
        }
        locale = loc
        let probe = makeModule()
        if let req = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
            try await req.downloadAndInstall()
        }
        analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [probe])
        self.contextualWords = contextualWords
        warm = nil
        try await warmUp()
    }

    private var contextualWords: [String] = []

    /// An analyzer with its model already loaded. Loading lazily at start costs many seconds.
    private struct Warm { let analyzer: SpeechAnalyzer; let module: SpeechTranscriber }
    private var warm: Warm?
    private var warming: Task<Void, Error>?

    private func warmUp() async throws {
        guard let format = analyzerFormat else { return }
        let module = makeModule()
        let analyzer = SpeechAnalyzer(modules: [module])
        if !contextualWords.isEmpty {
            let ctx = AnalysisContext()
            ctx.contextualStrings[.general] = contextualWords
            try? await analyzer.setContext(ctx)
        }
        try await analyzer.prepareToAnalyze(in: format)
        warm = Warm(analyzer: analyzer, module: module)
    }

    private func warmNext() {
        warming = Task { @MainActor in try await self.warmUp() }
    }

    private func makeModule() -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.fastResults], attributeOptions: [])
    }

    var isRunning: Bool { session != nil }

    func start() throws {
        guard session == nil else { return }
        guard let target = analyzerFormat else {
            throw NSError(domain: "Murmur", code: 2, userInfo: [NSLocalizedDescriptionKey: "Speech model not ready yet"])
        }
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        continuation = cont

        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        converter = AVAudioConverter(from: inFormat, to: target)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: inFormat) { [weak self] buf, _ in
            self?.handle(buf, target: target)
        }
        engine.prepare()
        try engine.start()

        let ready = warm
        warm = nil
        let pending = warming
        session = Task { @MainActor in
            var pair = ready
            if pair == nil {
                // Still warming from the previous dictation: wait for it, else build one now.
                try? await pending?.value
                pair = self.warm
                self.warm = nil
                if pair == nil { try await self.warmUp(); pair = self.warm; self.warm = nil }
            }
            guard let analyzer = pair?.analyzer, let module = pair?.module else { return "" }
            let collector = Task { () -> String in
                var parts: [String] = []
                for try await r in module.results where r.isFinal {
                    parts.append(String(r.text.characters))
                }
                return parts.joined(separator: " ")
            }
            try await analyzer.start(inputSequence: stream)
            // Returns once the input stream is finished and all audio is processed.
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await collector.value
        }
    }

    private func handle(_ buf: AVAudioPCMBuffer, target: AVAudioFormat) {
        if let ch = buf.floatChannelData?[0] {
            var sum: Float = 0
            let n = Int(buf.frameLength)
            for i in 0..<n { sum += ch[i] * ch[i] }
            let rms = sqrt(sum / Float(max(n, 1)))
            onLevel?(min(1, rms * 12))
        }
        guard let converter else { return }
        let ratio = target.sampleRate / buf.format.sampleRate
        let cap = AVAudioFrameCount(Double(buf.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { return }
        var fed = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buf
        }
        if err == nil, out.frameLength > 0 {
            continuation?.yield(AnalyzerInput(buffer: out))
        }
    }

    private func stopAudio() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        continuation?.finish()
        continuation = nil
    }

    /// Stop recording and return the final transcript.
    func finish() async throws -> String {
        stopAudio()
        guard let s = session else { return "" }
        session = nil
        defer { warmNext() }
        return try await s.value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func cancel() {
        stopAudio()
        if let s = session {
            session = nil
            // Let the cancelled session end before warming its replacement.
            Task { @MainActor in _ = try? await s.value; self.warmNext() }
        }
    }
}
