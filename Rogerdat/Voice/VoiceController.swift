import AppKit
import AVFAudio
import Observation

/// Push-to-talk flow: hold Right Option → listen (what's heard shows live, named agents light up) →
/// release → Dispatch acts → spoken reply → back to normal. With Rogerdat in front, the app's
/// bottom bar shows it; otherwise a small pill drops from the menu bar icon.
@Observable
final class VoiceController {
    enum Phase: Equatable { case idle, preparing(String), listening, thinking, replying, error(String) }

    var phase: Phase = .idle
    var heard = ""
    var reply = ""
    var action = ""
    /// Agents named so far (live while listening, then the ones Dispatch acted on).
    var highlighted: Set<UUID> = []
    /// Dispatch is showing something (listening, thinking or a reply).
    var overlayVisible = false
    /// Shown in the app's bottom bar rather than the menu bar pill; decided when it starts.
    var inApp = false
    /// Bottom bars currently on screen in the main window (they report in and out).
    var barsOnScreen = 0
    /// While talking: the agent the Chief is talking to directly (the card selected on the board, or the
    /// expanded agent). nil means Dispatch. Decided when the key goes down.
    var directAgentID: UUID?
    var hasAccessibility = HotkeyMonitor.hasAccessibility
    var brainState: BrainProcess.State = .idle

