import AppKit
import Observation

/// Push-to-talk flow: hold Right Option → listen (overlay shows what's heard and who's named) →
/// release → Dispatch acts → spoken reply → overlay fades.
@Observable
final class VoiceController {
    enum Phase: Equatable { case idle, preparing(String), listening, thinking, replying, error(String) }

    var phase: Phase = .idle
    var heard = ""
    var reply = ""
    var action = ""
    /// Agents named so far (live while listening, then the ones Dispatch acted on).
    var highlighted: Set<UUID> = []
    var overlayVisible = false
    var hasAccessibility = HotkeyMonitor.hasAccessibility
    var brainState: BrainProcess.State = .idle

    @ObservationIgnored private let store: AppStore
    @ObservationIgnored private let hotkey = HotkeyMonitor()
    @ObservationIgnored private let listener = SpeechListener()
    @ObservationIgnored private lazy var voice = DispatchVoice()
    /// Debug switches to isolate startup components (ROUNDTABLE_OFF=hotkey,audio,model).
    static let off = Set((ProcessInfo.processInfo.environment["ROUNDTABLE_OFF"] ?? "").split(separator: ",").map(String.init))
    @ObservationIgnored private lazy var dispatcher = Dispatcher(store: store)
    @ObservationIgnored private lazy var overlay = VoiceOverlayPanel(controller: self, store: store)
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    /// Agents whose finished turn Dispatch still has to announce (spoken one at a time, never over the Chief).
    @ObservationIgnored private var announceQueue: [UUID] = []
    @ObservationIgnored private var announcing = false

