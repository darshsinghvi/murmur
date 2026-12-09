import AVFoundation
import Speech

/// Streams microphone audio into Apple's on-device SpeechAnalyzer (macOS 26+).
/// Audio is fed while the user speaks, so the final text is ready almost
/// immediately after the hotkey is released.
///
/// Nothing here runs on the main thread. Measured: driving the analyzer from the
/// main actor made release-to-text 8-16 s instead of ~0.5 s, and starting the mic
/// on the main thread froze the app (and the overlay) for up to 6 s.
final class Transcriber: @unchecked Sendable {
    private let engine = AVAudioEngine()
    /// Serial queue for everything that touches the audio engine.
    private let audioQueue = DispatchQueue(label: "murmur.audio", qos: .userInitiated)
    private let lock = NSLock()

    private var analyzerFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var session: Task<String, Error>?
    private var contextualWords: [String] = []
    private(set) var locale = Locale.current

    /// Record from the built-in mic when the default input is a Bluetooth headset,
    /// so the headset is not dropped into low-quality call mode.
    var avoidBluetoothMic = true

    var onLevel: ((Float) -> Void)?
    /// Called on the main thread if the microphone fails to start.
    var onError: ((Error) -> Void)?

    /// An analyzer with its model already loaded. Loading lazily at start costs many seconds.
    private struct Warm { let analyzer: SpeechAnalyzer; let module: SpeechTranscriber }
    private var warm: Warm?
    private var warming: Task<Void, Error>?

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    /// Resolve locale, download the speech model if needed, load it, and prepare the mic.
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
        locked { warm = nil }
        // Touch the input node once now: the first access is slow.
        audioQueue.async { [engine, avoidBluetoothMic] in
            let input = engine.inputNode
            if avoidBluetoothMic, let dev = AudioDevices.preferredInput(), let unit = input.audioUnit {
                AudioDevices.use(dev, on: unit)
            }
            _ = input.outputFormat(forBus: 0)
            engine.prepare()
        }
        try await warmUp()
    }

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
        locked { warm = Warm(analyzer: analyzer, module: module) }
    }

    private func warmNext() {
        let t = Task.detached(priority: .userInitiated) { try await self.warmUp() }
        locked { warming = t }
    }

    private func makeModule() -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.fastResults], attributeOptions: [])
    }

    var isRunning: Bool { locked { session != nil } }

    /// Starts recording. Returns immediately; the mic comes up on a background queue.
    func start() throws {
        guard let target = analyzerFormat else {
            throw NSError(domain: "Murmur", code: 2, userInfo: [NSLocalizedDescriptionKey: "Speech model not ready yet"])
        }
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        let (ready, pending): (Warm?, Task<Void, Error>?) = locked {
            defer { warm = nil }
            return (warm, warming)
        }
        let s = Task.detached(priority: .userInitiated) {
            try await self.run(ready: ready, pending: pending, stream: stream)
        }
        let alreadyRunning: Bool = locked {
            if session != nil { return true }
            session = s
            return false
        }
        if alreadyRunning { s.cancel(); return }

        audioQueue.async { [self] in
            continuation = cont
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            if engine.isRunning { engine.stop() }
            if avoidBluetoothMic, let dev = AudioDevices.preferredInput(), let unit = input.audioUnit {
                AudioDevices.use(dev, on: unit)
            }
            // Read the live hardware format: a cached one goes stale when the input device
            // changes (dock, AirPods), and a mismatched tap format makes AVAudioEngine abort.
            let hw = input.inputFormat(forBus: 0)
            guard hw.sampleRate > 0, hw.channelCount > 0 else {
                cont.finish()
                continuation = nil
                let err = NSError(domain: "Murmur", code: 3, userInfo: [NSLocalizedDescriptionKey: "No microphone input available"])
                DispatchQueue.main.async { self.onError?(err) }
                return
            }
            converter = nil
            // nil format = whatever the bus delivers; the converter is built from each buffer's format.
            input.installTap(onBus: 0, bufferSize: 2048, format: nil) { [weak self] buf, _ in
                self?.handle(buf, target: target)
            }
            engine.prepare()
            do { try engine.start() } catch {
                input.removeTap(onBus: 0)
                cont.finish()
                continuation = nil
                DispatchQueue.main.async { self.onError?(error) }
            }
        }
    }

    private func run(ready: Warm?, pending: Task<Void, Error>?, stream: AsyncStream<AnalyzerInput>) async throws -> String {
        var pair = ready
        if pair == nil {
            // Still warming from the previous dictation: wait for it, else build one now.
            try? await pending?.value
            pair = locked { defer { warm = nil }; return warm }
            if pair == nil {
                try await warmUp()
                pair = locked { defer { warm = nil }; return warm }
            }
        }
        guard let analyzer = pair?.analyzer, let module = pair?.module else { return "" }
        let collector = Task.detached(priority: .userInitiated) { () -> String in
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

    /// Runs on the audio render thread.
    private func handle(_ buf: AVAudioPCMBuffer, target: AVAudioFormat) {
        if let ch = buf.floatChannelData?[0] {
            var sum: Float = 0
            let n = Int(buf.frameLength)
            for i in 0..<n { sum += ch[i] * ch[i] }
            let rms = sqrt(sum / Float(max(n, 1)))
            onLevel?(min(1, rms * 12))
        }
        if converter == nil || converter?.inputFormat != buf.format {
            converter = AVAudioConverter(from: buf.format, to: target)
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

    /// Stops the mic after it has started (the queue is serial), then ends the audio stream.
    private func stopAudio() {
        audioQueue.async { [self] in
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            continuation?.finish()
            continuation = nil
        }
    }

    /// Stop recording and return the final transcript.
    func finish() async throws -> String {
        stopAudio()
        guard let s = locked({ defer { session = nil }; return session }) else { return "" }
        defer { warmNext() }
        return try await s.value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func cancel() {
        stopAudio()
        if let s = locked({ defer { session = nil }; return session }) {
            // Let the cancelled session end before warming its replacement.
            Task.detached { _ = try? await s.value; self.warmNext() }
        }
    }
}
