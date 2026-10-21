import Foundation
import Observation

nonisolated enum AgentStatus: Equatable, Sendable {
    case idle, working, needsYou, done, error, rateLimited, interrupted

    var label: String {
        switch self {
        case .idle: "Idle"
        case .working: "Working"
        case .needsYou: "Needs you"
        case .done: "Done"
        case .error: "Error"
        case .rateLimited: "Usage limit"
        case .interrupted: "Interrupted"
        }
    }
    var needsAttention: Bool { self == .needsYou || self == .error || self == .rateLimited || self == .interrupted }
}

/// A tool call Claude's permission settings blocked during the last turn.
struct PermissionDenial: Identifiable {
    let id = UUID()
    var summary: String
    /// Rule passed to `--allowedTools` to permit it, e.g. `Bash(npm install)` or `WebFetch`.
    var rule: String
}

nonisolated struct TranscriptItem: Identifiable, Sendable {
    /// Shown in the conversation views; tool calls and thinking are kept for status and summaries only.
    var isConversation: Bool { kind != .tool && kind != .thinking }

    /// Image files this item shows: an image item's path, or images embedded in a reply (![…](path)).
    var imagePaths: [String] {
        switch kind {
        case .image: [text]
        case .assistant: ImagePaths.inMarkdown(text)
        default: []
        }
    }


    nonisolated enum Kind: Sendable { case user, assistant, thinking, tool, notice, error, image }
    let id = UUID()
    var kind: Kind
    var text: String
    var detail: String = ""
    var output: String = ""
    var failed = false
}

/// Live state for one agent (one CLI thread). Claude runs as a long-lived stream-json process;
/// Codex runs one `codex exec` process per turn and resumes the thread by id.
@Observable
final class AgentRuntime {
    let agentID: UUID
    @ObservationIgnored private weak var store: AppStore?

    var status: AgentStatus = .idle
    var currentStep = ""
    var statusNote = ""
    /// A Codex message refused because the thread is open in another app (ThreadLock): sent again in a fork
    /// of the thread, on request ("Continue in a New Thread").
    var refusedInOpenThread: String?
    var transcript: [TranscriptItem] = []
    var changedFiles: [String] = []
    var turnStartedAt: Date?
    /// When the last turn ended (nil while one runs): Dispatch judges a turn by its real length, however long
    /// its radio call waits.
    var turnEndedAt: Date?
    var pendingDenials: [PermissionDenial] = []
    /// How full this thread's context window is, when the CLI has reported it.
    var context: ContextUsage?

    /// Agents are told to start a message with this when they need the user. Works for Claude and Codex.
    nonisolated static let needsInputMarker = "[[needs-input]]"

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var stdin: FileHandle?
    @ObservationIgnored private var readerTask: Task<Void, Never>?
    @ObservationIgnored private var stderrTail: [String] = []
    @ObservationIgnored private var toolItemIndex: [String: Int] = [:]
    @ObservationIgnored private var codexQueue: [String] = []
    /// The message of the Codex turn running (or last run).
    @ObservationIgnored private var lastCodexMessage = ""
    /// The OpenCode model's context window for this turn (from the model list), for the context battery.
    @ObservationIgnored private var openCodeWindow: Int?
    /// Bumped on every launch so callbacks from a replaced process are ignored.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var turnAskedForInput = false
    /// "Allow once" rules: used for the next launch only, then the process is restarted without them.
    @ObservationIgnored private var oneTimeRules: [String] = []
    @ObservationIgnored private var relaunchBeforeNextTurn = false
    @ObservationIgnored private var historyRequested = false
    @ObservationIgnored private var threadWatcher: FileWatcher?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// Saved history not shown yet, newest first: the rest of the current thread, then earlier threads.
    @ObservationIgnored private var olderHistory: [HistorySource] = []
    /// An earlier page is being read (shown as "Loading" at the top of the conversation).
    private(set) var loadingOlderHistory = false
    @ObservationIgnored private var olderHistoryRequestedAgain = false
    /// There's earlier saved history to load when the conversation is scrolled to the top.
    var hasOlderHistory = false

    private struct HistorySource {
        var account: Account
        var sessionID: String
        /// Shown below this thread's history when it's an earlier subscription's thread.
        var divider: String?
        var cursor: HistoryLoader.Cursor?
        var started = false
    }

    @ObservationIgnored private var restoredMessage = ""

    init(agentID: UUID, store: AppStore) {
        self.agentID = agentID
        self.store = store
        if let saved = store.agent(agentID)?.savedState { restore(saved) }
    }

    private func restore(_ saved: SavedAgentState) {
        restoredMessage = saved.message
        switch saved.kind {
        case .question:
            status = .needsYou
            statusNote = "Has a question"
        case .permission:
            status = .needsYou
            statusNote = "Blocked by permissions (\(saved.denials.count))"
            pendingDenials = saved.denials.map { PermissionDenial(summary: $0.summary, rule: $0.rule) }
        case .interrupted:
            status = .interrupted
            statusNote = "Stopped when Rogerdat closed"
        case .limit:
            status = .rateLimited
            statusNote = "Hit the usage limit \(saved.date.formatted(.relative(presentation: .named)))"
        }
    }

    /// Persists the part of the current state that should survive a restart.
    private func persistState() {
        let saved: SavedAgentState? = switch status {
        case .working, .interrupted: SavedAgentState(kind: .interrupted)
        case .needsYou where !pendingDenials.isEmpty:
            SavedAgentState(kind: .permission, denials: pendingDenials.map { .init(summary: $0.summary, rule: $0.rule) })
        case .needsYou: SavedAgentState(kind: .question, message: lastAgentMessage)
        case .rateLimited: SavedAgentState(kind: .limit)
        case .idle, .done, .error: nil
        }
        let current = store?.agent(agentID)?.savedState
        // Compare without the timestamp so a usage limit keeps the time it first happened.
        guard current?.kind != saved?.kind || current?.message != saved?.message
                || current?.denials != saved?.denials else { return }
        store?.updateAgent(agentID) { $0.savedState = saved }
    }

