import Foundation
import FoundationModels

/// Dispatch: the main agent. Fixed command phrases handle most of what the Chief says, instantly.
/// Apple's on-device model only steps in for unusual phrasings, and only to pick the kind of action and
/// the agents; the Chief's own words are what reach the agent. Replies are short radio-style lines
/// built from real agent state, so they're instant and always accurate.
final class Dispatcher {
    struct Outcome {
        var reply: String
        var targets: [UUID] = []
        var action = ""
    }

    private let store: AppStore
    let brain: DispatchBrain
    /// Debug tests: decide and reply, but never message or stop a real agent.
    var dryRun = false

    init(store: AppStore) {
        self.store = store
        self.brain = DispatchBrain(store: store)
    }

    var unavailableReason: String? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case .unavailable(.appleIntelligenceNotEnabled): "Apple Intelligence is off, so Dispatch understands set phrases only."
        case .unavailable(.modelNotReady): "Apple's on-device model is still downloading; set phrases work meanwhile."
        case .unavailable: "This Mac can't run Apple's on-device model; set phrases still work."
        }
    }

    func handle(_ text: String) async -> Outcome {
        let started = Date()
        var route = DispatchMemory.Route.none
        var actions: [DispatchParser.Action] = []
        let outcome = await decide(text, route: &route, actions: &actions)
        DispatchMemory.log(.init(heard: text, route: route, actions: actions.map(Self.describe), reply: outcome.reply,
                                 milliseconds: Int(Date.now.timeIntervalSince(started) * 1000)))
        if route == .brain { learnReply(outcome.reply, from: actions) }
        return outcome
    }

    private func decide(_ text: String, route: inout DispatchMemory.Route,
                        actions: inout [DispatchParser.Action]) async -> Outcome {
        let roster = store.agents.map(\.name)
        guard !text.isEmpty else { return Outcome(reply: Radio.sayAgain) }
        // Radio checks and greetings: confirm Dispatch hears the Chief instead of asking to repeat.
        if Radio.isRadioCheck(text) {
            route = .phrase
            return Outcome(reply: roster.isEmpty
                ? "Loud and clear, Chief. No units on the board yet. Create an agent and I'll dispatch it."
                : Radio.loudAndClear)
        }
        // No agents yet: the brain can still explain how to set things up.
        if roster.isEmpty && !brain.isAvailable {
            return Outcome(reply: "Copy, Chief, but there are no units on the board yet. Create an agent first.")
        }
        // 1. Command phrases: instant. 2. The brain thread, if set up. 3. Apple's on-device model.
        // Questions about the app ("how do I add a subscription?") go to the brain, which has the guide.
        let asksHow = text.range(of: #"^(how|where|what|can i|is there)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        if !asksHow, let parsed = DispatchParser.parse(text, roster: roster) {
            route = .phrase
            actions = parsed
            return perform(parsed)
        }
        if brain.isAvailable, let reply = await brain.command(text, board: board()) {
            route = .brain
            actions = reply.actions
            var outcome = perform(reply.actions)
            let onlyStatus = reply.actions.allSatisfy { if case .status = $0 { true } else { false } }
            // The brain's own words, unless it only asked for status (then the real-state report is better).
            if !reply.say.isEmpty && !(onlyStatus && !reply.actions.isEmpty) { outcome.reply = reply.say }
            return outcome
        }
        if asksHow, !brain.isAvailable {
            return Outcome(reply: "Copy, Chief. To answer questions about the app, turn on my brain in Dispatch settings.")
        }
        if let action = await classify(text, roster: roster) {
            route = .onDevice
            actions = [action]
            return perform([action])
        }
        return Outcome(reply: Radio.sayAgain)
    }

    private static func describe(_ action: DispatchParser.Action) -> String {
        switch action {
        case .send(let agents, let message): "send \(agents.joined(separator: ",")): \(message)"
        case .open(let agents): "open \(agents.joined(separator: ","))"
        case .close(let agents): "close \(agents.joined(separator: ","))"
        case .stop(let agents): "stop \(agents.joined(separator: ","))"
        case .status(let agents): "status \(agents.isEmpty ? "all" : agents.joined(separator: ","))"
        }
    }

    /// Keeps a reusable version of a good brain reply, so phrase replies vary too.
    private func learnReply(_ reply: String, from actions: [DispatchParser.Action]) {
        guard actions.count == 1 else { return }
        let situation: DispatchMemory.Situation, agents: [String], message: String?
        switch actions[0] {
        case .send(let a, let m): situation = a.count == 1 ? .sendOne : .sendMany; agents = a; message = m
        case .open(let a): situation = .open; agents = a; message = nil
        case .close(let a): situation = .close; agents = a; message = nil
        case .stop(let a): situation = .stop; agents = a; message = nil
        case .status: return
        }
        guard let line = DispatchMemory.template(reply, agents: agents, message: message) else { return }
        Radio.learn(line, for: situation)
    }

    // MARK: Context for the brain

    /// Every agent in one line each: what Dispatch's brain knows about the board.
    func board() -> String {
        guard !store.agents.isEmpty else { return "(no agents)" }
        return store.agents.map { agent in
            let rt = store.runtime(for: agent.id)
            var parts = [agent.name, rt.status.label]
            if rt.status == .working, !rt.currentStep.isEmpty { parts.append("doing: \(rt.currentStep)") }
            if let denial = rt.pendingDenials.first { parts.append("blocked on: \(denial.summary)") }
            else if rt.status == .needsYou { parts.append("asks: \(Radio.firstSentence(rt.lastAgentMessage))") }
            if let project = store.project(agent.projectID) { parts.append("project: \(project.name)") }
            if let account = store.account(agent.accountID) { parts.append("on: \(account.provider.displayName) · \(account.label)") }
            if !agent.role.isEmpty { parts.append("focus: \(agent.role)") }
            if !rt.changedFiles.isEmpty { parts.append("\(rt.changedFiles.count) files changed") }
            parts.append(agent.isOnWorkspace ? "card open" : "card closed")
            return "- " + parts.joined(separator: "; ")
        }.joined(separator: "\n")
    }

    /// What one agent did in its latest run: the request, its steps, files and final message.
    func digest(for agent: AgentConfig) -> String {
        let rt = store.runtime(for: agent.id)
        let lastAsk = rt.transcript.lastIndex { $0.kind == .user } ?? 0
        let run = rt.transcript[lastAsk...]
        var lines: [String] = []
        if let ask = run.first(where: { $0.kind == .user }) { lines.append("Asked: \(ask.text.prefix(500))") }
        let steps = run.filter { $0.kind == .tool }.suffix(15).map { "- \($0.text)" }
        if !steps.isEmpty { lines.append("Steps:\n" + steps.joined(separator: "\n")) }
        if !rt.changedFiles.isEmpty {
            lines.append("Files changed: " + rt.changedFiles.suffix(12).map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
        }
        let images = run.flatMap(\.imagePaths).count
        if images > 0 { lines.append("Images created or shown: \(images)") }
        lines.append("Final message: \(rt.lastAgentMessage.prefix(1500))")
        if let started = rt.turnStartedAt { lines.append("Took about \(max(1, Int(Date.now.timeIntervalSince(started) / 60))) min.") }
        return lines.joined(separator: "\n")
    }

    // MARK: Announcements

    /// What Dispatch says on its own when an agent's turn ends, or nil to stay quiet.
    func announcement(for agentID: UUID) async -> String? {
        guard let agent = store.agent(agentID) else { return nil }
        let level = store.dispatchSettings.announce
        guard level != .off else { return nil }
        let rt = store.runtime(for: agentID)
        let minutes = rt.turnStartedAt.map { Date.now.timeIntervalSince($0) / 60 } ?? 0
        switch rt.status {
        case .done:
            // Short runs (a quick answer) aren't worth a radio call unless the Chief wants everything.
            guard level == .everything || minutes >= 1 else { return nil }
            if brain.isAvailable, let summary = await brain.summarize(agent: agent, digest: digest(for: agent)) {
                return summary
            }
            return "\(agent.name)'s 10-23, finished."
        case .needsYou:
            if let denial = rt.pendingDenials.first { return "\(agent.name) needs your OK to \(denial.summary.lowercasedFirst)." }
            let question = Radio.firstSentence(rt.lastAgentMessage)
            return question.isEmpty ? "\(agent.name) has traffic for you." : "\(agent.name) has traffic for you: \(question)"
        case .rateLimited: return "\(agent.name)'s 10-7. Out of usage on that subscription."
        case .error: return "\(agent.name) ran into trouble. Check the card."
        case .idle, .working, .interrupted: return nil
        }
    }

    // MARK: Model backup

    @Generable enum Kind { case send, open, close, stop, status, unclear }

    @Generable struct Intent {
        @Guide(description: "The single action the Chief wants") var kind: Kind
        @Guide(description: "Agent names from the roster that the Chief mentioned. Never add others.", .maximumCount(4))
        var agents: [String]
    }

    private static func classifierInstructions(roster: [String]) -> String {
        """
        Classify the Chief's spoken command for Round Table, an app running AI agents. \
        Roster: \(roster.isEmpty ? "(none)" : roster.joined(separator: ", ")).
        send = give an agent an instruction or answer. open/close = show or hide an agent's card. \
        stop = halt an agent. status = ask what an agent is doing or wants. unclear = anything else. \
        Only list agents the Chief named.
        """
    }

    private func classify(_ text: String, roster: [String]) async -> DispatchParser.Action? {
        guard SystemLanguageModel.default.availability == .available, !roster.isEmpty else { return nil }
        let session = LanguageModelSession(instructions: Self.classifierInstructions(roster: roster))
        // Safety filters can misfire on harmless phrases ("put Leo away"); treat any failure as "say again".
        guard let intent = try? await session.respond(to: text, generating: Intent.self).content else { return nil }
        let agents = intent.agents.compactMap { DispatchParser.match($0, roster: roster) }
        switch intent.kind {
        case .send where !agents.isEmpty: return .send(agents: agents, message: text)
        case .open where !agents.isEmpty: return .open(agents)
        case .close where !agents.isEmpty: return .close(agents)
        case .stop where !agents.isEmpty: return .stop(agents)
        case .status: return .status(agents)
        default: return nil
        }
    }

    // MARK: Doing it

    private func perform(_ actions: [DispatchParser.Action]) -> Outcome {
        var targets: [UUID] = [], log: [String] = [], replies: [String] = []
        func agents(_ names: [String]) -> [AgentConfig] { names.compactMap { store.agent(named: $0) } }

        for action in actions {
            switch action {
            case .send(let names, let message):
                let list = agents(names)
                for agent in list where !dryRun {
                    store.setOnWorkspace(agent.id, true)
                    store.runtime(for: agent.id).send(message)
                }
                targets += list.map(\.id)
                log.append("→ \(Radio.join(list.map(\.name))): \(message)")
                replies.append(Radio.sent(list.map(\.name)))
            case .open(let names):
                let list = agents(names)
                list.forEach { store.setOnWorkspace($0.id, true) }
                targets += list.map(\.id)
                log.append("Open \(Radio.join(list.map(\.name)))")
                replies.append(Radio.opened(list.map(\.name)))
            case .close(let names):
                let list = agents(names)
                list.forEach { store.setOnWorkspace($0.id, false) }
                targets += list.map(\.id)
                log.append("Close \(Radio.join(list.map(\.name)))")
                replies.append(Radio.closed(list.map(\.name)))
            case .stop(let names):
                let list = agents(names)
                if !dryRun { list.forEach { store.runtime(for: $0.id).stop() } }
                targets += list.map(\.id)
                log.append("Stop \(Radio.join(list.map(\.name)))")
                replies.append(Radio.stopped(list.map(\.name)))
            case .status(let names):
                let list = names.isEmpty ? store.agents : agents(names)
                targets += names.isEmpty ? [] : list.map(\.id)
                log.append(names.isEmpty ? "Status: everyone" : "Status: \(Radio.join(list.map(\.name)))")
                replies.append(names.isEmpty ? overview() : list.map { report($0, detailed: true) }.joined(separator: " "))
            }
        }
        // One acknowledgement up front, then the facts: "Copy, Chief. Roberto off the board. Sofia on the board."
        let reply: String
        if replies.count == 1 { reply = replies[0] }
        else { reply = "Copy, Chief. " + replies.map(Radio.stripAck).joined(separator: " ") }
        return Outcome(reply: reply, targets: targets, action: log.joined(separator: "  ·  "))
    }

    /// One agent's state in a sentence.
    private func report(_ agent: AgentConfig, detailed: Bool) -> String {
        let rt = store.runtime(for: agent.id)
        let name = agent.name
        switch rt.status {
        case .working:
            return "\(name)'s on it" + (rt.currentStep.isEmpty ? "." : ", \(rt.currentStep.lowercasedFirst).")
        case .needsYou:
            if let denial = rt.pendingDenials.first { return "\(name) needs your OK to \(denial.summary.lowercasedFirst)." }
            let question = Radio.firstSentence(rt.lastAgentMessage)
            return detailed && !question.isEmpty ? "\(name) asks: \(question)" : "\(name) has a question for you."
        case .done: return "\(name)'s 10-23, finished."
        case .rateLimited: return "\(name)'s 10-7, out of usage."
        case .error: return "\(name) ran into a problem."
        case .interrupted: return "\(name) was cut off. Needs a resume."
        case .idle: return "\(name)'s standing by."
        }
    }

    /// Everyone, briefest first: who needs the Chief, who's working, then the rest as a count.
    private func overview() -> String {
        guard !store.agents.isEmpty else { return "No units on the board, Chief." }
        let byStatus = Dictionary(grouping: store.agents) { store.runtime(for: $0.id).status }
        var parts: [String] = []
        let waiting = store.agents.filter { [.needsYou, .rateLimited, .error, .interrupted].contains(store.runtime(for: $0.id).status) }
        parts += waiting.map { report($0, detailed: false) }
        let working = byStatus[.working] ?? []
        if !working.isEmpty { parts.append("\(Radio.join(working.map(\.name))) \(working.count == 1 ? "is" : "are") working.") }
        let done = byStatus[.done] ?? []
        if !done.isEmpty { parts.append("\(Radio.join(done.map(\.name))) \(done.count == 1 ? "is" : "are") done.") }
        if parts.isEmpty { return "All quiet, Chief. Everyone's standing by." }
        return parts.joined(separator: " ")
    }
}

