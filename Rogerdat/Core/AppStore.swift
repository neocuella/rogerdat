import AppKit
import Foundation
import Observation

@Observable
final class AppStore {
    nonisolated static let supportDirectory: URL = {
        // Override for previews and screenshots without touching real data.
        if let custom = ProcessInfo.processInfo.environment["ROGERDAT_DATA_DIR"] {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("Rogerdat", isDirectory: true)
        // The app was called Round Table: its data moves over once, on the first launch under the new name.
        let previous = base.appendingPathComponent(previousFolderName, isDirectory: true)
        let files = FileManager.default
        if !files.fileExists(atPath: folder.path), files.fileExists(atPath: previous.path) {
            do { try files.moveItem(at: previous, to: folder) }
            catch { NSLog("Rogerdat: couldn't move the old data folder: \(error)") }
        }
        return folder
    }()
    /// The data folder's name before the app was renamed (Round Table).
    nonisolated static let previousFolderName = "Round" + "Table"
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
    /// Every limit reading of the last 30 days, for the Usage timeline (usage-history.jsonl).
    var usageHistory: [UsageSample] = []
    /// Free resets each subscription can still use (Codex), with when they expire.
    var resetCredits: [UUID: [ResetCredit]] = [:]
    /// OpenCode's last seven days (it has no limits: sessions, tokens, cost).
    var openCodeWeek: SpendSummary?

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
    /// The agent whose Rename Thread sheet is open.
    var renamingAgentID: UUID?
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
        usageHistory = UsageHistory.thinned(UsageHistory.load())
        UsageHistory.compact(usageHistory)
        Task { await recoverCodexHistory() }
        Task {
            await refreshCodexUsage()
            // After the sign-in checks (a signed-out Claude isn't asked).
            try? await Task.sleep(for: .seconds(5))
            await refreshClaudeUsage()
        }
        notifier.setUp(store: self)
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopAll() }
        }
        Task { await refreshAllAuth() }
        // Sign-ins can change while the app runs (expired, signed out in Terminal, a folder moved): checked again
        // when the app comes back to the front, at most every couple of minutes.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Date.now.timeIntervalSince(self.lastAuthCheck) > 120 else { return }
                Task {
                    await self.refreshAllAuth()
                    await self.refreshLimits()
                }
            }
        }
        Task { await tools.refresh() }
        Task { for agent in agents where agent.sessionID != nil { await refreshThreadTitle(agent.id) } }
        #if DEBUG
        if ProcessInfo.processInfo.environment["ROGERDAT_DEMO"] != nil { applyDemoStatuses() }
        #if DEBUG
        // Debug: ROGERDAT_SEND=<name>:<message> sends that agent a message once the Dispatch brain is up,
        // and prints how the turn ended (stdout).
        if let spec = ProcessInfo.processInfo.environment["ROGERDAT_SEND"], let colon = spec.firstIndex(of: ":"),
           let agent = agent(named: String(spec[..<colon])) {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(10))
                let rt = runtime(for: agent.id)
                let start = Date()
                rt.send(String(spec[spec.index(after: colon)...]))
                while rt.status == .working, Date().timeIntervalSince(start) < 120 { try? await Task.sleep(for: .milliseconds(250)) }
                print("SEND \(agent.name): \(rt.status) after \(Int(Date().timeIntervalSince(start)))s, last: \(rt.transcript.last?.text.prefix(120) ?? "")")
                for notice in rt.transcript where notice.kind == .notice { print("NOTICE \(notice.text)") }
                // ROGERDAT_SEND_FORK=1: then, if it was refused in a thread open elsewhere, continues in a new one.
                if ProcessInfo.processInfo.environment["ROGERDAT_SEND_FORK"] != nil, rt.refusedInOpenThread != nil {
                    print("REFUSED: \(rt.statusNote)")
                    rt.continueInNewThread()
                    while rt.status == .working, Date().timeIntervalSince(start) < 120 { try? await Task.sleep(for: .milliseconds(250)) }
                    print("FORK \(agent.name): \(rt.status), thread \(self.agent(agent.id)?.sessionID ?? "-"), last: \(rt.transcript.last?.text.prefix(120) ?? "")")
                    fflush(stdout)
                }
                fflush(stdout)
            }
        }
        // Debug: ROGERDAT_DEMO_PICK=<name> opens that agent into the first empty bay, as the bay's picker does.
        if let name = ProcessInfo.processInfo.environment["ROGERDAT_DEMO_PICK"], let agent = agent(named: name) {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                setOnWorkspace(agent.id, false)
                let taken = Set(agents.filter(\.isOnWorkspace).compactMap(\.boardSlot))
                setOnWorkspace(agent.id, true, slot: (0..<6).first { !taken.contains($0) })
                print("PICK done: \(name) slot \(self.agent(agent.id)?.boardSlot.map(String.init) ?? "nil")")
                fflush(stdout)
            }
        }
        #endif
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

    /// Bumped to bring the main window forward on the Agent Board (the menu bar panel's main key).
    var boardRequest = 0

    func openBoard() {
        boardRequest += 1
        MainWindow.bringToFront()
    }

    /// Bumped to bring the main window forward on Usage.
    var usageRequest = 0

    func openUsage() {
        usageRequest += 1
        MainWindow.bringToFront()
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
        Task { await refreshThreadTitle(id) }
        // A turn that failed for want of a sign-in, or worked on a subscription shown as signed out, says the
        // shown state is stale: checked again now.
        if let account = account(agent.accountID) {
            let signedOut = if case .signedOut = authStates[account.id] { true } else { false }
            if (rt.status == .error && FailureReason(rt.statusNote) == .signIn) || (rt.status == .done && signedOut) {
                Task { await refreshAuth(account) }
            }
        }
        // The same failure again soon after (e.g. the Chief retries during an outage): on the card and in
        // Activity, but not announced or notified again.
        if rt.status == .error {
            let reason = FailureReason(rt.statusNote)
            if let last = lastFailure[id], last.reason == reason, Date.now.timeIntervalSince(last.at) < 600 { return }
            lastFailure[id] = (reason, .now)
        } else {
            lastFailure[id] = nil
        }
        onAgentTurnEnded?(id)
        if NSApp.isActive && visibleAgentID == id { return }
        notifier.post(agent: agent, status: rt.status, note: rt.statusNote, message: rt.lastAgentMessage)
    }

    /// Each agent's last announced failure, to keep quiet about the same one repeating.
    @ObservationIgnored private var lastFailure: [UUID: (reason: FailureReason, at: Date)] = [:]

    var attentionCount: Int {
        agents.filter { runtime(for: $0.id).status.needsAttention }.count
    }

    // MARK: Accounts

    @discardableResult
    /// Whether the next subscription of this kind would use the Mac's own setup (see addAccount).
    func nextAccountShared(_ provider: Provider) -> Bool {
        provider != .opencode && ProcessInfo.processInfo.environment["ROGERDAT_DATA_DIR"] == nil
            && !accounts.contains { $0.provider == provider && $0.usesDefaultConfig }
    }

    func addAccount(provider: Provider, label: String) throws -> Account {
        // The first of its kind uses the Mac's own setup (~/.claude, ~/.codex): its threads are the same ones
        // Claude's and Codex's own apps and the CLI use. One setup holds one sign-in, so further accounts of
        // the same kind get their own folder.
        // (Not with a stand-in data folder, ROGERDAT_DATA_DIR: test copies must never sign in to the real setup.)
        if provider != .opencode, ProcessInfo.processInfo.environment["ROGERDAT_DATA_DIR"] == nil,
           !accounts.contains(where: { $0.provider == provider && $0.usesDefaultConfig }) {
            let account = Account(provider: provider, label: label, configDir: provider.defaultConfigDir, usesDefaultConfig: true)
            accounts.append(account)
            save()
            return account
        }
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
        // OpenCode is a setup of many providers, not one account email: it's simply "OpenCode".
        let account = Account(provider: provider, label: provider == .opencode ? "OpenCode" : label,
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
        let command = switch account.provider {
        case .claude: "\(exe) auth login"
        case .codex: "\(exe) login"
        case .opencode: "\(exe) providers login"   // pick a provider and add its key or sign in
        }
        do {
            try Shell.openInTerminal(
                command: "\(command); echo; echo 'Done. Return to Rogerdat and press Check.'",
                account: account, cwd: nil, title: "Sign in to \(account.label)")
        } catch {
            authStates[account.id] = .error(error.localizedDescription)
        }
    }

    func refreshAllAuth() async {
        lastAuthCheck = .now
        for account in accounts { await refreshAuth(account) }
    }

    /// When sign-ins were last all checked.
    @ObservationIgnored private var lastAuthCheck = Date.distantPast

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
        case .opencode:
            // Connected once it has at least one provider (a key or sign-in) to run models on.
            guard let count = await OpenCode.connectedProviders() else { return .error("Couldn't read OpenCode's providers") }
            return count > 0 ? .signedIn("\(count) provider\(count == 1 ? "" : "s")") : .signedOut
        }
    }

    /// CLIs already signed in at their default location that aren't added yet, e.g. Claude Code
    /// set up before Rogerdat existed. Offered as one-click options in Add Subscription.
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

    /// Removes an account whose setup was cancelled, including the empty login folder Rogerdat created.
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
        logReadings(accountID, new)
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
    /// Every subscription's current limits, asked of its CLI (Codex and Claude both answer without a turn).
    func refreshLimits() async {
        await refreshCodexUsage()
        await refreshClaudeUsage()
    }

    /// Claude limits from its /usage command: current, whichever app used them (Rogerdat's own turns only
    /// report what they saw).
    func refreshClaudeUsage() async {
        for account in accounts where account.provider == .claude {
            if case .signedOut = authStates[account.id] { continue }
            guard var fresh = await ClaudeLimits.read(account) else { continue }
            fresh.plan = usage[account.id]?.plan
            recordUsage(account.id, fresh)
        }
    }

    /// Codex limits: asked of Codex itself (current, with reset times), else read from the newest thread file
    /// (as of that thread's last turn).
    func refreshCodexUsage() async {
        for account in accounts where account.provider == .codex {
            if let (fresh, credits) = await CodexLimits.read(account) {
                recordUsage(account.id, fresh)
                resetCredits[account.id] = credits
                continue
            }
            let home = account.configDir
            if let found = await Task.detached(operation: { UsageParser.latestCodexUsage(codexHome: home) }).value,
               found.updated > (usage[account.id]?.updated ?? .distantPast) {
                recordUsage(account.id, found)
            }
        }
    }

    /// Adds a reading to the history when it says something new (a change, or 15 minutes since the last one).
    private func logReadings(_ accountID: UUID, _ new: AccountUsage) {
        var added: [UsageSample] = []
        for (window, reading) in [(UsageSample.Window.fiveHour, new.fiveHour), (.week, new.week)] {
            guard let reading else { continue }
            let last = usageHistory.last { $0.account == accountID && $0.window == window }
            if let last, last.percent == reading.percent, last.resetsAt == reading.resetsAt,
               Date.now.timeIntervalSince(last.at) < 900 { continue }
            added.append(UsageSample(account: accountID, window: window, percent: reading.percent,
                                     resetsAt: reading.resetsAt, at: .now))
        }
        usageHistory += added
        UsageHistory.append(added)
    }

    /// Codex's readings that aren't in the history yet (its thread files keep them): from before the history
    /// began, and from Codex used elsewhere (Terminal) while the app was closed. Each scan reads only the files
    /// changed since the last one.
    private func recoverCodexHistory() async {
        for account in accounts where account.provider == .codex {
            let id = account.id, home = account.configDir
            let key = "codexHistoryScanned.\(id.uuidString)"
            let lastScan = UserDefaults.standard.object(forKey: key) as? Date ?? .distantPast
            let from = max(lastScan, Date.now.addingTimeInterval(-8 * 86_400))
            let scanStarted = Date.now
            let known = Set(usageHistory.filter { $0.account == id }.map { $0.at.timeIntervalSince1970.rounded() })
            let recovered = await Task.detached {
                UsageHistory.codexReadings(codexHome: home, account: id, since: from)
                    .filter { !known.contains($0.at.timeIntervalSince1970.rounded()) }
            }.value
            UserDefaults.standard.set(scanStarted, forKey: key)
            guard !recovered.isEmpty else { continue }
            usageHistory = UsageHistory.thinned(recovered + usageHistory)
            UsageHistory.compact(usageHistory)
        }
    }

    /// OpenCode's week, read when the Usage screen opens (it runs `opencode stats`).
    func refreshOpenCodeWeek() async {
        guard accounts.contains(where: { $0.provider == .opencode }) else { return }
        openCodeWeek = await UsageHistory.openCodeWeek()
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
        // Decided before the change: reading `agents` inside updateAgent's closure, while one of them is
        // being changed, is an exclusive-access conflict (it crashed when picking an agent from an empty bay).
        let free = open ? slot.flatMap { s in agents.contains { $0.boardSlot == s && $0.isOnWorkspace } ? nil : s } : nil
        updateAgent(id) {
            $0.onWorkspace = open
            $0.boardSlot = free
        }
        assignBoardSlots()
        if !open && expandedAgentID == id { expandedAgentID = nil }
        if !open && selectedAgentID == id { selectedAgentID = nil }
    }

    /// The card the console is tuned to on the board: typing and talking go to this agent instead of Dispatch.
    var selectedAgentID: UUID?

    /// The board's current grid (set by the board), for moving the selection with the arrow keys.
    @ObservationIgnored var boardLayout = (columns: 3, perPage: 6, page: 0)

    /// An empty bay selected on the board (arrow keys, ⌘1–⌘6): Return there adds an agent in it.
    var selectedEmptySlot: Int?

    /// The selected slot, whether it holds a card or is empty.
    var selectedSlot: Int? {
        selectedAgentID.flatMap { id in agents.first { $0.id == id && $0.isOnWorkspace }?.boardSlot } ?? selectedEmptySlot
    }

    /// Selects a slot: its card if it has one, otherwise the empty bay.
    func selectSlot(_ slot: Int) {
        if let agent = agents.first(where: { $0.isOnWorkspace && $0.boardSlot == slot }) {
            selectedAgentID = agent.id
            selectedEmptySlot = nil
        } else {
            selectedAgentID = nil
            selectedEmptySlot = slot
        }
    }

    func clearSelection() {
        selectedAgentID = nil
        selectedEmptySlot = nil
    }

    /// Moves the selection one slot on the board's grid, empty bays included; with nothing selected,
    /// picks the page's first slot. Returns false at the edge.
    @discardableResult
    func moveSelection(dx: Int, dy: Int) -> Bool {
        let (cols, perPage, page) = boardLayout
        let first = page * perPage
        guard let current = selectedSlot, (first..<first + perPage).contains(current) else {
            selectSlot(first)
            return true
        }
        let col = (current - first) % cols + dx, row = (current - first) / cols + dy
        guard (0..<cols).contains(col), (0..<perPage / cols).contains(row) else { return false }
        selectSlot(first + row * cols + col)
        return true
    }

    /// Set when the console asks for a new agent in the selected bay (Return); the main view opens the sheet.
    var newAgentRequested = false

    /// Set by an empty bay that asked for a new agent: the slot the new agent should take.
    @ObservationIgnored var newAgentSlot: Int?

    /// Moves an open card into `slot` if that slot is free.
    func place(_ id: UUID, inSlot slot: Int) {
        guard agent(id)?.isOnWorkspace == true,
              !agents.contains(where: { $0.isOnWorkspace && $0.boardSlot == slot && $0.id != id }) else { return }
        updateAgent(id) { $0.boardSlot = slot }
        // Made for a selected bay: it's selected now, ready to message.
        if selectedEmptySlot == slot { selectSlot(slot) }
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
        // Subscription folders saved under the old data folder's path (before the rename) now live in this one.
        // (Claude keeps its sign-in in the Keychain under the folder's path, so those subscriptions sign in once.)
        // (Matched by the folder's name: the same path can be spelled differently, e.g. /tmp and /private/tmp.)
        let previous = "/\(Self.previousFolderName)/accounts/", current = "/\(Self.supportDirectory.lastPathComponent)/accounts/"
        var moved = false
        for i in accounts.indices where accounts[i].configDir.contains(previous) {
            let updated = accounts[i].configDir.replacingOccurrences(of: previous, with: current)
            guard FileManager.default.fileExists(atPath: updated) else { continue }
            accounts[i].configDir = updated
            moved = true
        }
        projects = state.projects
        agents = state.agents
        dispatchSettings = state.dispatch ?? DispatchSettings()
        // Cards already open before slots existed take theirs in their current order.
        assignBoardSlots()
        if moved { save() }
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
            NSLog("Rogerdat: failed to save state: \(error)")
        }
    }
}
