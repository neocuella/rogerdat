import SwiftUI

enum SidebarItem: Hashable {
    case workspace, activity, usage, agent(UUID), account(UUID), project(UUID), accounts, projects, dispatch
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
    /// The window is in full screen: no window buttons, so the sidebar key moves into the sidebar's own top row.
    @State private var fullScreen = false
    /// The screen on show has a title plate, which carries the sidebar key.
    @State private var titleCarriesKey = false
    /// The screen shown hides its bar in full screen (the board), laid out as in a window.
    @State private var barHides = false
    /// The sidebar as it was when the window started going into or out of full screen, kept through it.
    @State private var sidebarThroughTransition: NavigationSplitViewVisibility?
    @Environment(\.openWindow) private var openWindow

    private static func isMainWindow(_ object: Any?) -> Bool {
        ((object as? NSWindow)?.identifier?.rawValue ?? "").hasPrefix("main")
    }

    /// Narrowest the sidebar can be: subscription emails and agent rows still read.
    private static let sidebarMinWidth: CGFloat = 220

    /// The transition is over: the sidebar as it was, after macOS's last layout passes settle.
    private func endTransition() {
        guard let keep = sidebarThroughTransition else { return }
        if columns != keep { columns = keep }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if columns != keep { columns = keep }
            sidebarThroughTransition = nil
        }
    }

    private func toggleSidebar() {
        withAnimation(.smooth(duration: 0.25)) { columns = columns == .detailOnly ? .all : .detailOnly }
    }

    private var sidebarButton: some View {
        SidebarButton(visible: columns != .detailOnly, toggle: toggleSidebar)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            // The structure, in the order it's built: what powers the work, where it happens, who does it.
            List(selection: $selection) {
                Section {
                    ForEach(store.accounts) { account in
                        SubscriptionSidebarRow(account: account).sidebarHover().tag(SidebarItem.account(account.id))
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
                        .sidebarHover()
                        .tag(SidebarItem.project(project.id))
                        ForEach(agents) { agentRow($0).padding(.leading, 14).sidebarHover() }
                    }
                    if store.projects.isEmpty {
                        emptyRow("Add a folder to work in") { importingProject = true }
                    }
                } header: {
                    SidebarHeader(title: "Projects", symbol: nil, addSymbol: "folder.badge.plus",
                                  help: "Add a project folder") { importingProject = true }
                }

                // Places to go, under the structure: the live board, the timeline, and the coordinator.
                Section {
                    Label("Agent Board", systemImage: "rectangle.grid.2x2").sidebarHover().tag(SidebarItem.workspace)
                    Label("Activity", systemImage: "waveform.path.ecg").sidebarHover().tag(SidebarItem.activity)
                    Label("Usage", systemImage: "gauge.with.dots.needle.50percent").sidebarHover().tag(SidebarItem.usage)
                    Label("Dispatch", systemImage: "antenna.radiowaves.left.and.right").sidebarHover().tag(SidebarItem.dispatch)
                }
            }
            // A margin above the list, level with the board's cards: in a window under the bar, and in full screen
            // on the board, whose bar hides (the same margin, so going full screen doesn't move the list against
            // the cards). Full screen with the bar kept has the sidebar key's row above the list instead.
            // (The list ignores content margins; an inset it keeps.)
            .safeAreaInset(edge: .top, spacing: 0) {
                if !fullScreen || barHides { Color.clear.frame(height: 14) }
            }
            .navigationSplitViewColumnWidth(min: Self.sidebarMinWidth, ideal: 260)
            // The column minimum alone isn't kept when macOS restores a saved (narrower) width; this holds it.
            .frame(minWidth: Self.sidebarMinWidth)
            .toolbar(removing: .sidebarToggle)
            // Full screen has no window buttons, so the sidebar's top row would sit empty: the sidebar key
            // moves there, level with the board's plate. (In full screen macOS puts the sidebar's primary
            // action at the row's leading edge; its navigation slot lands past the sidebar instead.)
            .toolbar {
                // In line with the sidebar's headers. With the sidebar closed the key travels with the title
                // plate instead (RadioTopBar), so this slot is left empty.
                if fullScreen && !barHides {
                    ToolbarItem(placement: .primaryAction) {
                        if columns != .detailOnly { sidebarButton.padding(.leading, 7.5) }
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
            }
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Behind every screen: the radio body's gradient, a soft sheen at the top fading darker below.
                .background { RubberSurface().ignoresSafeArea() }
                .environment(\.sidebarVisible, columns != .detailOnly)
                .environment(\.fullScreen, fullScreen)
                // Screens with a title plate carry the sidebar key next to it (RadioTopBar), so the gap between
                // them is exact; the others (the welcome screen) get it on its own here.
                .environment(\.toggleSidebar, toggleSidebar)
                .onPreferenceChange(TitleCarriesSidebarKey.self) { titleCarriesKey = $0 }
                .onPreferenceChange(BarHidesInFullScreenKey.self) { barHides = $0 }
                .toolbar {
                    if !titleCarriesKey && !(fullScreen && columns != .detailOnly) {
                        ToolbarItem(placement: .navigation) { sidebarButton }
                            .sharedBackgroundVisibility(.hidden)
                    }
                }
        }
        // Going into or out of full screen, the window passes through sizes too narrow for the sidebar and
        // macOS collapses it. It's the person's choice, not the window's: whatever it was is kept.
        .onChange(of: columns) { _, new in
            #if DEBUG
            if ProcessInfo.processInfo.environment["ROGERDAT_FULLSCREEN_TRIP"] != nil {
                NSLog("Rogerdat: sidebar -> %@ (keeping %@)", "\(new)", "\(String(describing: sidebarThroughTransition))")
            }
            #endif
            if let keep = sidebarThroughTransition, new != keep { columns = keep }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) {
            if Self.isMainWindow($0.object) { sidebarThroughTransition = columns }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) {
            if Self.isMainWindow($0.object) { fullScreen = true; endTransition() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) {
            if Self.isMainWindow($0.object) { fullScreen = false; sidebarThroughTransition = columns }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) {
            if Self.isMainWindow($0.object) { endTransition() }
        }
        .sheet(isPresented: Binding(get: { store.editingAgentID != nil },
                                    set: { if !$0 { store.editingAgentID = nil } })) {
            if let id = store.editingAgentID { EditAgentSheet(agentID: id) }
        }
        .sheet(isPresented: Binding(get: { store.movingAgentID != nil },
                                    set: { if !$0 { store.movingAgentID = nil } })) {
            if let id = store.movingAgentID { MoveAgentSheet(agentID: id) }
        }
        .sheet(isPresented: Binding(get: { store.renamingAgentID != nil },
                                    set: { if !$0 { store.renamingAgentID = nil } })) {
            if let id = store.renamingAgentID { RenameThreadSheet(agentID: id) }
        }
        .sheet(item: $newAgentRequest) { request in
            NewAgentSheet(onCreate: { id in
                selection = .workspace
                // Made from an empty bay: it goes in that bay.
                if let slot = request.slot { store.place(id, inSlot: slot) }
            }, preselectedProject: request.project)
        }
        .onChange(of: store.newAgentRequested) {
            if store.newAgentRequested {
                store.newAgentRequested = false
                showNewAgent = true
            }
        }
        .onChange(of: showNewAgent) {
            if showNewAgent {
                newAgentRequest = NewAgentRequest(project: nil, slot: store.newAgentSlot)
                store.newAgentSlot = nil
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
            if ProcessInfo.processInfo.environment["ROGERDAT_ADD_SUBSCRIPTION"] != nil { showAddSubscription = true }
            switch ProcessInfo.processInfo.environment["ROGERDAT_DEMO_SECTION"] {
            case "subscriptions": selection = store.accounts.first.map { .account($0.id) }
            case "projects": selection = store.projects.first.map { .project($0.id) }
            case "dispatch": selection = .dispatch
            case "activity": selection = .activity
            case "usage": selection = .usage
            default: break
            }
            // Debug: ROGERDAT_SIDEBAR_HIDDEN=1 starts with the sidebar collapsed, for screenshots.
            if ProcessInfo.processInfo.environment["ROGERDAT_SIDEBAR_HIDDEN"] != nil { columns = .detailOnly }
            // Debug: ROGERDAT_FULLSCREEN_TRIP=1 goes into full screen and back out, logging the sidebar.
            if ProcessInfo.processInfo.environment["ROGERDAT_FULLSCREEN_TRIP"] != nil {
                for delay in [1.0, 7.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        NSApp.windows.first { Self.isMainWindow($0) }?.toggleFullScreen(nil)
                    }
                }
            }
            // Debug: ROGERDAT_FULLSCREEN=1 opens the window in full screen, for screenshots.
            if ProcessInfo.processInfo.environment["ROGERDAT_FULLSCREEN"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    NSApp.windows.first { Self.isMainWindow($0) }?.toggleFullScreen(nil)
                }
            }
            if let name = ProcessInfo.processInfo.environment["ROGERDAT_OPEN"], let agent = store.agent(named: name) {
                store.revealRequest = agent.id
            }
            if let name = ProcessInfo.processInfo.environment["ROGERDAT_NEW_AGENT_IN"],
               let project = store.projects.first(where: { $0.name == name }) {
                newAgentRequest = NewAgentRequest(project: project.id)
            }
            #endif
            consumeRevealRequest()
        }
        .onChange(of: store.revealRequest) { consumeRevealRequest() }
        // An agent in the sidebar and an expanded card are the same thing: selecting one opens the
        // other, and going back to the board clears both.
        .onChange(of: selection) {
            if case .agent(let id) = selection {
                if store.expandedAgentID != id { store.expandedAgentID = id }
                store.visibleAgentID = id
            } else {
                if store.expandedAgentID != nil { store.expandedAgentID = nil }
                store.visibleAgentID = nil
            }
        }
        .onChange(of: store.usageRequest) {
            store.expandedAgentID = nil
            selection = .usage
        }
        .onChange(of: store.boardRequest) {
            store.expandedAgentID = nil
            selection = .workspace
        }
        .onChange(of: store.expandedAgentID) {
            if let id = store.expandedAgentID {
                if selection != .agent(id) { selection = .agent(id) }
            } else if case .agent = selection {
                selection = .workspace
            }
        }
    }

    private func emptyRow(_ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(text, systemImage: "plus.circle") }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
    }

    private func agentRow(_ agent: AgentConfig) -> some View {
        AgentRow(agent: agent)
            .tag(SidebarItem.agent(agent.id))
            .help(agent.role.nonEmpty.map { "Role: \($0)" } ?? "")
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
        store.expandedAgentID = id
        selection = .agent(id)
        store.revealRequest = nil
    }

    @ViewBuilder
    private var detail: some View {
        // The board and an agent selected in the sidebar are one view (the agent shows expanded on
        // it), kept as one branch so switching between them animates instead of rebuilding.
        if showsBoard {
            if store.agents.isEmpty {
                WelcomeView(selection: $selection, showNewAgent: $showNewAgent)
            } else {
                WorkspaceView(showNewAgent: $showNewAgent)
            }
        } else {
            switch selection {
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
            case .usage:
                UsageView()
            default:
                ActivityView(selection: $selection)
            }
        }
    }

    private var showsBoard: Bool {
        switch selection {
        case nil, .workspace, .agent: true
        case .activity: store.agents.isEmpty
        default: false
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
                Text("Welcome to Rogerdat").font(.largeTitle.bold())
                Text("Run several Claude and Codex agents at once and see what each one is doing.")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 14) {
                step(1, "Add a subscription", "Connect a Claude or Codex plan. Add as many as you have. If the app it needs isn't on this Mac, Rogerdat installs it for you.",
                     done: !store.accounts.isEmpty, current: store.accounts.isEmpty,
                     action: "Add Subscription") { showAddSubscription = true }
                step(2, "Add a project", "Pick a folder for your agents to work in.",
                     done: !store.projects.isEmpty, current: !store.accounts.isEmpty && store.projects.isEmpty,
                     action: "Choose Folder…") { importingProject = true }
                step(3, "Create an agent", "Give it a name you can call out, like Rick, and optionally a role.",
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
                Circle().fill(done || current ? Phosphor.accent : Color.secondary.opacity(0.25))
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
                        .buttonStyle(.phosphorLink).font(.callout)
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
                .buttonStyle(SidebarIconButtonStyle())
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
                // Signed out (or the check failed): said plainly, instead of the last limits it had, which
                // would look like it's working.
                if case .signedOut = store.authStates[account.id] {
                    Text("Signed out").font(.caption).foregroundStyle(.red)
                } else if case .error(let message) = store.authStates[account.id] {
                    Text(message).font(.caption).foregroundStyle(.orange).lineLimit(1)
                } else if store.usage[account.id] != nil {
                    UsageBatteries(accountID: account.id)
                } else if account.provider.displayName != account.label {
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
                .buttonStyle(SidebarIconButtonStyle())
                .disabled(!canAdd)
                .help(canAdd ? "New agent in \(project.name)" : "Add a subscription first")
        }
    }
}

struct NewAgentRequest: Identifiable {
    let id = UUID()
    var project: UUID?
    var account: UUID? = nil
    /// The board slot it should take (asked from an empty bay).
    var slot: Int? = nil
}

/// The sidebar's small add buttons: an icon that gets a rounded highlight on hover and darkens when
/// pressed, so it reads as clickable.
struct SidebarIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        IconBody(configuration: configuration)
    }

    private struct IconBody: View {
        var configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovering && enabled ? Color.primary : Color.secondary)
                .frame(width: 24, height: 22)
                .background(Color.secondary.opacity(configuration.isPressed ? 0.28 : (hovering && enabled ? 0.16 : 0)),
                            in: .rect(cornerRadius: 6))
                .opacity(enabled ? 1 : 0.4)
                .contentShape(.rect(cornerRadius: 6))
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

/// A faint rounded highlight under a sidebar row while the pointer is on it, so rows read as clickable. Drawn
/// a little past the row's content, out to where the selection highlight sits.
private struct SidebarHover: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.primary.opacity(hovering ? 0.06 : 0))
                    .padding(.horizontal, -8)
                    .padding(.vertical, -3)
            }
            .trackingHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

extension View {
    func sidebarHover() -> some View { modifier(SidebarHover()) }
}