    /// Focus, permissions or model changed. Claude reads them at launch, so restart it on the same thread:
    /// now if idle, or before the next message if it's mid-task. Codex reads them every turn already.
    func settingsChanged() {
        guard isRunning, store?.account(store?.agent(agentID)?.accountID ?? UUID())?.provider == .claude else { return }
        if status == .working { relaunchBeforeNextTurn = true } else { restartProcessQuietly() }
    }

    /// Claude: context in use = the latest request's input (incl. cache) + output. The window size comes from
    /// the turn result's modelUsage; until then assume the standard 200k.
    private func noteClaudeContext(_ usage: [String: Any]?, window: Int?) {
        var current = context ?? ContextUsage(used: 0, window: 200_000)
        if let usage {
            let keys = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"]
            current.used = keys.compactMap { (usage[$0] as? NSNumber)?.intValue }.reduce(0, +)
        }
        if let window { current.window = window }
        else if current.used > current.window { current.window = ContextUsage.claudeWindowGuess(used: current.used) }
        context = current
    }

    /// Adds a generated image to the conversation once (skipped if a reply already embeds it).
    private func addImage(_ raw: String, caption: String) {
        let path = ImagePaths.normalize(raw)
        guard FileManager.default.fileExists(atPath: path),
              !transcript.contains(where: { $0.imagePaths.map(ImagePaths.normalize).contains(path) }) else { return }
        append(TranscriptItem(kind: .image, text: path, detail: caption))
        store?.log(agentID, .finished, "created an image")
    }

    /// Codex saves generated images in <CODEX_HOME>/generated_images/<thread>/; pick up any new ones.
    private func collectGeneratedImages() {
        guard let store, let agent = store.agent(agentID), let sid = agent.sessionID,
              let account = store.account(agent.accountID), account.provider == .codex else { return }
        let folder = URL(fileURLWithPath: account.configDir).appendingPathComponent("generated_images/\(sid)")
        let since = turnStartedAt ?? .distantPast
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files.filter({ ImagePaths.isImage($0.path) }).sorted(by: { $0.path < $1.path }) {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified >= since.addingTimeInterval(-5) { addImage(file.path, caption: "") }
        }
    }

    /// Codex writes context and limits to the thread file, not the --json stream; read them after each turn.
    private func refreshCodexUsage() {
        guard let store, let agent = store.agent(agentID), let sid = agent.sessionID,
              let account = store.account(agent.accountID) else { return }
        let home = account.configDir
        Task {
            let (usage, context) = await Task.detached { () -> (AccountUsage?, ContextUsage?) in
                guard let file = UsageParser.codexThreadFile(codexHome: home, sessionID: sid),
                      let payload = UsageParser.lastCodexTokenCount(in: file) else { return (nil, nil) }
                return UsageParser.codex(tokenCount: payload)
            }.value
            if let context { self.context = context }
            if let usage { store.recordUsage(account.id, usage) }
        }
    }

    /// Continues a turn that was cut off when the app closed.
    /// The message refused in a thread open elsewhere, sent in a fork of it: the agent carries on there with
    /// the whole history, and the old thread stays as it is in the other app.
    func continueInNewThread() {
        guard let text = refusedInOpenThread, let store, let agent = store.agent(agentID),
              let account = store.account(agent.accountID), let project = store.project(agent.projectID) else { return }
        append(TranscriptItem(kind: .notice, text: "Continued in a new thread"))
        store.log(agentID, .sent, text)
        beginTurn()
        threadWatcher = nil   // the fork is another thread: watched once its file exists
        runCodexTurn(text, agent: agent, account: account, project: project, fork: true)
    }

    func resume() {
        send("Please continue where you left off. Your last turn was interrupted.")
    }

    var isRunning: Bool { process?.isRunning == true }

    /// How long the last turn took (so far, while one runs).
    var turnLength: TimeInterval? {
        turnStartedAt.map { (turnEndedAt ?? .now).timeIntervalSince($0) }
    }

    /// Renames the thread in its CLI's own records (ThreadNames), so the provider's apps show it too.
    /// Returns why it couldn't, or nil.
    func renameThread(_ name: String) async -> String? {
        guard let store, let agent = store.agent(agentID), let sid = agent.sessionID,
              let account = store.account(agent.accountID) else { return "This thread hasn't started yet." }
        guard status != .working else { return "\(agent.name) is working. Rename the thread once it's done." }
        let failure: String?
        switch account.provider {
        case .claude:
            // A running Claude keeps the old name in memory and writes it back to the file: stopped first,
            // it starts again on the next message and reads the new name.
            if let old = process {
                restartProcessQuietly()
                for _ in 0..<30 where old.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
            }
            failure = await Task.detached {
                guard let file = HistoryLoader.threadFile(account: account, sessionID: sid) else {
                    return "Couldn't find the thread's file."
                }
                return ThreadNames.setClaude(file: file, sessionID: sid, name: name) ? nil : "Couldn't write to the thread's file."
            }.value
        case .codex:
            failure = await ThreadNames.setCodex(account: account, threadID: sid, name: name)
        case .opencode:
            failure = "OpenCode threads can't be renamed from Rogerdat yet."
        }
        if failure == nil { store.updateAgent(agentID) { $0.threadTitle = name } }
        return failure
    }

    // MARK: Public

    func send(_ text: String) {
        guard let store, let agent = store.agent(agentID),
              let account = store.account(agent.accountID),
              let project = store.project(agent.projectID) else { return }

        // Codex and OpenCode run one process per turn: a message sent mid-turn waits for the next one.
        if account.provider != .claude && isRunning {
            codexQueue.append(text)
            append(TranscriptItem(kind: .user, text: text, detail: "queued"))
            return
        }

        append(TranscriptItem(kind: .user, text: text))
        store.log(agentID, .sent, text)
        beginTurn()
        switch account.provider {
        case .claude: sendClaude(text, agent: agent, account: account, project: project)
        case .codex: runCodexTurn(text, agent: agent, account: account, project: project)
        case .opencode: runOpenCodeTurn(text, agent: agent, account: account, project: project)
        }
    }

