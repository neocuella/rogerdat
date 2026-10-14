import SwiftUI

enum SidebarItem: Hashable {
    case workspace, activity, agent(UUID), account(UUID), project(UUID), accounts, projects, dispatch
}

struct MainView: View {
    @Environment(AppStore.self) private var store
    @State private var selection: SidebarItem?
    /// Set by children (welcome steps, board) to ask for the New Agent sheet with no project chosen.
    @State private var showNewAgent = false
    /// The open New Agent sheet and the project it starts on. Carried with the request so the sheet
    /// can't be built before the project is known.
    @State private var newAgentRequest: NewAgentRequest?
    @State private var showAddSubscription = false
    @State private var importingProject = false
    /// The workspace grid is the main view, so the sidebar starts hidden once agents exist.
    @State private var columns: NavigationSplitViewVisibility = .all
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            // The structure, in the order it's built: what powers the work, where it happens, who does it.
            List(selection: $selection) {
                Section {
                    ForEach(store.accounts) { account in
                        SubscriptionSidebarRow(account: account).tag(SidebarItem.account(account.id))
                    }
                    if store.accounts.isEmpty {
                        emptyRow("Add a Claude or Codex plan") { showAddSubscription = true }
                    }
                } header: {
                    SidebarHeader(title: "Subscriptions", symbol: nil, addSymbol: "plus",
                                  help: "Add a subscription") { showAddSubscription = true }
                }

                Section {
                    ForEach(store.projects) { project in
                        let agents = store.agents.filter { $0.projectID == project.id }
                        ProjectSidebarRow(project: project, canAdd: !store.accounts.isEmpty) {
                            newAgentRequest = NewAgentRequest(project: project.id)
                        }
                        .tag(SidebarItem.project(project.id))
                        ForEach(agents) { agentRow($0).padding(.leading, 14) }
                    }
                    if store.projects.isEmpty {
                        emptyRow("Add a folder to work in") { importingProject = true }
                    }
                } header: {
                    SidebarHeader(title: "Projects", symbol: nil, addSymbol: "folder.badge.plus",
                                  help: "Add a project folder") { importingProject = true }
                }

                Section {
                    Label("Dispatch", systemImage: "antenna.radiowaves.left.and.right").tag(SidebarItem.dispatch)
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .toolbar {
                    // Board and Activity are two ways of looking at the agents, not building blocks.
                    if !store.agents.isEmpty {
                        ToolbarItem(placement: .navigation) {
                            Picker("View", selection: Binding(
                                get: { selection == .activity ? 1 : (isAgentView ? 0 : -1) },
                                set: { selection = $0 == 1 ? .activity : .workspace })
                            ) {
                                Text("Board").tag(0)
                                Text("Activity").tag(1)
                            }
                            .pickerStyle(.segmented)
                            .fixedSize()
                        }
                    }
                }
        }
        .sheet(isPresented: Binding(get: { store.editingAgentID != nil },
                                    set: { if !$0 { store.editingAgentID = nil } })) {
            if let id = store.editingAgentID { EditAgentSheet(agentID: id) }
        }
        .sheet(isPresented: Binding(get: { store.movingAgentID != nil },
                                    set: { if !$0 { store.movingAgentID = nil } })) {
            if let id = store.movingAgentID { MoveAgentSheet(agentID: id) }
        }
        .sheet(item: $newAgentRequest) { request in
            NewAgentSheet(onCreate: { _ in selection = .workspace }, preselectedProject: request.project)
        }
        .onChange(of: showNewAgent) {
            if showNewAgent {
                newAgentRequest = NewAgentRequest(project: nil)
                showNewAgent = false
            }
        }
        .sheet(isPresented: $showAddSubscription) { AddSubscriptionSheet() }
        .fileImporter(isPresented: $importingProject, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { urls.forEach(store.addProject) }
        }
        .onAppear {
            store.openMainWindow = { openWindow(id: "main") }
            MainWindow.open = { openWindow(id: "main") }
            #if DEBUG
            switch ProcessInfo.processInfo.environment["ROUNDTABLE_DEMO_SECTION"] {
            case "subscriptions": selection = store.accounts.first.map { .account($0.id) }
            case "projects": selection = store.projects.first.map { .project($0.id) }
            default: break
            }
            if let name = ProcessInfo.processInfo.environment["ROUNDTABLE_OPEN"], let agent = store.agent(named: name) {
                store.revealRequest = agent.id
            }
            if let name = ProcessInfo.processInfo.environment["ROUNDTABLE_NEW_AGENT_IN"],
               let project = store.projects.first(where: { $0.name == name }) {
                newAgentRequest = NewAgentRequest(project: project.id)
            }
            #endif
            consumeRevealRequest()
        }
        .onChange(of: store.revealRequest) { consumeRevealRequest() }
        .onChange(of: selection) {
            if case .agent(let id) = selection { store.visibleAgentID = id }
            else { store.visibleAgentID = selection == .workspace || selection == nil ? store.expandedAgentID : nil }
        }
    }

    private var isAgentView: Bool { selection == nil || selection == .workspace }