/// Dispatch's radio voice: short lines with a little variety.
enum Radio {
    static var sayAgain: String { ["10-9, Chief? Say again.", "Didn't copy, Chief. Say again?", "Come again, Chief?"].randomElement()! }

    /// Built-in lines per situation; "{agents}" is replaced with the names.
    private static let builtIn: [DispatchMemory.Situation: [String]] = [
        .sendOne: ["Copy, Chief. {agents}'s on it.", "10-4. Message to {agents}.", "Copy that. {agents}, you're up.",
                   "Roger. {agents} has it."],
        .sendMany: ["Copy, Chief. {agents} are on it.", "10-4. Message to {agents}.", "Roger. {agents}, you're up."],
        .open: ["10-4. {agents} on the board.", "Copy. Bringing up {agents}."],
        .close: ["Copy. {agents} off the board.", "10-4. {agents} cleared from the board."],
        .stop: ["Copy. {agents} standing down.", "10-4. {agents}, hold position."],
    ]
    /// Lines learned from the brain's replies (persisted).
    private static var learned = DispatchMemory.loadReplies()
    /// Recently used lines per situation, so the same line doesn't come back too soon.
    private static var recent: [DispatchMemory.Situation: [String]] = [:]

    static func learn(_ line: String, for situation: DispatchMemory.Situation) {
        var lines = learned[situation] ?? []
        guard !lines.contains(line), !(builtIn[situation] ?? []).contains(line) else { return }
        lines.append(line)
        learned[situation] = Array(lines.suffix(40))
        DispatchMemory.saveReplies(learned)
    }