    /// `keepSavedState` is used when the app quits, so a running turn is remembered as interrupted.
    func stop(keepSavedState: Bool = false) {
        codexQueue.removeAll()
        generation += 1
        try? stdin?.close()
        stdin = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        if status == .working {
            status = .idle
            currentStep = ""
            append(TranscriptItem(kind: .notice, text: "Stopped"))
        }
        if keepSavedState { return }
        if status == .interrupted { status = .idle }
        persistState()
    }

    /// Grants a blocked permission and asks the agent to continue. Claude reads permission rules at launch,
    /// so the process is restarted on the same thread with the new rule.
    func allow(_ denial: PermissionDenial, always: Bool) {
        if always {
            store?.updateAgent(agentID) { agent in
                var rules = agent.allowedTools ?? []
                if !rules.contains(denial.rule) { rules.append(denial.rule) }
                agent.allowedTools = rules
            }
        } else {
            oneTimeRules.append(denial.rule)
        }
        pendingDenials.removeAll { $0.id == denial.id }
        guard pendingDenials.isEmpty else { return }
        restartProcessQuietly()
        send("Permission granted. Please continue where you left off.")
    }

    private func restartProcessQuietly() {
        generation += 1
        try? stdin?.close()
        stdin = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    /// Rebuilds the conversation from the CLI's own saved thread, so history survives restarts and
    /// threads started elsewhere (Terminal, desktop app) show their past. Only the latest part is read
    /// here; earlier parts load as the conversation is scrolled up (`loadOlderHistory`).
    func loadHistoryIfNeeded() {
        guard !historyRequested, let store, let agent = store.agent(agentID) else { return }
        // Asked once, even with no thread yet: a thread started here is all on screen already, and reading
        // its file once it exists would add the conversation a second time.
        historyRequested = true
        // Newest first: the current thread, then earlier subscriptions' threads (if the agent moved).
        var queue: [HistorySource] = []
        if let sid = agent.sessionID, let account = store.account(agent.accountID) {
            queue.append(HistorySource(account: account, sessionID: sid, divider: nil))
        }
        for previous in (agent.previousThreads ?? []).reversed() {
            if let account = store.account(previous.accountID) {
                queue.append(HistorySource(account: account, sessionID: previous.sessionID,
                                           divider: "Moved from \(previous.accountLabel)"))
            }
        }
        guard !queue.isEmpty else { return }
        olderHistory = queue
        hasOlderHistory = true
        Task {
            await loadOlderHistory()
            watchThread()
        }
    }

    // MARK: Outside changes

    /// Watches the current thread's file, so turns run elsewhere on the same thread (the Codex app, the
    /// CLI in Terminal) show up here as they're written, not only after a restart.
    private func watchThread() {
        threadWatcher = nil
        guard let store, let agent = store.agent(agentID), let sid = agent.sessionID,
              let account = store.account(agent.accountID) else { return }
        Task {
            guard let file = await Task.detached(operation: { HistoryLoader.threadFile(account: account, sessionID: sid) }).value
            else { return }
            threadWatcher = FileWatcher(url: file) { [weak self] in self?.threadFileChanged() }
        }
    }

    /// The thread file grew: add what's new since the last message shown (after a short pause, so a burst of
    /// writes is read once). Turns Rogerdat runs itself are already on screen, so they add nothing.
    private func threadFileChanged() {
        refreshTask?.cancel()
        refreshTask = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let store, let agent = store.agent(agentID), let sid = agent.sessionID,
                  let account = store.account(agent.accountID) else { return }
            let page = await Task.detached { HistoryLoader.load(account: account, sessionID: sid) }.value
            guard !Task.isCancelled else { return }
            let added = Self.newItems(in: page.items, after: transcript)
            guard !added.isEmpty else { return }
            transcript.append(contentsOf: added)
            if let last = page.context { context = last }
            for file in page.changedFiles where !changedFiles.contains(file) { changedFiles.append(file) }
        }
    }

    /// What the saved thread has beyond what's shown: everything after the last message both agree on (the
    /// last user or agent message on screen, found in the file), minus what's already shown after it.
    nonisolated static func newItems(in saved: [TranscriptItem], after shown: [TranscriptItem]) -> [TranscriptItem] {
        func key(_ item: TranscriptItem) -> String { "\(item.kind)|\(item.text.trimmingCharacters(in: .whitespacesAndNewlines))" }
        guard let anchorIndex = shown.lastIndex(where: { $0.kind == .user || $0.kind == .assistant }) else {
            return shown.isEmpty ? saved : []
        }
        let anchor = key(shown[anchorIndex])
        guard let savedIndex = saved.lastIndex(where: { key($0) == anchor }) else { return [] }
        // (The loader's own notes, like "Saved history above", aren't messages: never added again.)
        let savedTail = saved[(savedIndex + 1)...].filter { $0.kind != .notice }
        let shownTail = shown[(anchorIndex + 1)...].filter { $0.kind != .notice }
        guard savedTail.count > shownTail.count else { return [] }
        return Array(savedTail.dropFirst(shownTail.count))
    }

    /// Adds the next earlier part of saved history above the conversation: at least `minimumMessages`
    /// messages (file pages can hold only a few when they're mostly tool output), or the rest if fewer.
    func loadOlderHistory() async {
        // Asked again mid-load (the top of the conversation is still in view): load the next page after this one.
        guard !loadingOlderHistory else { olderHistoryRequestedAgain = true; return }
        loadingOlderHistory = true
        defer {
            loadingOlderHistory = false
            hasOlderHistory = !olderHistory.isEmpty
            if olderHistoryRequestedAgain {
                olderHistoryRequestedAgain = false
                if hasOlderHistory { Task { await loadOlderHistory() } }
            }
        }
        let minimumMessages = 30
        var collected: [TranscriptItem] = []
        defer { if !collected.isEmpty { transcript = collected + transcript } }
        while var source = olderHistory.first {
            let account = source.account, sid = source.sessionID, cursor = source.cursor
            let page = await Task.detached { HistoryLoader.load(account: account, sessionID: sid, before: cursor) }.value
            var items = page.items
            if !source.started {
                source.started = true
                if let divider = source.divider, !items.isEmpty {
                    items.append(TranscriptItem(kind: .notice, text: divider))
                }
                if source.divider == nil {
                    // The current thread's latest page: its context use and the files it changed.
                    if context == nil, let last = page.context { context = last }
                    for file in page.changedFiles where !changedFiles.contains(file) { changedFiles.append(file) }
                }
            }
            if let more = page.more {
                source.cursor = more
                olderHistory[0] = source
            } else {
                olderHistory.removeFirst()
            }
            collected = items + collected
            if collected.filter(\.isConversation).count >= minimumMessages { return }
        }
    }

