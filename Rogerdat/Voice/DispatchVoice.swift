@preconcurrency import AVFoundation

/// Dispatch's spoken replies. With the radio effect on, speech is rendered to audio, run through a
/// band-pass filter (the thin walkie-talkie sound) and a light distortion, and framed by a burst of
/// static at the start and a roger beep at the end. All generated in code; no sound files.
@MainActor final class DispatchVoice: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var finished: CheckedContinuation<Void, Never>?
    /// The synthesizer's "finished" callback also fires when it only renders to buffers (radio mode);
    /// only plain playback should end on it.
    private var speakingPlain = false
    var muted = false
    var radio = true

    // Radio chain: player → distortion → band-pass EQ → output.
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let distortion = AVAudioUnitDistortion()
    private let eq = AVAudioUnitEQ(numberOfBands: 3)
    private let format = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1)!
    private var engineReady = false

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// The chosen voice (Dispatch settings); nil or no longer installed falls back to the best one.
    var voiceID: String?
    /// A multiple of the voice's natural pace (Dispatch settings).
    var speed = DispatchSettings.defaultVoiceSpeed

    private var voice: AVSpeechSynthesisVoice? {
        voiceID.flatMap(AVSpeechSynthesisVoice.init(identifier:)) ?? Self.bestVoice
    }

    /// The best installed English voice: premium, then enhanced, then the default.
    static var bestVoice: AVSpeechSynthesisVoice? {
        let english = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en-US") }
        return english.first { $0.quality == .premium } ?? english.first { $0.quality == .enhanced }
            ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    /// Natural-sounding voices worth offering: premium and enhanced, English first.
    static var goodVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.quality != .default }
            .sorted { ($0.language.hasPrefix("en") ? 0 : 1, $0.name) < ($1.language.hasPrefix("en") ? 0 : 1, $1.name) }
    }

    private func utterance(_ text: String) -> AVSpeechUtterance {
        let u = AVSpeechUtterance(string: text)
        u.voice = voice
        u.rate = min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(speed))
        return u
    }

    func speak(_ text: String) async {
        guard !muted, !text.isEmpty else { return }
        stop()
        let rendered = radio ? await render(text) : nil
        #if DEBUG
        if let rendered {
            let seconds = rendered.reduce(0.0) { $0 + Double($1.frameLength) / $1.format.sampleRate }
            print("VOICE rendered \(rendered.count) buffers, \(String(format: "%.2f", seconds))s"); fflush(stdout)
        }
        #endif
        if radio, let buffers = rendered, !buffers.isEmpty {
            await playRadio(buffers)
        } else {
            speakingPlain = true
            await withCheckedContinuation { continuation in
                finished = continuation
                synthesizer.speak(utterance(text))
            }
            speakingPlain = false
        }
    }

    func stop() {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        if player.isPlaying { player.stop() }
        finished?.resume()
        finished = nil
    }

    // MARK: Radio

    /// Speech rendered to audio buffers (instead of the speakers) and converted to one mono format.
    private func render(_ text: String) async -> [AVAudioPCMBuffer]? {
        let collected = BufferBox()
        let target = format
        let u = utterance(text)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            synthesizer.write(u, toBufferCallback: Self.collector(into: collected, format: target) { continuation.resume() })
        }
        return collected.buffers
    }

    /// Built outside the main actor: the synthesizer calls it on its own thread.
    nonisolated private static func collector(into box: BufferBox, format: AVAudioFormat,
                                              done: @escaping @Sendable () -> Void) -> AVSpeechSynthesizer.BufferCallback {
        let resumed = BufferBox.Flag()
        return { buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
                if resumed.set() { done() }
                return
            }
            if let converted = convert(pcm, to: format) { box.append(converted) }
        }
    }

    /// The key-up chirp when the Chief starts talking: a crackle of static and the radio pip.
    /// Fire and forget; it doesn't hold anything up.
    func keyUp() {
        guard !muted else { return }
        setUpEngine()
        guard engineReady else { return }
        player.scheduleBuffer(Self.noise(seconds: 0.05, amplitude: 0.12, format: format))
        player.scheduleBuffer(Self.beep(frequency: 1250, seconds: 0.07, format: format))
        player.scheduleBuffer(Self.noise(seconds: 0.03, amplitude: 0.08, format: format))
        player.play()
    }

    private func playRadio(_ speech: [AVAudioPCMBuffer]) async {
        setUpEngine()
        guard engineReady else { return }
        let sequence = [Self.noise(seconds: 0.16, amplitude: 0.16, format: format)]
            + speech
            + [Self.silence(seconds: 0.05, format: format),
               Self.beep(frequency: 1250, seconds: 0.11, format: format),
               Self.noise(seconds: 0.09, amplitude: 0.16, format: format)]
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            finished = continuation
            for (index, buffer) in sequence.enumerated() {
                if index == sequence.count - 1 {
                    player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
                        Task { @MainActor in self.finished?.resume(); self.finished = nil }
                    }
                } else {
                    player.scheduleBuffer(buffer)
                }
            }
            player.play()
        }
    }

    private func setUpEngine() {
        guard !engineReady else {
            if !engine.isRunning { try? engine.start() }
            return
        }
        distortion.loadFactoryPreset(.speechRadioTower)
        // Light grit: enough to sound like a radio, not so much that words smear.
        distortion.wetDryMix = 8
        // Walkie-talkie band: cut lows and highs, push the mids. The top stays above 4 kHz so
        // consonants (s, t, f) survive and the words stay clear.
        let bands = eq.bands
        bands[0].filterType = .highPass; bands[0].frequency = 300; bands[0].bypass = false
        bands[1].filterType = .lowPass; bands[1].frequency = 4200; bands[1].bypass = false
        bands[2].filterType = .parametric; bands[2].frequency = 2000; bands[2].bandwidth = 1.2
        bands[2].gain = 3; bands[2].bypass = false
        eq.globalGain = 3
        engine.attach(player)
        engine.attach(distortion)
        engine.attach(eq)
        engine.connect(player, to: distortion, format: format)
        engine.connect(distortion, to: eq, format: format)
        engine.connect(eq, to: engine.mainMixerNode, format: format)
        do { try engine.start(); engineReady = true } catch { engineReady = false }
    }

    // MARK: Generated sounds

    nonisolated private static func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        guard let converter = AVAudioConverter(from: buffer.format, to: format) else { return nil }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 256
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        nonisolated(unsafe) var fed = false
        nonisolated(unsafe) let input = buffer
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return input
        }
        return error == nil ? out : nil
    }

    private static func frames(_ seconds: Double, _ format: AVAudioFormat) -> AVAudioPCMBuffer {
        let count = AVAudioFrameCount(seconds * format.sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
        buffer.frameLength = count
        return buffer
    }

    /// Radio static: random noise with a quick fade in and out.
    private static func noise(seconds: Double, amplitude: Float, format: AVAudioFormat) -> AVAudioPCMBuffer {
        let buffer = frames(seconds, format)
        let n = Int(buffer.frameLength)
        let data = buffer.floatChannelData![0]
        for i in 0..<n {
            let envelope = min(1, Float(i) / 200, Float(n - i) / 400)
            data[i] = Float.random(in: -1...1) * amplitude * envelope
        }
        return buffer
    }

    /// The roger beep at the end of a transmission.
    private static func beep(frequency: Double, seconds: Double, format: AVAudioFormat) -> AVAudioPCMBuffer {
        let buffer = frames(seconds, format)
        let n = Int(buffer.frameLength)
        let data = buffer.floatChannelData![0]
        for i in 0..<n {
            let envelope = min(1, Float(i) / 80, Float(n - i) / 80)
            data[i] = Float(sin(2 * .pi * frequency * Double(i) / format.sampleRate)) * 0.32 * envelope
        }
        return buffer
    }

    private static func silence(seconds: Double, format: AVAudioFormat) -> AVAudioPCMBuffer {
        let buffer = frames(seconds, format)
        memset(buffer.floatChannelData![0], 0, Int(buffer.frameLength) * MemoryLayout<Float>.size)
        return buffer
    }

    // MARK: Delegate

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.plainSpeechEnded() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.plainSpeechEnded() }
    }

    private func plainSpeechEnded() {
        guard speakingPlain else { return }
        finished?.resume()
        finished = nil
    }
}

/// Collects buffers from the synthesizer's callback thread.
nonisolated private final class BufferBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AVAudioPCMBuffer] = []
    var buffers: [AVAudioPCMBuffer] { lock.withLock { items } }
    func append(_ buffer: AVAudioPCMBuffer) { lock.withLock { items.append(buffer) } }

    nonisolated final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        /// True the first time only.
        func set() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
    }
}