    static var learnedCount: Int { learned.values.map(\.count).reduce(0, +) }

    private static func line(_ situation: DispatchMemory.Situation, _ names: [String]) -> String {
        guard !names.isEmpty else { return sayAgain }
        let pool = (builtIn[situation] ?? []) + (learned[situation] ?? [])
        let used = recent[situation] ?? []
        let choice = pool.filter { !used.contains($0) }.randomElement() ?? pool.randomElement()!
        recent[situation] = Array((used + [choice]).suffix(max(1, pool.count / 2)))
        return choice.replacingOccurrences(of: "{agents}", with: join(names))
    }

    static func sent(_ names: [String]) -> String { line(names.count == 1 ? .sendOne : .sendMany, names) }
    static func opened(_ names: [String]) -> String { line(.open, names) }
    static func closed(_ names: [String]) -> String { line(.close, names) }
    static func stopped(_ names: [String]) -> String { line(.stop, names) }

    static var loudAndClear: String {
        ["Loud and clear, Chief.", "Read you five by five, Chief.", "Loud and clear. Go ahead, Chief."].randomElement()!
    }

    /// "Hello", "can you hear me", "radio check", "testing 1 2 3"…
    nonisolated static func isRadioCheck(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        let patterns = [#"^(hello|hi|hey)([,!. ]+(hello|hi|there|dispatch|central))*[?!.]*$"#,
                        #"(can|do) you (hear|read|copy) me"#, #"radio check"#, #"^testing\b"#, #"^check,? check"#,
                        #"^(hi|hello|hey),? how are you"#, #"^are you there"#, #"how (do you )?copy"#]
        return patterns.contains { t.range(of: $0, options: .regularExpression) != nil }
    }

    /// "10-4. Sofia on the board." → "Sofia on the board."
    nonisolated static func stripAck(_ line: String) -> String {
        line.replacingOccurrences(of: #"^(Copy, Chief\.|Copy that\.|Copy\.|10-4\.)\s*"#, with: "", options: .regularExpression)
    }

    nonisolated static func join(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        default: names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }

    nonisolated static func firstSentence(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        if let end = flat.firstIndex(where: { ".?!".contains($0) }), flat.distance(from: flat.startIndex, to: end) < 220 {
            // Prefer the question itself if the message has one.
            if let q = flat.split(separator: "?").first, flat.contains("?"), q.count < 220 {
                let sentence = q.split(whereSeparator: { ".!".contains($0) }).last ?? q
                return sentence.trimmingCharacters(in: .whitespaces) + "?"
            }
            return String(flat[...end])
        }
        return String(flat.prefix(200))
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