    /// Moves this agent to another subscription: the old thread is kept for history, a new thread starts
    /// there, optionally with a handoff summary built from the old conversation (works even if the old
    /// subscription is out of usage, since nothing is asked of it).
    func move(to account: Account, model: String, sendHandoff: Bool) {
        guard let store, let agent = store.agent(agentID), let oldAccount = store.account(agent.accountID),
              let project = store.project(agent.projectID) else { return }
        let handoff = Self.handoff(agent: agent, from: oldAccount, project: project, transcript: transcript,
                                   changedFiles: changedFiles, status: status, statusNote: statusNote,
                                   currentStep: currentStep, pendingDenials: pendingDenials)
        stop()
        store.updateAgent(agentID) {
            if let sid = $0.sessionID {
                $0.previousThreads = ($0.previousThreads ?? []) +
                    [PreviousThread(accountID: oldAccount.id, sessionID: sid, accountLabel: oldAccount.label)]
            }
            $0.accountID = account.id
            $0.sessionID = nil
            $0.threadTitle = ""
            $0.model = model
            $0.savedState = nil
        }
        status = .idle
        statusNote = ""
        pendingDenials = []
        append(TranscriptItem(kind: .notice, text: "Moved from \(oldAccount.label) to \(account.label)"))
        store.log(agentID, .moved, "\(oldAccount.label) → \(account.label)")
        if sendHandoff { send(handoff) }
    }

