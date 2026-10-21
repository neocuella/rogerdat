import Foundation

/// Dispatch's optional brain: one long-running thread on a subscription the Chief picks, with a cheap,
/// fast model. It has no file or command access and no project folder; Rogerdat sends it the board
/// (and, for announcements, a digest of an agent's run) with every request. It answers in JSON, and the
/// app checks every action against the real agents before doing anything.
final class DispatchBrain {
    struct Reply {
        var say: String
        var actions: [DispatchParser.Action]
    }

    private let store: AppStore
    /// Start a fresh thread (with a recap) once the current one has used this many tokens.
    private static let rotateAfterTokens = 120_000

    init(store: AppStore) {
        self.store = store
    }

    var account: Account? {
        guard let id = store.dispatchSettings.brainAccountID, let account = store.account(id) else { return nil }
        if case .signedOut = store.authStates[id] { return nil }
        // Out of usage: step aside so voice keeps working locally.
        if let five = store.usage[id]?.fiveHour, five.current >= 98 { return nil }
        return account
    }

    var isAvailable: Bool { account != nil }

    static var folder: URL { AppStore.supportDirectory.appendingPathComponent("dispatch", isDirectory: true) }

    // MARK: Requests

    func command(_ text: String, board: String) async -> Reply? {
        let prompt = """
        BOARD
        \(board)

        CHIEF SAID: "\(text)"

        Answer with JSON only:
        {"say": "<what Dispatch says back, radio style, at most 20 words; up to 40 when explaining how to use Rogerdat>",
         "actions": [{"type": "send|open|close|stop|status", "agents": ["Name"], "message": "<for send only>"},
                     {"type": "create", "name": "<new agent's name>", "project": "<project name>",
                      "subscription": "<subscription email or kind>", "role": "<optional, only if the Chief stated one>",
                      "message": "<optional first task, only if the Chief gave one>"}]}
        To create an agent you need a new name and a project; leave project or subscription out if the Chief \
        didn't say and there's more than one (Rogerdat will ask). Never invent a role or a task.
        """
        guard let raw = await ask(prompt), let json = Self.firstJSONObject(in: raw) else { return nil }
        let roster = store.agents.map(\.name)
        var actions: [DispatchParser.Action] = []
        for item in json["actions"] as? [[String: Any]] ?? [] {
            let names = (item["agents"] as? [String] ?? []).compactMap { DispatchParser.match($0, roster: roster) }
            let message = (item["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch item["type"] as? String {
            case "send" where !names.isEmpty && !message.isEmpty: actions.append(.send(agents: names, message: message))
            case "open" where !names.isEmpty: actions.append(.open(names))
            case "close" where !names.isEmpty: actions.append(.close(names))
            case "stop" where !names.isEmpty: actions.append(.stop(names))
            case "status": actions.append(.status(names))
            case "create":
                let name = (item["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { continue }
                func text(_ key: String) -> String? { (item[key] as? String)?.trimmingCharacters(in: .whitespaces).nonEmpty }
                actions.append(.create(name: name, project: text("project"), subscription: text("subscription"),
                                       role: text("role") ?? "", message: text("message")))
            default: continue
            }
        }
        let say = (json["say"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !say.isEmpty || !actions.isEmpty else { return nil }
        return Reply(say: say, actions: actions)
    }

    /// A spoken one-liner about a finished run: what got done and the suggested next step.
    func summarize(agent: AgentConfig, digest: String) async -> String? {
        let prompt = """
        \(agent.name) just finished a run. Summarize it for the Chief as a radio call, at most 30 words: \
        start with "\(agent.name)'s 10-23", say what got done, then the next step if there is one. \
        Plain words, no markdown, no file paths.

        RUN DIGEST
        \(digest)

        Answer with JSON only: {"say": "..."}
        """
        guard let raw = await ask(prompt) else { return nil }
        let say = (Self.firstJSONObject(in: raw)?["say"] as? String) ?? raw
        let clean = say.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
        return clean.isEmpty ? nil : clean
    }

    /// Which of the offered options the Chief's answer means. The answer went through speech recognition,
    /// which mishears names ("cloud" for Claude). Returns one of `options` exactly, or nil if it's unclear.
    func choose(question: String, options: [String], answer: String) async -> String? {
        guard !options.isEmpty else { return nil }
        let prompt = """
        You asked the Chief: "\(question)" The options are: \(options.map { "\"\($0)\"" }.joined(separator: ", ")).
        He answered (by voice, through speech recognition, so names may be misheard as similar-sounding words): \
        "\(answer)". Which option did he mean? Choose one only if his answer clearly sounds like it, or names it \
        another way. If it could be more than one, or none, choose none: he'll be asked again.

        Answer with JSON only: {"choice": "<one option exactly as written, or empty>"}
        """
        guard let raw = await ask(prompt), let choice = Self.firstJSONObject(in: raw)?["choice"] as? String else { return nil }
        return options.first { $0.caseInsensitiveCompare(choice.trimmingCharacters(in: .whitespaces)) == .orderedSame }
    }

    /// Several runs that finished together, as one radio call: each agent in turn, in this order.
    func summarize(runs: [(agent: AgentConfig, digest: String)]) async -> String? {
        let names = runs.map(\.agent.name)
        let prompt = """
        \(Radio.join(names)) just finished runs at about the same time. Summarize them for the Chief as one \
        radio call, one or two sentences per agent and at most 30 words each, in this order: \(names.joined(separator: ", ")). \
        Start each agent's part with "<name>'s 10-23", say what got done, then the next step if there is one. \
        Plain words, no markdown, no file paths.

        \(runs.map { "RUN DIGEST: \($0.agent.name)\n\($0.digest)" }.joined(separator: "\n\n"))

        Answer with JSON only: {"say": "..."}
        """
        guard let raw = await ask(prompt) else { return nil }
        let say = (Self.firstJSONObject(in: raw)?["say"] as? String) ?? raw
        let clean = say.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
        return clean.isEmpty ? nil : clean
    }

    // MARK: Running the CLI

    private static let persona = """
    You are Dispatch, the radio dispatcher of Rogerdat: the Chief runs several AI coding and research \
    agents (on Claude and Codex subscriptions) and talks to you by voice. You never do the work yourself and \
    you have no tools: you only decide what Rogerdat should do and what to say back.
    - Talk like a calm police radio dispatcher: short, a few radio codes (10-4, copy, 10-23 = finished, \
    10-7 = out of service), always clear. Call the user Chief.
    - When the Chief gives an agent work, pass his instruction on in his own words; you may make it clearer, \
    but never add requirements he didn't state.
    - In "say", acknowledge briefly and name who got it; don't repeat the task back (the Chief just said it). \
    Vary your wording, e.g. "Roger, Chief. Leo's rolling." or "10-4. Ana and Rick have it."
    - Only use agent names from the board. If unsure who is meant, ask in "say" and take no action.
    - When the Chief asks how to do something in Rogerdat, answer from the guide below in "say": the steps     in plain spoken words, at most 40 words, no actions. If the guide doesn't cover it, say you're not sure     rather than guessing.
    - Always answer with a single JSON object, nothing else.

    """ + AppGuide.text

    private var process: BrainProcess?
    var onStateChange: (BrainProcess.State) -> Void = { _ in }

    /// Starts the brain's CLI ahead of time so the first spoken command doesn't wait for it.
    func warmUp() {
        guard let account else { process?.stop(); process = nil; onStateChange(.idle); return }
        currentProcess(for: account).warmUp()
    }

    private func currentProcess(for account: Account) -> BrainProcess {
        let model = store.dispatchSettings.brainModel
        if let process, process.account.id == account.id, process.model == model { return process }
        process?.stop()
        let fresh = BrainProcess(account: account, model: model, persona: Self.persona, folder: Self.folder, store: store)
        fresh.onStateChange = { [weak self] state in self?.onStateChange(state) }
        process = fresh
        return fresh
    }

    private func ask(_ prompt: String) async -> String? {
        guard let account else { return nil }
        let brain = currentProcess(for: account)
        guard let answer = await brain.ask(prompt) else { return nil }
        // Keep the thread small: past the limit, the next request starts fresh (the board is the recap).
        if answer.contextTokens > Self.rotateAfterTokens { forgetThread() }
        return answer.text
    }

    /// The next request starts a fresh brain thread.
    func forgetThread() {
        process?.stop()
        process = nil
        onStateChange(.idle)
    }

    static func firstJSONObject(in text: String) -> [String: Any]? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any]
    }
}