    init(store: AppStore) {
        self.store = store
        listener.onText = { [weak self] text in
            self?.heard = text
            self?.highlightNamed(in: text)
        }
        listener.onPreparing = { [weak self] message in self?.phase = .preparing(message) }
        hotkey.onPress = { [weak self] in self?.begin() }
        hotkey.onRelease = { [weak self] in self?.finish() }
        hotkey.onCancel = { [weak self] in self?.cancel() }
        if !Self.off.contains("hotkey") { hotkey.start() }
        store.onAgentTurnEnded = { [weak self] id in self?.queueAnnouncement(id) }
        dispatcher.brain.onStateChange = { [weak self] state in self?.brainState = state }
        // Give sign-in checks a moment, then start the brain in the background.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.warmUpBrain()
        }
        #if DEBUG
        if let name = ProcessInfo.processInfo.environment["ROUNDTABLE_ANNOUNCE_TEST"], let agent = store.agent(named: name) {
            Task {
                let rt = store.runtime(for: agent.id)
                rt.loadHistoryIfNeeded()
                try? await Task.sleep(for: .seconds(3))
                rt.status = .done
                rt.turnStartedAt = .now.addingTimeInterval(-300)
                let start = Date()
                let text = await dispatcher.announcement(for: agent.id) ?? "(nothing)"
                print("ANNOUNCE [\(String(format: "%.1f", Date().timeIntervalSince(start)))s]: \(text)")
                fflush(stdout)
            }
        }
        if let line = ProcessInfo.processInfo.environment["ROUNDTABLE_VOICE_SAY"] {
            Task {
                try? await Task.sleep(for: .seconds(1))
                voice.radio = true
                let start = Date()
                await voice.speak(line)
                print("SAY done in \(String(format: "%.1f", Date().timeIntervalSince(start)))s")
                fflush(stdout)
            }
        }
        if ProcessInfo.processInfo.environment["ROUNDTABLE_VOICE_DEMO"] != nil {
            Task {
                try? await Task.sleep(for: .seconds(1))
                heard = "Close Roberto and open Sofia"
                highlighted = Set(store.agents.filter { ["Roberto", "Sofia"].contains($0.name) }.map(\.id))
                action = "Close Roberto  ·  Open Sofia"
                reply = "Copy, Chief. Roberto off the board. Sofia on the board."
                phase = .replying
                show()
            }
        }
        if let path = ProcessInfo.processInfo.environment["ROUNDTABLE_STT_TEST"] {
            dispatcher.dryRun = true
            Task {
                let hints = store.agents.map(\.name) + ["Dispatch", "Chief"]
                for file in path.split(separator: ",") {
                    let start = Date()
                    do {
                        let text = try await SpeechListener.transcribeFile(URL(fileURLWithPath: String(file)), hints: hints)
                        let outcome = await dispatcher.handle(text)
                        print("STT \(file): \(text) [\(String(format: "%.1f", Date().timeIntervalSince(start)))s]\n  → \(outcome.action)\n  ← \(outcome.reply)")
                    } catch { print("STT \(file) failed: \(error)") }
                }
                fflush(stdout)
            }
        }
        #endif
        // Accessibility can be granted while the app runs; re-check now and then.
        Task { [weak self] in
            while let self {
                try? await Task.sleep(for: .seconds(3))
                let trusted = HotkeyMonitor.hasAccessibility
                if trusted != self.hasAccessibility {
                    self.hasAccessibility = trusted
                    if !Self.off.contains("hotkey") { self.hotkey.start() }
                }
            }
        }
    }

    var modelNote: String? { dispatcher.unavailableReason }
    var brainAvailable: Bool { dispatcher.brain.isAvailable }

    /// Plays a sample line through the current voice settings (Dispatch settings screen).
    func testVoice() {
        Task {
            voice.radio = store.dispatchSettings.radioEffect
            await voice.speak("Dispatch to Chief. Radio check, how copy? Over.")
        }
    }

    func resetBrainThread() { dispatcher.brain.forgetThread() }

    /// Starts (or restarts, after a settings change) the brain's CLI so it answers quickly.
    func warmUpBrain() { dispatcher.brain.warmUp() }

    // MARK: Announcements

    private func queueAnnouncement(_ id: UUID) {
        guard store.dispatchSettings.announce != .off else { return }
        announceQueue.removeAll { $0 == id }
        announceQueue.append(id)
        drainAnnouncements()
    }

    private func drainAnnouncements() {
        guard !announcing, phase == .idle, !announceQueue.isEmpty else { return }
        announcing = true
        let id = announceQueue.removeFirst()
        Task {
            defer {
                announcing = false
                drainAnnouncements()
            }
            guard let text = await dispatcher.announcement(for: id), phase == .idle else { return }
            heard = ""
            action = ""
            reply = text
            highlighted = [id]
            phase = .replying
            show()
            voice.radio = store.dispatchSettings.radioEffect
            await voice.speak(text)
            guard phase == .replying else { return }   // the Chief started talking meanwhile
            phase = .idle
            hide()
            try? await Task.sleep(for: .milliseconds(400))
        }
    }

    func requestAccessibility() { HotkeyMonitor.requestAccessibility() }

    // MARK: Flow

    private func begin() {
        guard phase == .idle || phase == .replying || isError else { return }
        voice.stop()
        hideTask?.cancel()
        heard = ""
        reply = ""
        action = ""
        highlighted = []
        phase = .listening
        show()
        Task {
            do {
                try await listener.start(contextualStrings: store.agents.map(\.name) + ["Dispatch", "Chief"])
                if case .preparing = phase { phase = .listening }
            } catch {
                phase = .error(error.localizedDescription)
                scheduleHide(after: 4)
            }
        }
    }

    private func finish() {
        guard phase == .listening || isPreparing else { return }
        phase = .thinking
        Task {
            let text = await listener.stop()
            heard = text
            if text.isEmpty {
                reply = "10-9, Chief? Didn't catch that."
                phase = .replying
                await voice.speak(reply)
                scheduleHide(after: 1.2)
                return
            }
            let outcome = await dispatcher.handle(text)
            reply = outcome.reply
            action = outcome.action
            if !outcome.targets.isEmpty { highlighted = Set(outcome.targets) }
            phase = .replying
            voice.radio = store.dispatchSettings.radioEffect
            await voice.speak(outcome.reply)
            scheduleHide(after: 1.5)
        }
    }

    private func cancel() {
        guard phase == .listening || isPreparing else { return }
        Task { await listener.cancel() }
        phase = .idle
        hide()
        drainAnnouncements()
    }

    private var isError: Bool { if case .error = phase { true } else { false } }
    private var isPreparing: Bool { if case .preparing = phase { true } else { false } }

    private func highlightNamed(in text: String) {
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        highlighted = Set(store.agents.filter { agent in
            let name = agent.name.lowercased()
            return words.contains { $0 == name || (name.count > 3 && AppStore.editDistance($0, name) <= 1) }
        }.map(\.id))
    }

    // MARK: Overlay

    private func show() {
        overlay.present()
        overlayVisible = true
    }

    private func hide() {
        overlayVisible = false
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            if !self.overlayVisible { self.overlay.dismiss() }
        }
    }

    private func scheduleHide(after seconds: Double) {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            phase = .idle
            hide()
            drainAnnouncements()
        }
    }
}