    /// Plain-text briefing for the new thread: what was asked, latest progress, files, and where it stopped.
    nonisolated static func handoff(agent: AgentConfig, from account: Account, project: Project,
                                    transcript: [TranscriptItem], changedFiles: [String], status: AgentStatus,
                                    statusNote: String, currentStep: String,
                                    pendingDenials: [PermissionDenial]) -> String {
        func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) + "…" : s }
        var lines = ["You are continuing work that started in an earlier session on another subscription "
                     + "(\(account.provider.displayName) · \(account.label)), which stopped"
                     + (status == .rateLimited ? " because it hit its usage limit." : ".")
                     + " Project folder: \(project.path)"]
        let asks = transcript.filter { $0.kind == .user }.suffix(8)
        if !asks.isEmpty {
            lines.append("\nWhat the user asked, in order:")
            lines += asks.map { "- " + clip($0.text.replacingOccurrences(of: "\n", with: " "), 400) }
        }
        let progress = transcript.filter { $0.kind == .assistant }.suffix(3)
        if !progress.isEmpty {
            lines.append("\nLatest progress from the previous session:")
            lines += progress.map { "- " + clip($0.text, 800) }
        }
        if !changedFiles.isEmpty {
            lines.append("\nFiles it changed:")
            lines += changedFiles.suffix(30).map { "- \($0)" }
        }
        var stopped: [String] = []
        if !currentStep.isEmpty { stopped.append("It was in the middle of: \(currentStep).") }
        if status == .needsYou, pendingDenials.isEmpty, let q = progress.last { stopped.append("It was waiting for the user's answer to: \(clip(q.text, 300))") }
        if !pendingDenials.isEmpty { stopped.append("It was blocked by permissions on: " + pendingDenials.map(\.summary).joined(separator: ", ")) }
        if status == .error, !statusNote.isEmpty { stopped.append("It ended with an error: \(statusNote)") }
        if !stopped.isEmpty { lines.append("\nWhere it stopped:"); lines += stopped.map { "- " + $0 } }
        lines.append("\nPick up from here. Check the current state of the files before editing, since the work above "
                     + "may be partly done. If anything is unclear, ask the user.")
        return lines.joined(separator: "\n")
    }

    func openInTerminal() {
        guard let store, let agent = store.agent(agentID),
              let account = store.account(agent.accountID),
              let project = store.project(agent.projectID) else { return }
        stop()
        // Full path: a Terminal shell may not list the folder the app installed it in.
        let exe = Shell.resolve(account.provider.binaryName).map(Shell.quote) ?? account.provider.binaryName
        let command: String
        if let sid = agent.sessionID {
            command = switch account.provider {
            case .claude: "\(exe) --resume \(sid)"
            case .codex: "\(exe) resume \(sid)"
            case .opencode: "\(exe) --session \(sid)"
            }
        } else {
            command = exe
        }
        do {
            try Shell.openInTerminal(command: command, account: account, cwd: project.path, title: agent.name)
        } catch {
            fail(error.localizedDescription)
        }
    }

    // MARK: Turn bookkeeping

    private func beginTurn() {
        refusedInOpenThread = nil
        status = .working
        currentStep = "Starting"
        statusNote = ""
        turnStartedAt = .now
        turnEndedAt = nil
        stderrTail.removeAll()
        turnAskedForInput = false
        pendingDenials.removeAll()
        restoredMessage = ""
        // Saved as "interrupted" up front, so quitting mid-turn is remembered.
        persistState()
    }

    private func finishTurn(resultText: String, isError: Bool, permissionDenials: Int = 0) {
        turnEndedAt = .now
        defer {
            persistState()
            store?.agentTurnEnded(agentID)
            // A thread started here has a file by now: watch it for turns run elsewhere.
            if threadWatcher == nil { watchThread() }
        }
        if !oneTimeRules.isEmpty {
            oneTimeRules.removeAll()
            relaunchBeforeNextTurn = true
        }
        currentStep = ""
        if isError {
            let limited = resultText.localizedCaseInsensitiveContains("limit")
            status = limited ? .rateLimited : .error
            if resultText.localizedCaseInsensitiveContains("not logged in") {
                statusNote = "Account not signed in"
            } else {
                statusNote = limited ? "Hit the usage limit" : clip(resultText)
            }
        } else if permissionDenials > 0 {
            status = .needsYou
            statusNote = "Blocked by permissions (\(permissionDenials))"
        } else if turnAskedForInput {
            status = .needsYou
            statusNote = "Has a question"
        } else {
            status = .done
            statusNote = ""
        }
    }

    private func fail(_ message: String) {
        turnEndedAt = .now
        status = .error
        currentStep = ""
        statusNote = clip(message)
        append(TranscriptItem(kind: .error, text: message))
        persistState()
        store?.agentTurnEnded(agentID)
    }

    /// Adds an agent message, stripping the needs-input marker and remembering that it was used.
    private func appendAssistant(_ raw: String) {
        var text = raw
        if text.contains(Self.needsInputMarker) {
            turnAskedForInput = true
            text = text.replacingOccurrences(of: Self.needsInputMarker, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !text.isEmpty { append(TranscriptItem(kind: .assistant, text: text)) }
    }

    var lastAgentMessage: String {
        transcript.last { $0.kind == .assistant }?.text ?? restoredMessage
    }

    private func append(_ item: TranscriptItem) {
        transcript.appendMergingThinking(item)
        // A very long live session keeps the newest lines in memory; the CLI's saved thread keeps them all.
        if transcript.count > 1500 { transcript.removeFirst(300) }
    }

    private func noteChangedFile(_ path: String?) {
        guard let path, !path.isEmpty, !changedFiles.contains(path) else { return }
        changedFiles.append(path)
        store?.log(agentID, .edited, (path as NSString).lastPathComponent)
    }

    // MARK: Process plumbing

    private func launch(executable: String, args: [String], account: Account, cwd: String,
                        keepStdinOpen: Bool, extraEnv: [String: String] = [:], onLine: @escaping @MainActor @Sendable (String) -> Void,
                        onExit: @escaping @MainActor @Sendable (Int32) -> Void) -> Bool {
        generation += 1
        let launchGeneration = generation
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.environment = Shell.environment(for: account).merging(extraEnv) { _, new in new }
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)

        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        if keepStdinOpen {
            let input = Pipe()
            process.standardInput = input
            stdin = input.fileHandleForWriting
        } else {
            process.standardInput = FileHandle.nullDevice
        }

        let reader = Task {
            for await line in out.fileHandleForReading.lines where self.generation == launchGeneration {
                onLine(line)
            }
        }
        readerTask = reader
        Task {
            for await line in err.fileHandleForReading.lines {
                self.stderrTail.append(line)
                if self.stderrTail.count > 20 { self.stderrTail.removeFirst() }
            }
        }

        process.terminationHandler = { proc in
            let code = proc.terminationStatus
            Task { @MainActor in
                await reader.value
                if self.generation == launchGeneration { onExit(code) }
            }
        }

        do {
            try process.run()
            self.process = process
            return true
        } catch {
            reader.cancel()
            fail("Could not start \(executable): \(error.localizedDescription)")
            return false
        }
    }

    // MARK: Claude

    private func sendClaude(_ text: String, agent: AgentConfig, account: Account, project: Project) {
        if relaunchBeforeNextTurn {
            relaunchBeforeNextTurn = false
            restartProcessQuietly()
        }
        if !isRunning || stdin == nil {
            guard launchClaude(agent: agent, account: account, project: project) else { return }
        }
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": text]]
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(UInt8(ascii: "\n"))
        do { try stdin?.write(contentsOf: data) } catch { fail("Could not send message: \(error.localizedDescription)") }
    }

    private func launchClaude(agent: AgentConfig, account: Account, project: Project) -> Bool {
        guard let exe = Shell.resolve("claude") else { fail("Claude Code isn't installed on this Mac. Install it from this agent's subscription page."); return false }
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
        if let sid = agent.sessionID {
            args += ["--resume", sid]
        } else {
            args += ["--session-id", UUID().uuidString.lowercased()]
            // Unique per thread, so a moved agent never collides with the worktree its old thread used.
            if agent.isolated { args += ["--worktree", "\(agent.name.lowercased())-\(UUID().uuidString.prefix(4).lowercased())"] }
        }
        let mode = switch agent.preset {
        case .readOnly: "plan"
        case .standard: "acceptEdits"
        case .free: "bypassPermissions"
        }
        args += ["--permission-mode", mode]
        args += ["--append-system-prompt", rolePrompt(agent)]
        if !agent.model.isEmpty { args += ["--model", agent.model] }
        if let effort = agent.effort { args += ["--effort", effort] }
        let rules = (agent.allowedTools ?? []) + oneTimeRules
        if !rules.isEmpty { args += ["--allowedTools"] + rules }

        return launch(executable: exe, args: args, account: account, cwd: project.path, keepStdinOpen: true,
                      onLine: { [weak self] in self?.handleClaudeLine($0) },
                      onExit: { [weak self] code in self?.claudeExited(code) })
    }

    private func claudeExited(_ code: Int32) {
        process = nil
        stdin = nil
        if status == .working {
            fail(stderrTail.suffix(5).joined(separator: "\n").nonEmpty ?? "claude exited with code \(code)")
        }
    }

    private func handleClaudeLine(_ line: String) {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let type = obj["type"] as? String else { return }
        switch type {
        case "system":
            if obj["subtype"] as? String == "init", let sid = obj["session_id"] as? String {
                // Resumed, yet another ID: the thread was open in another Claude app (Claude Desktop), so Claude
                // carries on in a copy. Said on the card; the original stays as it is there.
                if let agent = store?.agent(agentID), let old = agent.sessionID, old != sid,
                   let account = store?.account(agent.accountID) {
                    let place = ClaudeSessions.holder(configDir: account.configDir, sessionID: old) ?? "another Claude app"
                    append(TranscriptItem(kind: .notice, text: "Continued in a copy of the thread: the original is open in \(place)"))
                }
                saveSessionID(sid)
                currentStep = "Thinking"
            } else if obj["subtype"] as? String == "api_retry" {
                // Claude retrying a failed request on its own: progress on the card, not the end of the turn.
                let attempt = (obj["attempt"] as? NSNumber)?.intValue ?? 1
                let tries = (obj["max_retries"] as? NSNumber).map { "/\($0.intValue)" } ?? ""
                let wait = (obj["retry_delay_ms"] as? NSNumber).map { " in \(max(1, $0.intValue / 1000))s" } ?? ""
                currentStep = "Retrying Claude (\(attempt)\(tries))\(wait)…"
            }
        case "assistant":
            guard let message = obj["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]] else { return }
            if let usage = message["usage"] as? [String: Any] { noteClaudeContext(usage, window: nil) }
            for block in content { handleClaudeBlock(block) }
        case "rate_limit_event":
            if let info = obj["rate_limit_info"] as? [String: Any], let accountID = store?.agent(agentID)?.accountID {
                store?.recordUsage(accountID, UsageParser.claude(rateLimitInfo: info, merging: store?.usage[accountID]))
            }
        case "user":
            guard let message = obj["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]] else { return }
            for block in content where block["type"] as? String == "tool_result" {
                guard let id = block["tool_use_id"] as? String, let index = toolItemIndex[id],
                      index < transcript.count else { continue }
                transcript[index].output = clip(Self.flatten(block["content"]), max: 4000)
                transcript[index].failed = block["is_error"] as? Bool == true
            }
            currentStep = "Thinking"
        case "result":
            if let models = obj["modelUsage"] as? [String: [String: Any]],
               let window = models.values.compactMap({ ($0["contextWindow"] as? NSNumber)?.intValue }).max() {
                noteClaudeContext(nil, window: window)
            }
            let text = obj["result"] as? String ?? ""
            let isError = obj["is_error"] as? Bool == true || (obj["subtype"] as? String ?? "success") != "success"
            let denials = (obj["permission_denials"] as? [[String: Any]]) ?? []
            pendingDenials = denials.map { denial in
                let tool = denial["tool_name"] as? String ?? "tool"
                let input = denial["tool_input"] as? [String: Any] ?? [:]
                let command = input["command"] as? String
                let rule = tool == "Bash" && command != nil ? "Bash(\(command!))" : tool
                return PermissionDenial(summary: Self.describeClaudeTool(tool, input), rule: rule)
            }
            if isError { append(TranscriptItem(kind: .error, text: text.nonEmpty ?? "Turn failed")) }
            finishTurn(resultText: text, isError: isError, permissionDenials: denials.count)
        default:
            break
        }
    }

    private func handleClaudeBlock(_ block: [String: Any]) {
        switch block["type"] as? String {
        case "text":
            if let text = block["text"] as? String { appendAssistant(text) }
        case "thinking":
            if let text = block["thinking"] as? String, !text.isEmpty {
                append(TranscriptItem(kind: .thinking, text: "Thinking", detail: text))
            }
        case "tool_use":
            let name = block["name"] as? String ?? "tool"
            let input = block["input"] as? [String: Any] ?? [:]
            let summary = Self.describeClaudeTool(name, input)
            currentStep = summary
            if ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(name) {
                noteChangedFile((input["file_path"] ?? input["notebook_path"]) as? String)
            }
            append(TranscriptItem(kind: .tool, text: summary, detail: Self.prettyJSON(input)))
            if let id = block["id"] as? String { toolItemIndex[id] = transcript.count - 1 }
        default:
            break
        }
    }

    nonisolated static func describeClaudeTool(_ name: String, _ input: [String: Any]) -> String {
        func s(_ key: String) -> String { input[key] as? String ?? "" }
        func file(_ key: String) -> String { (s(key) as NSString).lastPathComponent }
        switch name {
        case "Bash": return "Running: " + (s("description").nonEmpty ?? s("command"))
        case "Read": return "Reading \(file("file_path"))"
        case "Edit", "MultiEdit": return "Editing \(file("file_path"))"
        case "Write": return "Writing \(file("file_path"))"
        case "Grep", "Glob": return "Searching \(s("pattern"))"
        case "WebSearch": return "Searching the web: \(s("query"))"
        case "WebFetch": return "Reading \(s("url"))"
        case "Task", "Agent": return "Delegating: \(s("description"))"
        case "TodoWrite":
            let todos = input["todos"] as? [[String: Any]] ?? []
            let active = todos.first { $0["status"] as? String == "in_progress" }
            return (active?["activeForm"] ?? active?["content"]) as? String ?? "Planning"
        default:
            if name.hasPrefix("mcp__") {
                let parts = name.split(separator: "_", omittingEmptySubsequences: true)
                return "Using \(parts.dropFirst().joined(separator: " "))"
            }
            return "Using \(name)"
        }
    }

    // MARK: Codex

    /// `fork`: in a copy of the thread (its whole history), which becomes the agent's thread from then on.
    private func runCodexTurn(_ text: String, agent: AgentConfig, account: Account, project: Project, fork: Bool = false) {
        guard let exe = Shell.resolve("codex") else { fail("Codex CLI isn't installed on this Mac. Install it from this agent's subscription page."); return }
        lastCodexMessage = text
        var args: [String]
        if let sid = agent.sessionID {
            args = ["exec", fork ? "fork" : "resume", sid]
        } else {
            args = ["exec", "-C", project.path]
            if agent.isolated { args.append("--worktree") }
        }
        args += ["--json", "--skip-git-repo-check"]
        args += ["-c", "developer_instructions=\(Self.tomlString(rolePrompt(agent)))"]
        switch agent.preset {
        case .readOnly: args += ["-c", "sandbox_mode=\"read-only\""]
        case .standard: args += ["-c", "sandbox_mode=\"workspace-write\""]
        case .free: args.append("--dangerously-bypass-approvals-and-sandbox")
        }
        if !agent.model.isEmpty { args += ["-m", agent.model] }
        if let effort = agent.effort { args += ["-c", "model_reasoning_effort=\(Self.tomlString(effort))"] }
        args.append(text)

        _ = launch(executable: exe, args: args, account: account, cwd: project.path, keepStdinOpen: false,
                   onLine: { [weak self] in self?.handleCodexLine($0) },
                   onExit: { [weak self] code in self?.codexExited(code) })
    }

    private func codexExited(_ code: Int32) {
        process = nil
        if status == .working {
            let stderr = stderrTail.suffix(5).joined(separator: "\n")
            if stderr.contains("already has an active writer"), let agent = store?.agent(agentID),
               let sid = agent.sessionID, let account = store?.account(agent.accountID) {
                // The thread is open in another app (the ChatGPT app's Codex): said plainly, not Codex's log lines,
                // and the message kept for a fork.
                fail(ThreadLock.message(holder: ThreadLock.holder(codexHome: account.configDir, threadID: sid)))
                refusedInOpenThread = lastCodexMessage
            } else {
                fail(stderr.nonEmpty ?? "codex exited with code \(code)")
            }
        }
        if !codexQueue.isEmpty, status != .error, status != .rateLimited {
            let next = codexQueue.removeFirst()
            guard let store, let agent = store.agent(agentID), let account = store.account(agent.accountID),
                  let project = store.project(agent.projectID) else { return }
            beginTurn()
            runCodexTurn(next, agent: agent, account: account, project: project)
        }
    }

    private func handleCodexLine(_ line: String) {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let type = obj["type"] as? String else { return }
        switch type {
        case "thread.started":
            if let tid = obj["thread_id"] as? String { saveSessionID(tid) }
            currentStep = "Thinking"
        case "item.started":
            if let item = obj["item"] as? [String: Any] { currentStep = Self.describeCodexItem(item) }
        case "item.updated":
            if let item = obj["item"] as? [String: Any], item["type"] as? String == "todo_list" {
                currentStep = Self.describeCodexItem(item)
            }
        case "item.completed":
            if let item = obj["item"] as? [String: Any] { handleCodexItem(item) }
        case "turn.completed":
            collectGeneratedImages()
            finishTurn(resultText: lastAgentMessage, isError: false)
            refreshCodexUsage()
        case "turn.failed":
            let message = ((obj["error"] as? [String: Any])?["message"] ?? obj["message"]) as? String ?? "Turn failed"
            append(TranscriptItem(kind: .error, text: message))
            finishTurn(resultText: message, isError: true)
        case "error":
            // Not the end of the turn: Codex reports its retries this way ("Reconnecting... 2/5 (stream
            // disconnected...)") and keeps going. A real failure comes as turn.failed, or the process ends
            // while the turn is still open (codexExited).
            let message = obj["message"] as? String ?? ""
            if let attempt = message.firstMatch(of: /^Reconnecting[.…]*\s*(\d+\/\d+)/) {
                currentStep = "Reconnecting to Codex (\(attempt.1))…"
            } else {
                append(TranscriptItem(kind: .error, text: message.nonEmpty ?? "Codex reported an error"))
            }
        default:
            break
        }
    }

    private func handleCodexItem(_ item: [String: Any]) {
        switch item["type"] as? String {
        case "agent_message":
            if let text = item["text"] as? String { appendAssistant(text) }
        case "reasoning":
            if let text = item["text"] as? String, !text.isEmpty {
                append(TranscriptItem(kind: .thinking, text: "Thinking", detail: text))
            }
        case "command_execution":
            let exit = item["exit_code"] as? Int
            append(TranscriptItem(kind: .tool, text: Self.describeCodexItem(item),
                                  detail: item["command"] as? String ?? "",
                                  output: clip(item["aggregated_output"] as? String ?? "", max: 4000),
                                  failed: (exit ?? 0) != 0))
        case "file_change":
            let changes = item["changes"] as? [[String: Any]] ?? []
            for change in changes { noteChangedFile(change["path"] as? String) }
            let list = changes.map { "\($0["kind"] as? String ?? "update") \($0["path"] as? String ?? "")" }
            append(TranscriptItem(kind: .tool, text: "Changed \(changes.count) file(s)",
                                  detail: list.joined(separator: "\n")))
        case "mcp_tool_call", "web_search":
            append(TranscriptItem(kind: .tool, text: Self.describeCodexItem(item), detail: Self.prettyJSON(item)))
        case "error":
            // Codex's error items are warnings it carries on past (e.g. "resuming with a different model"): a
            // note in the conversation, not a red failure.
            append(TranscriptItem(kind: .notice, text: item["message"] as? String ?? "Warning"))
        default:
            // Image generation (shape varies between Codex versions): anything carrying a saved image path.
            if let path = (item["savedPath"] ?? item["saved_path"] ?? item["path"]) as? String,
               ImagePaths.isImage(path), (item["type"] as? String ?? "").localizedCaseInsensitiveContains("image") || item["savedPath"] != nil {
                addImage(path, caption: item["revisedPrompt"] as? String ?? item["revised_prompt"] as? String ?? "")
            }
        }
        currentStep = "Thinking"
    }

    static func describeCodexItem(_ item: [String: Any]) -> String {
        switch item["type"] as? String {
        case "command_execution": return "Running: \(item["command"] as? String ?? "")"
        case "file_change": return "Editing files"
        case "mcp_tool_call": return "Using \(item["server"] as? String ?? "") \(item["tool"] as? String ?? "")"
        case "web_search": return "Searching the web: \(item["query"] as? String ?? "")"
        case "reasoning": return "Thinking"
        case "todo_list":
            let items = item["items"] as? [[String: Any]] ?? []
            return items.first { $0["completed"] as? Bool != true }?["text"] as? String ?? "Planning"
        default: return "Working"
        }
    }

    // MARK: OpenCode

    /// One `opencode run --format json` per turn, continuing the session by id. OpenCode has no flag for
    /// extra instructions, so the agent's role goes at the top of a new session's first message.
    private func runOpenCodeTurn(_ text: String, agent: AgentConfig, account: Account, project: Project) {
        guard let exe = Shell.resolve("opencode") else {
            fail("OpenCode isn't installed on this Mac. Install it from this agent's subscription page.")
            return
        }
        var args = ["run", "--format", "json", "--dir", project.path]
        var message = text
        if let sid = agent.sessionID {
            args += ["--session", sid]
        } else {
            message = rolePrompt(agent) + "\n\n---\n\n" + text
            args += ["--title", agent.name]
        }
        switch agent.preset {
        case .readOnly: args += ["--agent", "plan"]   // OpenCode's built-in read-only agent
        case .standard: break                          // asks are turned down and shown as permission requests
        case .free: args.append("--auto")
        }
        if !agent.model.isEmpty { args += ["--model", agent.model] }
        if let effort = agent.effort { args += ["--variant", effort] }
        args.append(message)
        openCodeWindow = agent.model.isEmpty ? nil : ModelCatalog.contextWindow(for: account, model: agent.model)

        // Tools allowed always or just this once ("opencode:bash" → {"bash":"allow"}), merged into OpenCode's
        // permission config for this run only.
        let allowed = ((agent.allowedTools ?? []) + oneTimeRules).filter { $0.hasPrefix("opencode:") }
            .map { String($0.dropFirst("opencode:".count)) }
        var extraEnv: [String: String] = [:]
        if !allowed.isEmpty, let data = try? JSONSerialization.data(withJSONObject: Dictionary(uniqueKeysWithValues: allowed.map { ($0, "allow") })) {
            extraEnv["OPENCODE_PERMISSION"] = String(decoding: data, as: UTF8.self)
        }

        _ = launch(executable: exe, args: args, account: account, cwd: project.path, keepStdinOpen: false,
                   extraEnv: extraEnv,
                   onLine: { [weak self] in self?.handleOpenCodeLine($0) },
                   onExit: { [weak self] code in self?.openCodeExited(code) })
    }

    private func openCodeExited(_ code: Int32) {
        process = nil
        if status == .working {
            if code == 0 {
                finishTurn(resultText: lastAgentMessage, isError: false, permissionDenials: pendingDenials.count)
            } else {
                fail(stderrTail.suffix(5).joined(separator: "\n").nonEmpty ?? "opencode exited with code \(code)")
            }
        }
        if !codexQueue.isEmpty, status != .error, status != .rateLimited, pendingDenials.isEmpty {
            let next = codexQueue.removeFirst()
            guard let store, let agent = store.agent(agentID), let account = store.account(agent.accountID),
                  let project = store.project(agent.projectID) else { return }
            beginTurn()
            runOpenCodeTurn(next, agent: agent, account: account, project: project)
        }
    }

    private func handleOpenCodeLine(_ line: String) {
        // Without --auto, OpenCode turns a permission ask down and says so in a plain line.
        if let match = line.firstMatch(of: /permission requested: ([^(]+)\((.*)\); auto-rejecting/) {
            let kind = match.1.trimmingCharacters(in: .whitespaces), patterns = String(match.2)
            pendingDenials.append(PermissionDenial(summary: "\(kind.capitalized): \(patterns)", rule: "opencode:\(kind)"))
            return
        }
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let type = obj["type"] as? String else { return }
        if let sid = obj["sessionID"] as? String { saveSessionID(sid) }
        let part = obj["part"] as? [String: Any] ?? [:]
        switch type {
        case "step_start":
            currentStep = "Thinking"
        case "text":
            if let text = part["text"] as? String { appendAssistant(text) }
        case "reasoning":
            if let text = part["text"] as? String, !text.isEmpty {
                append(TranscriptItem(kind: .thinking, text: "Thinking", detail: text))
            }
        case "tool_use":
            append(OpenCode.toolItem(part))
            noteChangedFile(OpenCode.changedFile(part))
            currentStep = "Thinking"
        case "step_finish":
            if let total = ((part["tokens"] as? [String: Any])?["total"] as? NSNumber)?.intValue, total > 0 {
                context = ContextUsage(used: total, window: openCodeWindow ?? context?.window ?? 200_000)
            }
        case "error":
            let error = obj["error"] as? [String: Any]
            let message = ((error?["data"] as? [String: Any])?["message"] ?? error?["name"]) as? String ?? "OpenCode error"
            append(TranscriptItem(kind: .error, text: message))
            finishTurn(resultText: message, isError: true)
        default:
            break
        }
    }

    // MARK: Helpers

    private func rolePrompt(_ agent: AgentConfig) -> String {
        var prompt = "You are \(agent.name), one of several agents coordinated through Rogerdat."
        if !agent.role.isEmpty { prompt += " Your role and scope: \(agent.role)" }
        prompt += """

            When you cannot continue without a decision, an answer or information from the user, \
            start your final message with the exact line \(Self.needsInputMarker) and then ask concisely. \
            Use the marker only when you are blocked waiting for the user, not for optional follow-up offers.
            """
        return prompt
    }

    /// TOML basic string for `codex -c key=value`.
    static func tomlString(_ s: String) -> String {
        var out = "\""
        for ch in s.unicodeScalars {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": break
            default: out.unicodeScalars.append(ch)
            }
        }
        return out + "\""
    }

    private func saveSessionID(_ id: String) {
        guard store?.agent(agentID)?.sessionID != id else { return }
        store?.updateAgent(agentID) { $0.sessionID = id }
        threadWatcher = nil   // a different thread now; watched again once its file exists (end of the turn)
    }

    private func clip(_ s: String, max: Int = 160) -> String {
        s.count > max ? String(s.prefix(max)) + "…" : s
    }

    nonisolated static func flatten(_ value: Any?) -> String {
        if let s = value as? String { return s }
        if let blocks = value as? [[String: Any]] {
            return blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        return ""
    }

    nonisolated static func prettyJSON(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
        else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

extension String {
    nonisolated var nonEmpty: String? { isEmpty ? nil : self }
}