    private func emptyRow(_ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(text, systemImage: "plus.circle") }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
    }

    private func agentRow(_ agent: AgentConfig) -> some View {
        AgentRow(agent: agent)
            .tag(SidebarItem.agent(agent.id))
            .contextMenu {
                if agent.isOnWorkspace {
                    Button("Take Off the Board") { store.setOnWorkspace(agent.id, false) }
                } else {
                    Button("Put on the Board") { store.setOnWorkspace(agent.id, true) }
                }
                Divider()
                Button("Edit…") { store.editingAgentID = agent.id }
            }
    }

    /// Notifications and the menu bar open the agent expanded on the workspace.
    private func consumeRevealRequest() {
        guard let id = store.revealRequest else { return }
        store.setOnWorkspace(id, true)
        selection = .workspace
        store.expandedAgentID = id
        store.revealRequest = nil
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .agent(let id) where store.agent(id) != nil:
            AgentDetailView(agentID: id).id(id)
        case .account(let id):
            AccountsView(only: id).id(id)
        case .project(let id):
            ProjectsView(only: id).id(id)
        case .accounts:
            AccountsView()
        case .projects:
            ProjectsView()
        case .dispatch:
            DispatchSettingsView()
        case .activity where !store.agents.isEmpty:
            ActivityView(selection: $selection)
        default:
            if store.agents.isEmpty {
                WelcomeView(selection: $selection, showNewAgent: $showNewAgent)
            } else {
                WorkspaceView(showNewAgent: $showNewAgent)
            }
        }
    }
}

/// First-run checklist: subscription -> project -> agent.
struct WelcomeView: View {
    @Environment(AppStore.self) private var store
    @Binding var selection: SidebarItem?
    @Binding var showNewAgent: Bool
    @State private var showAddSubscription = false
    @State private var importingProject = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Welcome to Round Table").font(.largeTitle.bold())
                Text("Run several Claude and Codex agents at once and see what each one is doing.")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 14) {
                step(1, "Add a subscription", "Connect a Claude or Codex plan. Add as many as you have.",
                     done: !store.accounts.isEmpty, current: store.accounts.isEmpty,
                     action: "Add Subscription") { showAddSubscription = true }
                step(2, "Add a project", "Pick a folder for your agents to work in.",
                     done: !store.projects.isEmpty, current: !store.accounts.isEmpty && store.projects.isEmpty,
                     action: "Choose Folder…") { importingProject = true }
                step(3, "Create an agent", "Give it a name you can call out, like Rick, and say what it should focus on.",
                     done: !store.agents.isEmpty, current: !store.accounts.isEmpty && !store.projects.isEmpty,
                     action: "New Agent") { showNewAgent = true }
            }
        }
        .padding(40)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showAddSubscription) { AddSubscriptionSheet() }
        .fileImporter(isPresented: $importingProject, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { store.addProject(url: url) }
        }
    }

    private func step(_ number: Int, _ title: String, _ detail: String, done: Bool, current: Bool,
                      action: String, perform: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle().fill(done ? Color.green : (current ? Color.accentColor : Color.secondary.opacity(0.25)))
                if done {
                    Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white)
                } else {
                    Text("\(number)").font(.caption.bold()).foregroundStyle(current ? .white : .secondary)
                }
            }
            .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline).foregroundStyle(done || current ? .primary : .secondary)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                if current {
                    Button(action, action: perform).buttonStyle(.borderedProminent).padding(.top, 2)
                } else if done && number < 3 {
                    Button("Add another", action: perform)
                        .buttonStyle(.link).font(.callout)
                }
            }
        }
    }
}

/// A sidebar section title with a + on the right (e.g. a project, to add an agent in it).
private struct SidebarHeader: View {
    var title: String
    var symbol: String?
    var addSymbol: String
    var help: String
    var enabled = true
    var add: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol) }
            Text(title)
            Spacer()
            Button(action: add) { Image(systemName: addSymbol) }
                .buttonStyle(.borderless)
                .disabled(!enabled)
                .help(enabled ? help : "Add a subscription first")
        }
        // Section headers sit wider than rows; inset the button to line up with the rows' + buttons.
        .padding(.trailing, 15)
    }
}

/// A sidebar row with its own + on the right (Subscriptions, Projects).
private struct SidebarRow: View {
    var title: String
    var symbol: String
    var addSymbol = "plus"
    var addHelp: String
    var add: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack {
            Label(title, systemImage: symbol)
            Spacer()
            Button(action: add) { Image(systemName: addSymbol) }
                .buttonStyle(.borderless)
                .opacity(hovering ? 1 : 0.55)
                .help(addHelp)
        }
        .onHover { hovering = $0 }
    }
}

/// A subscription in the sidebar: its kind, email and limit bars.
private struct SubscriptionSidebarRow: View {
    @Environment(AppStore.self) private var store
    var account: Account

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: account.provider.symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 22)
                .background(Color.secondary.opacity(0.14), in: .rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(account.label).lineLimit(1).truncationMode(.middle)
                if store.usage[account.id] != nil {
                    UsageMeter(accountID: account.id)
                } else {
                    Text(account.provider.displayName).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 1)
    }
}

/// A project in the sidebar, with a button to add an agent that works in it.
private struct ProjectSidebarRow: View {
    var project: Project
    var canAdd: Bool
    var add: () -> Void

    var body: some View {
        HStack {
            Label(project.name, systemImage: "folder")
            Spacer()
            Button(action: add) { Image(systemName: "person.crop.circle.badge.plus") }
                .buttonStyle(.borderless)
                .disabled(!canAdd)
                .help(canAdd ? "New agent in \(project.name)" : "Add a subscription first")
        }
    }
}

struct NewAgentRequest: Identifiable {
    let id = UUID()
    var project: UUID?
    var account: UUID? = nil
}