    @ObservationIgnored private let store: AppStore
    @ObservationIgnored private let hotkey = HotkeyMonitor()
    @ObservationIgnored private let listener = SpeechListener()
    @ObservationIgnored private lazy var voice = DispatchVoice()
    /// Debug switches to isolate startup components (ROGERDAT_OFF=hotkey,audio,model).
    static let off = Set((ProcessInfo.processInfo.environment["ROGERDAT_OFF"] ?? "").split(separator: ",").map(String.init))
    @ObservationIgnored private lazy var dispatcher = Dispatcher(store: store)
    @ObservationIgnored private lazy var pill = VoicePillPanel(controller: self, store: store)
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    /// The microphone starting up (stop and cancel wait for it).
    @ObservationIgnored private var startTask: Task<Void, Never>?
    /// What Dispatch still has to announce (spoken one at a time, never over the Chief): agents' ended turns
    /// (all those waiting go out as one call), failures that came together, or a call that was ready while the
    /// Chief was talking (said once he's done, never dropped).
    private enum Announcement: Equatable { case agent(UUID), failures([UUID]), ready([UUID], String) }
    @ObservationIgnored private var announceQueue: [Announcement] = []
    /// Failures collected for a moment before they're announced together.
    @ObservationIgnored private var failureBatch: [UUID] = []
    @ObservationIgnored private var failureFlush: Task<Void, Never>?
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
        if let name = ProcessInfo.processInfo.environment["ROGERDAT_ANNOUNCE_TEST"], let agent = store.agent(named: name) {
            Task {
                let rt = store.runtime(for: agent.id)
                rt.loadHistoryIfNeeded()
                try? await Task.sleep(for: .seconds(3))
                rt.status = .done
                rt.turnStartedAt = .now.addingTimeInterval(-300)
                let start = Date()
                let text = await dispatcher.announcement(for: [agent.id]).text ?? "(nothing)"
                print("ANNOUNCE [\(String(format: "%.1f", Date().timeIntervalSince(start)))s]: \(text)")
                fflush(stdout)
            }
        }
        // Debug: ROGERDAT_ANNOUNCE_TOGETHER=<long>,<long>,<quick> ends those agents' turns while the Chief is
        // talking (two long runs and a quick one), then talks over the call as it's being put together: the
        // quick one is skipped, the long ones come out as one call once he's done.
        if let list = ProcessInfo.processInfo.environment["ROGERDAT_ANNOUNCE_TOGETHER"] {
            let agents = list.split(separator: ",").compactMap { store.agent(named: String($0)) }
            Task {
                try? await Task.sleep(for: .seconds(3))
                phase = .thinking
                for (index, agent) in agents.enumerated() {
                    let rt = store.runtime(for: agent.id)
                    rt.loadHistoryIfNeeded()
                    rt.status = .done
                    rt.turnStartedAt = .now.addingTimeInterval(index == 2 ? -10 : -Double(120 + index * 60))
                    rt.turnEndedAt = .now
                    queueAnnouncement(agent.id)
                }
                try? await Task.sleep(for: .seconds(4))
                print("CHIEF DONE"); fflush(stdout)
                phase = .idle
                drainAnnouncements()
                try? await Task.sleep(for: .milliseconds(300))
                print("CHIEF TALKS AGAIN"); fflush(stdout)
                phase = .thinking
                try? await Task.sleep(for: .seconds(15))
                print("CHIEF DONE AGAIN, queued: \(announceQueue.count)"); fflush(stdout)
                phase = .idle
                drainAnnouncements()
            }
        }
        if let line = ProcessInfo.processInfo.environment["ROGERDAT_VOICE_SAY"] {
            Task {
                try? await Task.sleep(for: .seconds(1))
                voice.radio = true
                let start = Date()
                await voice.speak(line)
                print("SAY done in \(String(format: "%.1f", Date().timeIntervalSince(start)))s")
                fflush(stdout)
            }
        }
        if let mode = ProcessInfo.processInfo.environment["ROGERDAT_VOICE_DEMO"], mode == "listening" || mode == "thinking" {
            // Debug: hold the overlay in one phase, with a fake voice level while "listening".
            Task {
                try? await Task.sleep(for: .seconds(1))
                heard = ProcessInfo.processInfo.environment["ROGERDAT_DEMO_HEARD"] ?? "Rick, check the rate limiter on the public routes"
                highlightNamed(in: heard)
                phase = mode == "listening" ? .listening : .thinking
                show()
                while mode == "listening" {
                    SpeechListener.level.set(Double.random(in: 0.04...0.2))
                    try? await Task.sleep(for: .milliseconds(90))
                }
            }
        } else if ProcessInfo.processInfo.environment["ROGERDAT_VOICE_DEMO"] != nil {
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
        if ProcessInfo.processInfo.environment["ROGERDAT_MIC_QUICKSTOP"] != nil {
            // Debug: start the microphone and stop it at once (no audio fed), and time the stop.
            Task {
                try? await Task.sleep(for: .seconds(2))
                do { try await listener.start(contextualStrings: []) } catch { print("MIC start failed: \(error)") }
                let start = Date()
                let text = await listener.stop()
                print("MIC stop took \(String(format: "%.1f", Date().timeIntervalSince(start)))s, text '\(text)'")
                fflush(stdout)
            }
        }
        if let path = ProcessInfo.processInfo.environment["ROGERDAT_STT_TEST"] {
            dispatcher.dryRun = true
            Task {
                let hints = speechHints
                for file in path.split(separator: ",") {
                    let start = Date()
                    do {
                        let text = try await SpeechListener.transcribeFile(URL(fileURLWithPath: String(file)), hints: hints)
                        if let id = directAgentID, let agent = store.agent(id) {
                store.runtime(for: id).send(text)
                highlighted = [id]
                action = ""
                reply = "Copy. Sent to \(agent.name)."
                phase = .replying
                applyVoiceSettings()
                await voice.speak(reply)
                scheduleHide(after: 1.2)
                return
            }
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
            applyVoiceSettings()
            await voice.speak("Dispatch to Chief. Radio check, how copy? Over.")
        }
    }

    /// The voice and radio effect chosen in Dispatch settings, applied before each line.
    private func applyVoiceSettings() {
        voice.radio = store.dispatchSettings.radioEffect
        voice.voiceID = store.dispatchSettings.voiceID
        voice.speed = store.dispatchSettings.speed
    }

    func resetBrainThread() { dispatcher.brain.forgetThread() }

    /// Starts (or restarts, after a settings change) the brain's CLI so it answers quickly.
    func warmUpBrain() { dispatcher.brain.warmUp() }

    // MARK: Announcements

    private func queueAnnouncement(_ id: UUID) {
        guard store.dispatchSettings.announce != .off else { return }
        // Worth a call or not is decided now, as the turn ends, not when the call's turn comes.
        if let reason = dispatcher.skipReason(for: id) {
            DispatchMemory.logCall(about: agentNames([id]), note: reason)
            return
        }
        // Failures wait a moment for others: when a provider has an outage several agents fail together,
        // and Dispatch makes one call for all of them instead of one each.
        if store.runtime(for: id).status == .error {
            if !failureBatch.contains(id) { failureBatch.append(id) }
            guard failureFlush == nil else { return }
            failureFlush = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard let self else { return }
                let ids = self.failureBatch
                self.failureBatch = []
                self.failureFlush = nil
                self.announceQueue.removeAll { if case .failures = $0 { true } else { false } }
                self.announceQueue.append(.failures(ids))
                self.drainAnnouncements()
            }
            return
        }
        announceQueue.removeAll { $0 == .agent(id) }
        announceQueue.append(.agent(id))
        drainAnnouncements()
    }

    private func drainAnnouncements() {
        guard !announcing, phase == .idle, let next = announceQueue.first else { return }
        announcing = true
        var ids: [UUID]
        switch next {
        case .agent:
            // Every agent waiting goes into this one call, in the order their turns ended.
            ids = announceQueue.compactMap { if case .agent(let id) = $0 { id } else { nil } }
            announceQueue.removeAll { if case .agent = $0 { true } else { false } }
        case .failures(let failed), .ready(let failed, _):
            ids = failed
            announceQueue.removeFirst()
        }
        Task {
            defer {
                announcing = false
                drainAnnouncements()
            }
            let started = Date()
            let line: String?
            switch next {
            case .agent:
                let call = await dispatcher.announcement(for: ids)
                for (id, reason) in call.skipped { DispatchMemory.logCall(about: agentNames([id]), note: reason) }
                ids.removeAll { id in call.skipped.contains { $0.0 == id } }
                line = call.text
            case .failures: line = dispatcher.failureAnnouncement(for: ids)
            case .ready(_, let ready): line = ready
            }
            guard let text = line else { return }
            // The Chief started talking while the call was being put together: it waits for him, first in line.
            guard phase == .idle else {
                announceQueue.insert(.ready(ids, text), at: 0)
                return
            }
            let milliseconds = Int(Date.now.timeIntervalSince(started) * 1000)
            #if DEBUG
            // Debug: ROGERDAT_MUTE=1 logs what Dispatch would announce instead of saying it.
            if ProcessInfo.processInfo.environment["ROGERDAT_MUTE"] != nil {
                DispatchMemory.logCall(about: agentNames(ids), said: text, note: "muted (debug)", milliseconds: milliseconds)
                print("ANNOUNCE: \(text)"); fflush(stdout)
                return
            }
            #endif
            heard = ""
            action = ""
            reply = text
            highlighted = Set(ids)
            phase = .replying
            show()
            applyVoiceSettings()
            await voice.speak(text)
            guard phase == .replying else {
                // The Chief started talking over it: not repeated, since he's answering or moving on.
                DispatchMemory.logCall(about: agentNames(ids), said: text, note: "cut off: the Chief started talking",
                                       milliseconds: milliseconds)
                return
            }
            DispatchMemory.logCall(about: agentNames(ids), said: text, milliseconds: milliseconds)
            phase = .idle
            hide()
            try? await Task.sleep(for: .milliseconds(400))
        }
    }

    /// Words the recognizer should expect: agents, Dispatch's own words, and the answers to its questions
    /// (subscription kinds and emails, projects). Without them "Claude" comes out as "cloud" or "clock".
    private var speechHints: [String] {
        let emails = store.accounts.compactMap { $0.label.components(separatedBy: "@").first?.nonEmpty }
        return store.agents.map(\.name) + ["Dispatch", "Chief"] + Provider.allCases.map(\.displayName)
            + store.projects.map(\.name) + emails
    }

    private func agentNames(_ ids: [UUID]) -> [String] { ids.compactMap { store.agent($0)?.name } }

    func requestAccessibility() { HotkeyMonitor.requestAccessibility() }

    // MARK: Flow

    private func begin(byClick: Bool = false) {
        // Talking again while Dispatch is still thinking starts over; the old answer is dropped.
        guard phase == .idle || phase == .replying || phase == .thinking || isError else { return }
        turn += 1
        // A microphone start that never came back is still pending; starting another would collide with it.
        if micStartAbandoned {
            phase = .error(Self.micStuckMessage)
            show()
            scheduleHide(after: 5)
            return
        }
        listeningByClick = byClick
        voice.stop()
        voice.keyUp()
        hideTask?.cancel()
        // Tuned to an agent in the app: the words go straight to it, not through Dispatch.
        directAgentID = Self.appInFront ? (store.expandedAgentID ?? store.selectedAgentID) : nil
        heard = ""
        reply = ""
        action = ""
        highlighted = []
        phase = .listening
        show()
        let askingForMic = AVAudioApplication.shared.recordPermission == .undetermined
        startTask = Task {
            // The previous recording may still be closing (a few seconds at most): wait for it first.
            while listenerStopping { try? await Task.sleep(for: .milliseconds(50)) }
            do {
                try await listener.start(contextualStrings: speechHints)
                // Given up on (see finish): the Chief has already been told; just let go of the microphone.
                if micStartAbandoned {
                    micStartAbandoned = false
                    await listener.cancel()
                    return
                }
                if case .preparing = phase { phase = .listening }
                // The system's permission dialog takes the key and mouse while it's up, so the release
                // never reaches the app and it would keep recording. Start over once it's answered.
                if askingForMic, phase == .listening {
                    await listener.cancel()
                    reply = "Microphone on. Hold to talk again."
                    phase = .replying
                    scheduleHide(after: 2.5)
                    return
                }
                // Let go during startup without the release arriving (any other reason): finish now.
                if phase == .listening, !listeningByClick, !Self.talkKeyIsDown { finish() }
            } catch {
                if micStartAbandoned { micStartAbandoned = false; return }
                phase = .error(error.localizedDescription)
                scheduleHide(after: 4)
            }
        }
    }

    private func finish() {
        guard phase == .listening || isPreparing else { return }
        phase = .thinking
        let starting = startTask
        let myTurn = turn
        Task {
            // A quick click can let go before the microphone has finished starting: wait for it, so the
            // audio engine is never stopped while it's being set up (that crashed in Core Audio). But not
            // forever: if macOS never answers the microphone request (after a rebuild changes the app's
            // signature, it can hang with no dialog), say so instead of "thinking" endlessly.
            if let starting, !(await finishes(within: .seconds(8), { await starting.value })) {
                guard turn == myTurn else { return }
                micStartAbandoned = true
                phase = .error(Self.micStuckMessage)
                scheduleHide(after: 6)
                return
            }
            listenerStopping = true
            let text = await listener.stop()
            listenerStopping = false
            // The Chief started talking again meanwhile: this answer is no longer wanted.
            guard turn == myTurn else { return }
            heard = text
            if text.isEmpty {
                reply = "10-9, Chief? Didn't catch that."
                phase = .replying
                applyVoiceSettings()
                await voice.speak(reply)
                if turn == myTurn { scheduleHide(after: 1.2) }
                return
            }
            let outcome = await dispatcher.handle(text)
            guard turn == myTurn else { return }
            reply = outcome.reply
            action = outcome.action
            if !outcome.targets.isEmpty { highlighted = Set(outcome.targets) }
            phase = .replying
            applyVoiceSettings()
            await voice.speak(outcome.reply)
            if turn == myTurn { scheduleHide(after: 1.5) }
        }
    }

    private func cancel() {
        guard phase == .listening || isPreparing else { return }
        let starting = startTask
        Task {
            await starting?.value
            await listener.cancel()
        }
        phase = .idle
        hide()
        drainAnnouncements()
    }

    /// Counts talk starts, so a reply that arrives after the Chief started talking again is dropped.
    @ObservationIgnored private var turn = 0
    /// The microphone is closing after a recording (a new one waits for it).
    @ObservationIgnored private var listenerStopping = false

    /// The microphone start was given up on and hasn't come back yet.
    @ObservationIgnored private var micStartAbandoned = false

    private static let micStuckMessage = "The microphone didn't start. Quit and reopen Rogerdat, and check "
        + "System Settings → Privacy & Security → Microphone."

    /// Right Option or the mouse button (on the talk key) is physically down right now.
    private static var talkKeyIsDown: Bool {
        // The modifier state itself: reading the key's state directly needs input-monitoring access, and
        // without it reads "up" while the key is held.
        NSEvent.modifierFlags.contains(.option) || NSEvent.pressedMouseButtons & 1 != 0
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

    // MARK: Showing

    /// The console's talk key: click to start listening, click again to send. (Right Option is
    /// press-and-hold.)
    func toggleTalk() {
        if phase == .listening || isPreparing {
            finish()
        } else {
            begin(byClick: true)
        }
    }

    /// Listening was started with a click on the talk key, so nothing is being held down.
    @ObservationIgnored private var listeningByClick = false

    /// The Chief is talking about this agent, in the app.
    func names(_ id: UUID) -> Bool { overlayVisible && inApp && highlighted.contains(id) }

    private func show() {
        if !overlayVisible { inApp = Self.appInFront && barsOnScreen > 0 }
        #if DEBUG
        if let surface = ProcessInfo.processInfo.environment["ROGERDAT_VOICE_SURFACE"] { inApp = surface == "app" }
        #endif
        if !inApp { pill.present() }
        overlayVisible = true
    }

    private func hide() {
        overlayVisible = false
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            if !self.overlayVisible { self.pill.dismiss() }
        }
    }

    /// Rogerdat is the active app and its main window is up, so its bottom bar can be seen.
    private static var appInFront: Bool {
        NSApp.isActive && NSApp.windows.contains {
            ($0.identifier?.rawValue ?? "").hasPrefix("main") && $0.isVisible && !$0.isMiniaturized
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
