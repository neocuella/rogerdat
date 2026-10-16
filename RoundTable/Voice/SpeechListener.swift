@preconcurrency import AVFoundation
import Speech

/// On-device transcription with SpeechAnalyzer. Agent names are passed as contextual strings so
/// "Roberto" or "Luisa" are recognized instead of guessed.
final class SpeechListener {
    enum ListenError: LocalizedError {
        case microphoneDenied, unsupportedLocale, noAudioFormat
        var errorDescription: String? {
            switch self {
            case .microphoneDenied: "Microphone access is off for Round Table. Turn it on in System Settings → Privacy & Security → Microphone."
            case .unsupportedLocale: "Speech recognition isn't available for English on this Mac."
            case .noAudioFormat: "Couldn't set up the microphone for speech recognition."
            }
        }
    }

    private var engine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var inputBuilder: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var finalized = ""
    private var volatile = ""

    var locale = Locale(identifier: "en-US")
    /// Called with the full text heard so far (finalized + in-progress).
    var onText: (String) -> Void = { _ in }
    /// Called while the speech model downloads the first time.
    var onPreparing: (String) -> Void = { _ in }

    static func requestPermissions() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func start(contextualStrings: [String]) async throws {
        #if DEBUG
        InputDiagnostics.write("mic: asking for permission (current \(AVAudioApplication.shared.recordPermission.rawValue))")
        #endif
        let permitted = await Self.requestPermissions()
        #if DEBUG
        InputDiagnostics.write("mic permission: \(permitted) (record permission \(AVAudioApplication.shared.recordPermission.rawValue))")
        #endif
        guard permitted else { throw ListenError.microphoneDenied }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { throw ListenError.unsupportedLocale }

        let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults], attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            onPreparing("Downloading the speech model (first time only)…")
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw ListenError.noAudioFormat
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        if !contextualStrings.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = contextualStrings
            try? await analyzer.setContext(context)
        }
        let (stream, builder) = AsyncStream<AnalyzerInput>.makeStream()
        self.analyzer = analyzer
        self.inputBuilder = builder
        finalized = ""
        volatile = ""

        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { return }
                    let text = String(result.text.characters)
                    if result.isFinal { self.finalized += text; self.volatile = "" } else { self.volatile = text }
                    self.onText((self.finalized + self.volatile).trimmingCharacters(in: .whitespaces))
                }
            } catch {}
        }

        try await analyzer.start(inputSequence: stream)

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        #if DEBUG
        InputDiagnostics.write("mic input format: \(inputFormat) → analyzer \(format)")
        Self.bufferCount.reset()
        #endif
        guard let converter = AVAudioConverter(from: inputFormat, to: format) else { throw ListenError.noAudioFormat }
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat,
                         block: Self.makeTap(converter: converter, format: format, builder: builder))
        engine.prepare()
        try engine.start()
        self.engine = engine
        #if DEBUG
        InputDiagnostics.write("mic engine running: \(engine.isRunning)")
        #endif
    }

    /// Stops listening and returns everything heard.
    func stop() async -> String {
        #if DEBUG
        InputDiagnostics.write("mic stop: \(Self.bufferCount.value) buffers fed, text so far: '\(finalized + volatile)'")
        #endif
        Self.level.set(0)
        // Stop the engine first, then remove the tap: no buffer is mid-delivery when the tap goes away.
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        inputBuilder?.finish()
        inputBuilder = nil
        // Finishing the analysis can hang for good when no audio ever reached it (let go right after the
        // microphone started, e.g. while the permission dialog was up): give it a few seconds, then cut it off.
        if let analyzer, !(await finishes(within: .seconds(3), { try? await analyzer.finalizeAndFinishThroughEndOfInput() })) {
            await analyzer.cancelAndFinishNow()
        }
        if let resultsTask, !(await finishes(within: .seconds(2), { await resultsTask.value })) {
            resultsTask.cancel()
        }
        analyzer = nil
        resultsTask = nil
        return (finalized + volatile).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func cancel() async {
        Self.level.set(0)
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        inputBuilder?.finish()
        inputBuilder = nil
        if let analyzer { _ = await finishes(within: .seconds(2), { await analyzer.cancelAndFinishNow() }) }
        resultsTask?.cancel()
        analyzer = nil
        resultsTask = nil
    }

    /// Built outside the main actor: the tap runs on the audio thread.
    nonisolated static func makeTap(converter: AVAudioConverter, format: AVAudioFormat,
                                            builder: AsyncStream<AnalyzerInput>.Continuation) -> AVAudioNodeTapBlock {
        return { buffer, _ in
            nonisolated(unsafe) let input = buffer
            level.set(rms(buffer))
            let ratio = format.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            nonisolated(unsafe) var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return input
            }
            if error == nil, out.frameLength > 0 {
                builder.yield(AnalyzerInput(buffer: out))
                #if DEBUG
                bufferCount.increment()
                #endif
            }
        }
    }
}

#if DEBUG
extension SpeechListener {
    /// Debug: transcribe an audio file through the same pipeline (ROUNDTABLE_STT_TEST=<file>).
    static func transcribeFile(_ url: URL, hints: [String]) async throws -> String {
        let transcriber = SpeechTranscriber(locale: Locale(identifier: "en-US"), transcriptionOptions: [],
                                            reportingOptions: [], attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let context = AnalysisContext()
        context.contextualStrings[.general] = hints
        try? await analyzer.setContext(context)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { throw ListenError.noAudioFormat }
        let file = try AVAudioFile(forReading: url)
        guard let converter = AVAudioConverter(from: file.processingFormat, to: format) else { throw ListenError.noAudioFormat }
        let (stream, builder) = AsyncStream<AnalyzerInput>.makeStream()
        let collector = Task { () -> String in
            var text = ""
            do { for try await result in transcriber.results { text += String(result.text.characters) } }
            catch { print("STT results error: \(error)") }
            return text
        }
        try await analyzer.start(inputSequence: stream)
        let tap = makeTap(converter: converter, format: format, builder: builder)
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else { break }
            try file.read(into: buffer)
            if buffer.frameLength == 0 { break }
            tap(buffer, AVAudioTime(hostTime: 0))
        }
        builder.finish()
        do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch { print("STT finalize error: \(error)") }
        return await collector.value
    }
}
#endif

/// The microphone's loudness (RMS, 0-1), written by the audio tap and read every frame by the overlay's glow.
nonisolated final class AudioLevel: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0.0
    var value: Double { lock.withLock { current } }
    func set(_ value: Double) { lock.withLock { current = value } }
}

extension SpeechListener {
    nonisolated static let level = AudioLevel()

    nonisolated static func rms(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        let samples = data[0]
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
        return Double((sum / Float(buffer.frameLength)).squareRoot())
    }
}

#if DEBUG
nonisolated final class DebugCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
    func reset() { lock.withLock { count = 0 } }
}
extension SpeechListener {
    nonisolated static let bufferCount = DebugCounter()
}
#endif
