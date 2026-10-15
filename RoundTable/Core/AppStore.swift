import AppKit
import Foundation
import Observation

@Observable
final class AppStore {
    nonisolated static let supportDirectory: URL = {
        // Override for previews and screenshots without touching real data.
        if let custom = ProcessInfo.processInfo.environment["ROUNDTABLE_DATA_DIR"] {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("RoundTable", isDirectory: true)
    }()
    private static var stateURL: URL { supportDirectory.appendingPathComponent("state.json") }

    var accounts: [Account] = []
    var projects: [Project] = []
    var agents: [AgentConfig] = []
    var authStates: [UUID: AuthState] = [:]
    var dispatchSettings = DispatchSettings()
    /// Whether `claude` and `codex` are on this Mac, and installing them when not.
    let tools = ToolInstaller()
    /// Called when any agent finishes a turn (Dispatch uses it for spoken announcements).
    @ObservationIgnored var onAgentTurnEnded: ((UUID) -> Void)?

    /// Last known 5-hour / weekly usage per subscription. Persisted in usage.json.
    var usage: [UUID: AccountUsage] = [:]
    @ObservationIgnored private var warnedWindows: Set<String> = []

    /// Recent events across all agents, newest first. Persisted in activity.jsonl.
    var activity: [ActivityEvent] = []

    /// Set when something (a notification, the menu bar) asks to show an agent; MainView consumes it.
    var revealRequest: UUID?
    /// The agent shown full-size on the workspace grid, if any.
    var expandedAgentID: UUID?
    /// The agent whose Edit sheet is open (presented by MainView).
    var editingAgentID: UUID?
    /// The agent whose "Continue on another subscription" sheet is open.
    var movingAgentID: UUID?
    /// The agent currently on screen in the main window, used to skip redundant notifications.
    @ObservationIgnored var visibleAgentID: UUID?
    /// Captured from SwiftUI so non-view code can reopen the main window.
    @ObservationIgnored var openMainWindow: (() -> Void)?

    @ObservationIgnored private var runtimes: [UUID: AgentRuntime] = [:]
    @ObservationIgnored private let notifier = Notifier()

    init() {
        load()
        activity = ActivityLog.load(limit: 500)
        usage = UsageStore.load()
        Task { await refreshCodexUsage() }
        notifier.setUp(store: self)
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopAll() }
        }
        Task { await refreshAllAuth() }
        Task { await tools.refresh() }
        Task { for agent in agents where agent.sessionID != nil { await refreshThreadTitle(agent.id) } }
        #if DEBUG
        if ProcessInfo.processInfo.environment["ROUNDTABLE_DEMO"] != nil { applyDemoStatuses() }
        #endif
    }

    // MARK: Lookup

    func account(_ id: UUID) -> Account? { accounts.first { $0.id == id } }
    func project(_ id: UUID) -> Project? { projects.first { $0.id == id } }
    func agent(_ id: UUID) -> AgentConfig? { agents.first { $0.id == id } }
    func agent(named name: String) -> AgentConfig? {
        agents.first { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    func runtime(for id: UUID) -> AgentRuntime {
        if let rt = runtimes[id] { return rt }
        let rt = AgentRuntime(agentID: id, store: self)
        runtimes[id] = rt
        return rt
    }

    /// Brings the main window forward with this agent open.
    func reveal(_ id: UUID) {
        revealRequest = id
        MainWindow.bringToFront()
    }

    /// Called by a runtime when a turn ends (success, question, block or failure).
    func log(_ agentID: UUID, _ kind: ActivityEvent.Kind, _ text: String) {
        let line = text.split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let event = ActivityEvent(agentID: agentID, kind: kind,
                                  text: String(line ?? "").trimmingCharacters(in: .whitespaces))
        activity.insert(event, at: 0)
        if activity.count > 500 { activity.removeLast(activity.count - 500) }
        ActivityLog.append(event)
    }

    func agentTurnEnded(_ id: UUID) {
        guard let agent = agent(id) else { return }
        let rt = runtime(for: id)
        switch rt.status {
        case .done: log(id, .finished, rt.lastAgentMessage)
        case .needsYou where !rt.pendingDenials.isEmpty:
            log(id, .blocked, rt.pendingDenials.map(\.summary).joined(separator: ", "))
        case .needsYou: log(id, .question, rt.lastAgentMessage)
        case .error: log(id, .failed, rt.statusNote)
        case .rateLimited: log(id, .limit, "")
        case .idle, .working, .interrupted: break
        }
        onAgentTurnEnded?(id)
        Task { await refreshThreadTitle(id) }
        if NSApp.isActive && visibleAgentID == id { return }
        notifier.post(agent: agent, status: rt.status, note: rt.statusNote, message: rt.lastAgentMessage)
    }

    var attentionCount: Int {
        agents.filter { runtime(for: $0.id).status.needsAttention }.count
    }

    // MARK: Accounts

    @discardableResult
    func addAccount(provider: Provider, label: String) throws -> Account {
        let id = UUID()
        let dir = Self.supportDirectory.appendingPathComponent("accounts/\(id.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let account = Account(id: id, provider: provider, label: label, configDir: dir.path)
        accounts.append(account)
        save()
        return account
    }

    /// Registers the CLI's existing default login (~/.claude or ~/.codex) if not already added.
    func importDefaultAccount(_ provider: Provider, label: String) {
        guard !accounts.contains(where: { $0.provider == provider && $0.usesDefaultConfig }) else { return }
        let account = Account(provider: provider, label: label,
                              configDir: provider.defaultConfigDir, usesDefaultConfig: true)
        accounts.append(account)
        save()
        Task { await refreshAuth(account) }
    }

    func removeAccount(_ id: UUID) {
        for agent in agents where agent.accountID == id { deleteAgent(agent.id) }
        accounts.removeAll { $0.id == id }
        authStates[id] = nil
        save()
    }

    func signIn(_ account: Account) {
        let exe = Shell.resolve(account.provider.binaryName).map(Shell.quote) ?? account.provider.binaryName
        let command = account.provider == .claude ? "\(exe) auth login" : "\(exe) login"
        do {
            try Shell.openInTerminal(
                command: "\(command); echo; echo 'Done. Return to Round Table and press Check.'",
                account: account, cwd: nil, title: "Sign in to \(account.label)")
        } catch {
            authStates[account.id] = .error(error.localizedDescription)
        }
    }

    func refreshAllAuth() async {
        for account in accounts { await refreshAuth(account) }
    }

    func refreshAuth(_ account: Account) async {
        authStates[account.id] = .checking
        let state = await Self.checkAuth(account)
        authStates[account.id] = state
        if case .signedIn = state { adoptEmail(for: account.id) }
    }

    /// Names a signed-in subscription by its account email (read from the CLI's files).
    func adoptEmail(for id: UUID) {
        guard let account = account(id), let email = AccountIdentity.email(for: account),
              account.label != email else { return }
        if let i = accounts.firstIndex(where: { $0.id == id }) {
            accounts[i].label = email
            save()
        }
    }

    /// Another subscription of the same kind already signed in with this email.
    func duplicate(of id: UUID) -> Account? {
        guard let account = account(id), let email = AccountIdentity.email(for: account) else { return nil }
        return accounts.first { $0.id != id && $0.provider == account.provider && AccountIdentity.email(for: $0) == email }
    }

    nonisolated static func checkAuth(_ account: Account) async -> AuthState {
        guard let exe = Shell.resolve(account.provider.binaryName) else {
            return .error("\(account.provider.displayName) isn't installed")
        }
        let env = Shell.environment(for: account)
        switch account.provider {
        case .claude:
            let r = await Shell.run(exe, ["auth", "status"], env: env)
            guard let json = try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8)) as? [String: Any],
                  json["loggedIn"] as? Bool == true else { return .signedOut }
            let who = (json["email"] ?? json["emailAddress"] ?? json["account"]) as? String
            return .signedIn(who ?? "Signed in")
        case .codex:
            let r = await Shell.run(exe, ["login", "status"], env: env)
            let text = (r.stdout + r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            return r.status == 0 && text.localizedCaseInsensitiveContains("logged in") ? .signedIn(text) : .signedOut
        }
    }

    /// CLIs already signed in at their default location that aren't added yet, e.g. Claude Code
    /// set up before Round Table existed. Offered as one-click options in Add Subscription.
    func detectExistingLogins() async -> [(Provider, String)] {
        var found: [(Provider, String)] = []
        for provider in Provider.allCases
        where !accounts.contains(where: { $0.provider == provider && $0.usesDefaultConfig }) {
            let probe = Account(provider: provider, label: "", configDir: provider.defaultConfigDir, usesDefaultConfig: true)
            if case .signedIn(let who) = await Self.checkAuth(probe) {
                found.append((provider, AccountIdentity.email(for: probe) ?? who))
            }
        }
        return found
    }

    /// Removes an account whose setup was cancelled, including the empty login folder Round Table created.
    func discardAccount(_ id: UUID) {
        guard let account = account(id) else { return }
        removeAccount(id)
        if !account.usesDefaultConfig, account.configDir.hasPrefix(Self.supportDirectory.path) {
            try? FileManager.default.removeItem(atPath: account.configDir)
        }
    }

    // MARK: Usage

    func recordUsage(_ accountID: UUID, _ new: AccountUsage) {
        usage[accountID] = new
        UsageStore.save(usage)
        // One heads-up per window when a subscription passes 90% of its 5-hour limit.
        if let five = new.fiveHour, five.current >= 90, let account = account(accountID) {
            let key = "\(accountID)-\(Int(five.resetsAt?.timeIntervalSince1970 ?? 0))"
            if !warnedWindows.contains(key) {
                warnedWindows.insert(key)
                notifier.postUsageWarning(account: account, percent: five.current, resetsAt: five.resetsAt)
            }
        }
    }

    /// Codex records limits in its thread files; read the newest for each Codex subscription.
    func refreshCodexUsage() async {
        for account in accounts where account.provider == .codex {
            let home = account.configDir
            if let found = await Task.detached(operation: { UsageParser.latestCodexUsage(codexHome: home) }).value,
               found.updated > (usage[account.id]?.updated ?? .distantPast) {
                recordUsage(account.id, found)
            }
        }
    }

    // MARK: Projects

    func addProject(url: URL) {
        guard !projects.contains(where: { $0.path == url.path }) else { return }
        projects.append(Project(name: url.lastPathComponent, path: url.path))
        save()
    }

    func removeProject(_ id: UUID) {
        for agent in agents where agent.projectID == id { deleteAgent(agent.id) }
        projects.removeAll { $0.id == id }
        save()
    }

    // MARK: Agents

    func addAgent(_ agent: AgentConfig) {
        var agent = agent
        if agent.colorIndex == nil {
            let used = Set(agents.compactMap(\.colorIndex))
            agent.colorIndex = (0..<AgentPalette.count).first { !used.contains($0) } ?? agents.count % AgentPalette.count
        }
        agents.append(agent)
        assignBoardSlots()
        save()
    }

    /// Picks up the thread's name from the CLI's own records (Claude's title or summary, Codex's thread
    /// name), so a new thread gets one once the CLI names it and renames show up.
    func refreshThreadTitle(_ id: UUID) async {
        guard let agent = agent(id), let sessionID = agent.sessionID,
              let account = account(agent.accountID), let project = project(agent.projectID) else { return }
        let title = await Task.detached {
            SessionDiscovery.threads(for: account, projectPath: project.path).first { $0.id == sessionID }?.title
        }.value
        guard let title, title != "Untitled thread", title != self.agent(id)?.threadTitle else { return }
        updateAgent(id) { $0.threadTitle = title }
    }

    func updateAgent(_ id: UUID, _ change: (inout AgentConfig) -> Void) {
        guard let i = agents.firstIndex(where: { $0.id == id }) else { return }
        change(&agents[i])
        save()
    }

    /// Opens or closes an agent's card on the workspace. Closing only hides it; a running task continues.
    /// Opens a card in the first free slot (or `slot`, if given and free), or closes it and frees its slot.
    func setOnWorkspace(_ id: UUID, _ open: Bool, slot: Int? = nil) {
        guard agent(id)?.isOnWorkspace != open else { return }
        updateAgent(id) {
            $0.onWorkspace = open
            $0.boardSlot = open ? slot.flatMap { s in agents.contains { $0.boardSlot == s && $0.isOnWorkspace } ? nil : s } : nil
        }
        assignBoardSlots()
        if !open && expandedAgentID == id { expandedAgentID = nil }
        if !open && selectedAgentID == id { selectedAgentID = nil }
    }

    /// The card the console is tuned to on the board: typing and talking go to this agent instead of Dispatch.
    var selectedAgentID: UUID?

    /// The board's current grid (set by the board), for moving the selection with the arrow keys.
    @ObservationIgnored var boardLayout = (columns: 3, perPage: 6, page: 0)

    /// Moves the selected card one step on the board, skipping empty bays; with none selected, picks the
    /// first card on the page. Returns false when nothing moved.
    @discardableResult
    func moveSelection(dx: Int, dy: Int) -> Bool {
        let (cols, perPage, page) = boardLayout
        let open = agents.filter(\.isOnWorkspace)
        let first = page * perPage
        let bySlot = Dictionary(open.compactMap { a in a.boardSlot.map { ($0, a.id) } }, uniquingKeysWith: { a, _ in a })
        guard let current = selectedAgentID.flatMap({ id in open.first { $0.id == id }?.boardSlot }),
              (first..<first + perPage).contains(current) else {
            guard let start = (first..<first + perPage).first(where: { bySlot[$0] != nil }) else { return false }
            selectedAgentID = bySlot[start]
            return true
        }
        var col = (current - first) % cols, row = (current - first) / cols
        let rows = perPage / cols
        while true {
            col += dx; row += dy
            guard (0..<cols).contains(col), (0..<rows).contains(row) else { return false }
            if let id = bySlot[first + row * cols + col] { selectedAgentID = id; return true }
        }
    }

    /// Set by an empty bay that asked for a new agent: the slot the new agent should take.
    @ObservationIgnored var newAgentSlot: Int?

    /// Moves an open card into `slot` if that slot is free.
    func place(_ id: UUID, inSlot slot: Int) {
        guard agent(id)?.isOnWorkspace == true,
              !agents.contains(where: { $0.isOnWorkspace && $0.boardSlot == slot && $0.id != id }) else { return }
        updateAgent(id) { $0.boardSlot = slot }
    }

    /// Gives every open card without a slot the first free one, in board order, and clears closed cards' slots.
    func assignBoardSlots() {
        var taken = Set<Int>()
        var changed = false
        // Each slot keeps its first owner; a duplicate (or a closed card's leftover) is cleared.
        for i in agents.indices where agents[i].isOnWorkspace {
            guard let slot = agents[i].boardSlot else { continue }
            if taken.contains(slot) { agents[i].boardSlot = nil; changed = true } else { taken.insert(slot) }
        }
        for i in agents.indices {
            if !agents[i].isOnWorkspace {
                if agents[i].boardSlot != nil { agents[i].boardSlot = nil; changed = true }
            } else if agents[i].boardSlot == nil {
                let free = (0...).first { !taken.contains($0) }!
                agents[i].boardSlot = free
                taken.insert(free)
                changed = true
            }
        }
        if changed { save() }
    }

    func deleteAgent(_ id: UUID) {
        runtimes[id]?.stop()
        runtimes[id] = nil
        activity.removeAll { $0.agentID == id }
        if expandedAgentID == id { expandedAgentID = nil }
        if selectedAgentID == id { selectedAgentID = nil }
        ActivityLog.remove(agentID: id)
        agents.removeAll { $0.id == id }
        save()
    }

    func stopAll() {
        runtimes.values.forEach { $0.stop(keepSavedState: true) }
    }

    // MARK: Dispatch

    /// Parses lines like "Rick: look for X" or "Rick and Ana: check Y" and sends each task.
    /// Returns a human-readable summary of what was dispatched.
    @discardableResult
    func dispatch(_ input: String) -> String {
        var sent: [String] = [], unknown: [String] = []
        for line in input.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let task = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !task.isEmpty else { continue }
            let names = line[..<colon]
                .replacingOccurrences(of: " and ", with: ",")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            for name in names {
                if let agent = agent(named: name) {
                    setOnWorkspace(agent.id, true)
                    runtime(for: agent.id).send(task)
                    sent.append(agent.name)
                } else {
                    unknown.append(name)
                }
            }
        }
        if sent.isEmpty && unknown.isEmpty { return "Use the form  Name: task" }
        var parts: [String] = []
        if !sent.isEmpty { parts.append("Sent to \(sent.joined(separator: ", "))") }
        if !unknown.isEmpty { parts.append("No agent named \(unknown.joined(separator: ", "))") }
        return parts.joined(separator: ". ")
    }

    // MARK: Persistence

    private func load() {
        guard let data = try? Data(contentsOf: Self.stateURL),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else { return }
        accounts = state.accounts
        projects = state.projects
        agents = state.agents
        dispatchSettings = state.dispatch ?? DispatchSettings()
        // Cards already open before slots existed take theirs in their current order.
        assignBoardSlots()
    }

    func updateDispatch(_ change: (inout DispatchSettings) -> Void) {
        change(&dispatchSettings)
        save()
    }

    func save() {
        let state = PersistedState(accounts: accounts, projects: projects, agents: agents, dispatch: dispatchSettings)
        do {
            try FileManager.default.createDirectory(at: Self.supportDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(state).write(to: Self.stateURL, options: .atomic)
        } catch {
            NSLog("Round Table: failed to save state: \(error)")
        }
    }
}
