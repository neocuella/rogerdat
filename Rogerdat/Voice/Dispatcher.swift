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
        /// Rogerdat's own words must be said (e.g. it's asking which project), not the brain's.
        var ownReply = false
    }

    /// An agent being created that's waiting for one answer (which project or subscription).
    private struct PendingCreate {
        var name: String, project: String?, subscription: String?, role: String, message: String?
        var asked: Date
        /// The subscriptions offered in the question, when it was "which email".
        var choices: [UUID] = []
        /// The question, to repeat when the answer doesn't match.
        var question: String?
    }
    private var pendingCreate: PendingCreate?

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
        // The answer to "which project / which subscription?" for an agent being created.
        if let pending = pendingCreate, Date.now.timeIntervalSince(pending.asked) < 120 {
            if let filled = fill(pending, with: text) {
                route = .phrase
                actions = [filled]
                return perform([filled])
            }
            // Not one of the options as heard (speech mishears names): the brain reads it against the question.
            if text.split(separator: " ").count <= 6, let question = pending.question,
               let choice = await brain.choose(question: question, options: options(for: pending), answer: text),
               let filled = fill(pending, with: choice) {
                route = .brain
                actions = [filled]
                return perform([filled])
            }
            // A short reply that isn't one of the options: ask again rather than treat it as a command.
            if text.split(separator: " ").count <= 4, DispatchParser.parseCreate(text) == nil {
                route = .phrase
                return Outcome(reply: "Didn't catch that, Chief. " + (pending.question ?? "Which one?"), ownReply: true)
            }
            pendingCreate = nil
        }
        // Creating an agent (also the very first one).
        if let create = DispatchParser.parseCreate(text) {
            route = .phrase
            actions = [create]
            return perform([create])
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
            // The brain's own words, unless it only asked for status (then the real-state report is better)
            // or Rogerdat has to ask something itself.
            if !reply.say.isEmpty && !(onlyStatus && !reply.actions.isEmpty) && !outcome.ownReply { outcome.reply = reply.say }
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
        case .create(let name, let project, let subscription, _, _):
            "create \(name) in \(project ?? "?") on \(subscription ?? "?")"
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
        case .status, .create: return
        }
        guard let line = DispatchMemory.template(reply, agents: agents, message: message) else { return }
        Radio.learn(line, for: situation)
    }

    // MARK: Context for the brain

    /// Every agent in one line each: what Dispatch's brain knows about the board.
    func board() -> String {
        // Projects and subscriptions too, so the brain can create agents with the real names.
        let projects: String = store.projects.map(\.name).joined(separator: ", ")
        let subscriptions: String = store.accounts.map { (a: Account) -> String in "\(a.provider.displayName) · \(a.label)" }
            .joined(separator: ", ")
        let setup = "PROJECTS: \(projects.isEmpty ? "(none)" : projects)\nSUBSCRIPTIONS: \(subscriptions.isEmpty ? "(none)" : subscriptions)\nAGENTS:\n"
        guard !store.agents.isEmpty else { return setup + "(no agents)" }
        return setup + store.agents.map { agent in
            let rt = store.runtime(for: agent.id)
            var parts = [agent.name, rt.status.label]
            if rt.status == .working, !rt.currentStep.isEmpty { parts.append("doing: \(rt.currentStep)") }
            if let denial = rt.pendingDenials.first { parts.append("blocked on: \(denial.summary)") }
            else if rt.status == .needsYou { parts.append("asks: \(Radio.firstSentence(rt.lastAgentMessage))") }
            if let project = store.project(agent.projectID) { parts.append("project: \(project.name)") }
            if let account = store.account(agent.accountID) { parts.append("on: \(account.provider.displayName) · \(account.label)") }
            if !agent.role.isEmpty { parts.append("role: \(agent.role)") }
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
        if let length = rt.turnLength { lines.append("Took about \(max(1, Int(length / 60))) min.") }
        return lines.joined(separator: "\n")
    }

    // MARK: Announcements

    /// Why an agent's turn that just ended isn't worth a radio call, or nil if it is. Decided as the turn ends,
    /// so a quick answer stays quick however long its call would wait behind the Chief or other calls.
    func skipReason(for agentID: UUID) -> String? {
        let level = store.dispatchSettings.announce
        guard level != .off else { return "announcements are off" }
        let rt = store.runtime(for: agentID)
        switch rt.status {
        case .done:
            // Short runs (a quick answer) aren't worth a radio call unless the Chief wants everything.
            let length = rt.turnLength ?? 0
            return level == .everything || length >= 60 ? nil : "finished in \(Int(length.rounded())) s (under a minute)"
        case .needsYou, .rateLimited, .error: return nil
        case .idle, .working, .interrupted: return "nothing to report (\(rt.status.label.lowercased()))"
        }
    }

    /// One radio call for agents whose turns ended (in the order they ended): finished runs summarized
    /// together in one brain request, then a line each for the rest. Also says who was left out, and why.
    func announcement(for agentIDs: [UUID]) async -> (text: String?, skipped: [(UUID, String)]) {
        var lines: [String?] = [], finished: [AgentConfig] = [], finishedAt: Int?
        var skipped: [(UUID, String)] = []
        for id in agentIDs {
            guard let agent = store.agent(id) else { continue }
            let rt = store.runtime(for: id)
            switch rt.status {
            case .done:
                if finishedAt == nil { finishedAt = lines.count; lines.append(nil) }
                finished.append(agent)
            case .needsYou:
                if let denial = rt.pendingDenials.first {
                    lines.append("\(agent.name) needs your OK to \(denial.summary.lowercasedFirst).")
                } else {
                    let question = Radio.firstSentence(rt.lastAgentMessage)
                    lines.append(question.isEmpty ? "\(agent.name) has traffic for you." : "\(agent.name) has traffic for you: \(question)")
                }
            case .rateLimited: lines.append("\(agent.name)'s 10-7. Out of usage on that subscription.")
            case .error: lines.append(failureLine(agent.name, reason: FailureReason(rt.statusNote), provider: providerName(agent)))
            // Busy again (the Chief sent it more) before its call came up.
            case .idle, .working, .interrupted: skipped.append((id, "\(rt.status.label.lowercased()) again before its call"))
            }
        }
        if let finishedAt {
            let fallback = finished.map { "\($0.name)'s 10-23, finished." }.joined(separator: " ")
            var summary: String?
            if brain.isAvailable {
                summary = finished.count == 1
                    ? await brain.summarize(agent: finished[0], digest: digest(for: finished[0]))
                    : await brain.summarize(runs: finished.map { ($0, digest(for: $0)) })
            }
            lines[finishedAt] = summary ?? fallback
        }
        let text = lines.compactMap { $0 }.joined(separator: " ")
        return (text.isEmpty ? nil : text, skipped)
    }

    /// One line for several agents that failed together (usually one provider having an outage).
    func failureAnnouncement(for ids: [UUID]) -> String? {
        guard store.dispatchSettings.announce != .off else { return nil }
        let failed = ids.compactMap { id in store.agent(id).map { ($0, FailureReason(store.runtime(for: id).statusNote)) } }
        guard let first = failed.first else { return nil }
        if failed.count == 1 { return failureLine(first.0.name, reason: first.1, provider: providerName(first.0)) }
        let names = Radio.join(failed.map(\.0.name))
        let providers = Set(failed.map { providerName($0.0) }), reasons = Set(failed.map { "\($0.1)" })
        if providers.count == 1, reasons == ["connection"] {
            return "\(providers.first!) is having connection trouble. \(names) stopped. Try again in a bit."
        }
        return "\(names) ran into trouble. Check the cards."
    }

    private func failureLine(_ name: String, reason: FailureReason, provider: String) -> String {
        switch reason {
        case .connection: "\(name) lost the connection to \(provider). Try again in a bit."
        case .signIn: "\(name)'s \(provider) subscription isn't signed in."
        case .threadInUse(let app): "\(name)'s thread is open in \(app ?? "another app"). Close it there, then try again."
        case .other: "\(name) ran into trouble. Check the card."
        }
    }

    private func providerName(_ agent: AgentConfig) -> String {
        store.account(agent.accountID)?.provider.displayName ?? "its subscription"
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
        Classify the Chief's spoken command for Rogerdat, an app running AI agents. \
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
        var ownReply = false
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
            case .create(let name, let project, let subscription, let role, let message):
                let result = create(name: name, project: project, subscription: subscription, role: role, message: message)
                if let id = result.id { targets.append(id) } else { ownReply = true }
                log.append(result.log)
                replies.append(result.reply)
            }
        }
        // One acknowledgement up front, then the facts: "Copy, Chief. Roberto off the board. Sofia on the board."
        let reply: String
        if replies.count == 1 { reply = replies[0] }
        else { reply = "Copy, Chief. " + replies.map(Radio.stripAck).joined(separator: " ") }
        return Outcome(reply: reply, targets: targets, action: log.joined(separator: "  ·  "), ownReply: ownReply)
    }

    /// Creates an agent from what the Chief said, or explains what's missing. Never guesses between
    /// several projects or subscriptions.
    private func create(name: String, project: String?, subscription: String?, role: String,
                        message: String?) -> (id: UUID?, log: String, reply: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        if store.agent(named: name) != nil {
            return (nil, "Create \(name): taken", "Negative, Chief. There's already a \(name). Pick another name.")
        }
        if let similar = store.similarlyNamedAgent(to: name) {
            return (nil, "Create \(name): too close to \(similar.name)",
                    "Chief, \(name) sounds too close to \(similar.name) on the radio. Pick another name.")
        }
        func pick<T>(_ items: [T], _ spoken: String?, label: (T) -> [String]) -> T? {
            if let spoken {
                let s = spoken.lowercased()
                let hits = items.filter { item in label(item).contains { $0.lowercased() == s || $0.lowercased().contains(s) } }
                return hits.count == 1 ? hits[0] : nil
            }
            return items.count == 1 ? items[0] : nil
        }
        guard let proj = pick(store.projects, project, label: { [$0.name] }) else {
            if store.projects.isEmpty {
                return (nil, "Create \(name): no projects", "Chief, there's no project yet. Add a project folder first.")
            }
            let names = Radio.join(store.projects.map(\.name), conjunction: "or")
            pendingCreate = PendingCreate(name: name, project: nil, subscription: subscription, role: role, message: message,
                                          asked: .now, question: "Which project for \(name): \(names)?")
            return (nil, "Create \(name): which project?", "Which project for \(name), Chief: \(names)?")
        }
        // Subscriptions by email, kind ("Claude") or the start of the email.
        func signedOut(_ a: Account) -> Bool { if case .signedOut = store.authStates[a.id] { true } else { false } }
        let usable = store.accounts.filter { (a: Account) -> Bool in dryRun || !signedOut(a) }
        func labels(_ a: Account) -> [String] { [a.label, a.provider.displayName, a.label.components(separatedBy: "@").first ?? ""] }
        // Said a kind that has several subscriptions ("Claude" with two emails): ask which email.
        if let spoken = subscription?.lowercased(), !spoken.hasPrefix("id:") {
            func matches(_ a: Account) -> Bool { labels(a).contains { $0.lowercased() == spoken || $0.lowercased().contains(spoken) } }
            let hits = usable.filter(matches)
            if hits.isEmpty, store.accounts.contains(where: matches) {
                return (nil, "Create \(name): \(spoken) not signed in",
                        "Chief, that subscription isn't signed in. Sign it in from Subscriptions, then call it again.")
            }
            if hits.count > 1 {
                let emails = Radio.join(hits.map { (a: Account) -> String in a.label }, conjunction: "or")
                let kind = Set(hits.map(\.provider)).count == 1 ? hits[0].provider.displayName : "subscription"
                let question = "Which \(kind) for \(name): \(emails)?"
                pendingCreate = PendingCreate(name: name, project: proj.name, subscription: nil, role: role, message: message,
                                              asked: .now, choices: hits.map(\.id), question: question)
                return (nil, "Create \(name): which \(kind)?", "Which \(kind) for \(name), Chief: \(emails)?")
            }
        }
        let chosen = subscription.flatMap { $0.hasPrefix("id:") ? UUID(uuidString: String($0.dropFirst(3))) : nil }
            .flatMap { store.account($0) }
        guard let account = chosen ?? pick(usable, subscription, label: labels) else {
            if usable.isEmpty {
                return (nil, "Create \(name): no subscriptions", "Chief, there's no signed-in subscription. Add one first.")
            }
            // Just the kind when that's enough ("Claude or Codex"), the email's start too when kinds repeat.
            let kinds = usable.map(\.provider.displayName)
            let unique = Set(kinds).count == kinds.count
            let spoken = Radio.join(usable.map { unique ? $0.provider.displayName
                                                        : "\($0.provider.displayName) \($0.label.components(separatedBy: "@").first ?? $0.label)" },
                                    conjunction: "or")
            pendingCreate = PendingCreate(name: name, project: proj.name, subscription: nil, role: role, message: message,
                                          asked: .now, question: "Which subscription for \(name): \(spoken)?")
            return (nil, "Create \(name): which subscription?", "Which subscription for \(name), Chief: \(spoken)?")
        }
        pendingCreate = nil
        // Which subscription is said back, so a misheard answer is caught at once: the kind, or the email's
        // start when the Chief has several of that kind.
        let sameKind = store.accounts.filter { $0.provider == account.provider }.count
        let on = account.provider.displayName
            + (sameKind > 1 ? " \(account.label.components(separatedBy: "@").first ?? account.label)" : "")
        guard !dryRun else {
            return (nil, "Create \(name) in \(proj.name) on \(on) (dry run)", "Copy, Chief. \(name)'s on the board in \(proj.name), on \(on).")
        }
        let agent = AgentConfig(name: name, accountID: account.id, projectID: proj.id, role: role, onWorkspace: true)
        store.addAgent(agent)
        var reply = "Copy, Chief. \(name)'s on the board in \(proj.name), on \(on)."
        var log = "Create \(name) in \(proj.name) on \(account.provider.displayName)"
        if let message, !message.isEmpty {
            store.runtime(for: agent.id).send(message)
            reply = "Copy, Chief. \(name)'s on the board in \(proj.name), on \(on), and rolling."
            log += " → \(message)"
        }
        return (agent.id, log, reply)
    }

    /// The Chief's answer ("Codex", "the tuiu project") filled into the agent waiting to be created.
    private func fill(_ pending: PendingCreate, with answer: String) -> DispatchParser.Action? {
        let a = answer.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !a.isEmpty, a.split(separator: " ").count <= 6 else { return nil }
        var p = pending
        if p.project == nil, let proj = store.projects.first(where: { a.contains($0.name.lowercased()) }) {
            p.project = proj.name
        } else if p.subscription == nil, !p.choices.isEmpty {
            // Picking among the emails offered: the full email, or its start ("alejandro").
            let offered = p.choices.compactMap { store.account($0) }
            // Any word of the email the Chief says counts: "alejandro", "the studio work one".
            func words(_ text: String) -> Set<String> {
                Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 3 })
                    .subtracting(["com", "net", "org", "the", "one", "mail", "gmail"])
            }
            let said = words(a)
            let hits = offered.filter { acc in
                let email = acc.label.lowercased()
                return a.contains(email) || !words(email).isDisjoint(with: said)
            }
            guard hits.count == 1 else { return nil }
            p.subscription = "id:" + hits[0].id.uuidString   // exactly this one (emails can repeat across kinds)
        } else if p.subscription == nil, let acc = spokenAccount(a) {
            // The kind ("Codex") when it's unique: emails can repeat across kinds.
            let sameKind = store.accounts.filter { $0.provider == acc.provider }.count
            p.subscription = sameKind == 1 ? acc.provider.displayName : acc.label
        } else {
            return nil
        }
        return .create(name: p.name, project: p.project, subscription: p.subscription, role: p.role, message: p.message)
    }

    /// The subscription an answer names, by kind or email, also when speech misheard the kind a little
    /// ("cloud" for Claude, "codecs" for Codex, "open code"). nil if it names none, or more than one kind.
    private func spokenAccount(_ answer: String) -> Account? {
        if let exact = store.accounts.first(where: {
            answer.contains($0.provider.displayName.lowercased()) || answer.contains($0.label.lowercased())
        }) { return exact }
        let words = answer.split { !$0.isLetter }.map(String.init)
        let joined = words.joined()
        let kinds = Set(store.accounts.map(\.provider)).filter { kind in
            let name = kind.displayName.lowercased()
            return joined.contains(name) || words.contains { word in
                Self.soundAlikes[kind, default: []].contains(word) || (word.count >= 5 && AppStore.editDistance(word, name) <= 1)
            }
        }
        guard kinds.count == 1, let kind = kinds.first else { return nil }
        return store.accounts.first { $0.provider == kind }
    }

    /// What speech recognition makes of the kinds' names, as heard in Dispatch's log.
    private static let soundAlikes: [Provider: Set<String>] = [
        .claude: ["cloud", "clouds", "clawed", "clod", "claud", "clode", "clot", "clock"],
        .codex: ["codecs", "kodex"],
    ]

    /// What the pending question offered, as fill() takes it: projects, the emails asked about, or the kinds
    /// (emails when a kind has several subscriptions).
    private func options(for pending: PendingCreate) -> [String] {
        if pending.project == nil { return store.projects.map(\.name) }
        if !pending.choices.isEmpty { return pending.choices.compactMap { store.account($0)?.label } }
        let kinds = store.accounts.map(\.provider)
        return Set(kinds).count == kinds.count ? store.accounts.map(\.provider.displayName) : store.accounts.map(\.label)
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

    nonisolated static func join(_ names: [String], conjunction: String = "and") -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        default: names.dropLast().joined(separator: ", ") + " \(conjunction) " + names.last!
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
