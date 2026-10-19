import SwiftUI

struct AccountsView: View {
    @Environment(AppStore.self) private var store
    /// Show just this subscription (selected in the sidebar).
    var only: UUID? = nil
    @State private var showAdd = false
    @State private var reconnect: Account?
    @State private var pendingRemoval: Account?
    @State private var newAgentRequest: NewAgentRequest?

    var body: some View {
        List {
            SetupIntro(text: "A subscription is one of your Claude or Codex plans. Agents run on a subscription and use its limits; several agents can share one.").listRowSeparator(.hidden)
            if store.accounts.isEmpty {
                ContentUnavailableView {
                    Label("No subscriptions yet", systemImage: "person.crop.circle.badge.plus")
                } description: {
                    Text("Add each Claude or Codex subscription you want your agents to use.")
                } actions: {
                    Button("Add Subscription") { showAdd = true }.buttonStyle(.borderedProminent)
                }
            }
            ForEach(store.accounts.filter { only == nil || $0.id == only }) { account in
                AccountRow(account: account,
                           onSignIn: { reconnect = account },
                           onRemove: { pendingRemoval = account },
                           onNewAgent: { newAgentRequest = NewAgentRequest(project: nil, account: account.id) })
                    // macOS aligns the divider with the row's text, which here is the "Connected" label,
                    // leaving a stray half line; the rows' spacing separates them well enough.
                    .listRowSeparator(.hidden)
            }
            // The tool each listed subscription runs through: version, and Install or Update when needed.
            let providers = Provider.allCases.filter { p in
                store.accounts.contains { $0.provider == p && (only == nil || $0.id == only) }
            }
            if !providers.isEmpty {
                Section("Command-line tool\(providers.count > 1 ? "s" : "")") {
                    ForEach(providers) { ToolStatusRow(provider: $0) }
                }
            }
        }
        .radioTopBar(only.flatMap { store.account($0) }.map { "\($0.provider.displayName) subscription" } ?? "Subscriptions")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 6) {
                    Button { showAdd = true } label: { Label("Add", systemImage: "plus").labelStyle(KeyLabelStyle()) }
                        .help("Add a subscription")
                    Button("Check All", systemImage: "arrow.clockwise") { Task { await store.refreshAllAuth() } }
                        .labelStyle(.iconOnly)
                        .help("Check every subscription's sign-in")
                }
                .buttonStyle(KeyButtonStyle())
                .topBarTrailingEdge()
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .sheet(isPresented: $showAdd) { AddSubscriptionSheet() }
        .sheet(item: $reconnect) { AddSubscriptionSheet(reconnect: $0) }
        .sheet(item: $newAgentRequest) { request in
            NewAgentSheet(onCreate: { _ in }, preselectedAccount: request.account)
        }
        .confirmationDialog("Remove \(pendingRemoval?.label ?? "")?", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })
        ) {
            Button("Remove Subscription and Its Agents", role: .destructive) {
                if let pendingRemoval { store.removeAccount(pendingRemoval.id) }
                pendingRemoval = nil
            }
        } message: {
            Text("Its agents are removed from Rogerdat. Conversations already saved are kept.")
        }
    }
}

private struct AccountRow: View {
    @Environment(AppStore.self) private var store
    var account: Account
    var onSignIn: () -> Void
    var onRemove: () -> Void
    var onNewAgent: () -> Void

    var body: some View {
        let state = store.authStates[account.id] ?? .unknown
        let agents = store.agents.filter { $0.accountID == account.id }
        HStack(alignment: .top, spacing: 12) {
            SettingsTile(symbol: account.provider.symbol)
            VStack(alignment: .leading, spacing: 4) {
                Text(account.label).font(.headline)
                Text("\(account.provider.displayName) subscription").font(.caption).foregroundStyle(.secondary)
                // Hidden once it's known to be signed out: the last limits it had would look current.
                if state != .signedOut {
                    UsageBatteries(accountID: account.id, detailed: true)
                        .padding(.top, 2)
                }
                AgentsUsing(agents: agents, empty: "No agents use this subscription yet", onNewAgent: onNewAgent)
                    .padding(.top, 2)
            }
            .help(account.configDir)
            Spacer()
            switch state {
            case .unknown, .checking:
                ProgressView().controlSize(.small)
            case .signedIn(let who):
                Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(Phosphor.accent).help(who)
            case .signedOut:
                Button("Sign In", action: onSignIn).buttonStyle(.borderedProminent)
            case .error(let message):
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            Menu {
                Button("Sign In Again", action: onSignIn)
                Button("Check Connection") { Task { await store.refreshAuth(account) } }
                Divider()
                Button("Remove…", role: .destructive, action: onRemove)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.vertical, 8)
    }
}

/// Subscriptions and projects use a rounded square; only agents are circles.
struct SettingsTile: View {
    var symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 34, height: 34)
            .background(Color.secondary.opacity(0.14), in: .rect(cornerRadius: 9))
    }
}

/// Which agents use a subscription or work in a project, as their round avatars; or a way to add one.
struct AgentsUsing: View {
    @Environment(AppStore.self) private var store
    var agents: [AgentConfig]
    var empty: String
    var prefix = "Used by"
    var onNewAgent: () -> Void

    var body: some View {
        if agents.isEmpty {
            HStack(spacing: 8) {
                Text(empty).font(.caption).foregroundStyle(.secondary)
                Button("New Agent", action: onNewAgent).buttonStyle(.phosphorLink).font(.caption)
            }
        } else {
            HStack(spacing: 6) {
                Text("\(prefix) \(Radio.join(agents.map(\.name)))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

/// A one-line explanation at the top of a setup screen.
struct SetupIntro: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.vertical, 4)
    }
}

struct ProjectsView: View {
    @Environment(AppStore.self) private var store
    /// Show just this project (selected in the sidebar).
    var only: UUID? = nil
    @State private var importing = false
    @State private var newAgentRequest: NewAgentRequest?

    var body: some View {
        List {
            SetupIntro(text: "A project is a folder on your Mac that agents work in. Several agents can share one project.")
            if store.projects.isEmpty {
                Text("No projects yet. Add a folder your agents will work in.").foregroundStyle(.secondary)
            }
            ForEach(store.projects.filter { only == nil || $0.id == only }) { project in
                let agents = store.agents.filter { $0.projectID == project.id }
                HStack(alignment: .top, spacing: 12) {
                    SettingsTile(symbol: "folder")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(project.name).font(.headline)
                        Text(project.path)
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                        AgentsUsing(agents: agents, empty: "No agents work here yet", prefix: "Agents here:") { newAgentRequest = NewAgentRequest(project: project.id) }
                            .padding(.top, 2)
                    }
                    Spacer()
                    Button("Show in Finder", systemImage: "arrow.up.forward.app") {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: project.path)
                    }
                    .labelStyle(.iconOnly)
                    Button("Remove", systemImage: "trash", role: .destructive) { store.removeProject(project.id) }
                        .labelStyle(.iconOnly)
                        .help(agents.isEmpty ? "Remove project" : "Also removes its \(agents.count) agent(s)")
                }
                .padding(.vertical, 8)
            }
        }
        .radioTopBar(only.flatMap { store.project($0) }?.name ?? "Projects")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { importing = true } label: { Label("Add", systemImage: "plus").labelStyle(KeyLabelStyle()) }
                    .buttonStyle(KeyButtonStyle())
                    .help("Add a project folder")
                    .topBarTrailingEdge()
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { urls.forEach(store.addProject) }
        }
        .sheet(item: $newAgentRequest) { request in
            NewAgentSheet(onCreate: { _ in }, preselectedProject: request.project)
        }
    }
}

/// Dispatch: optional brain thread, radio voice, and how chatty announcements are.
struct DispatchSettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(VoiceController.self) private var voice

    var body: some View {
        let settings = store.dispatchSettings
        let brainAccount = settings.brainAccountID.flatMap { store.account($0) }
        Form {
            Section {
                Picker("Subscription", selection: Binding(
                    get: { settings.brainAccountID },
                    set: { id in
                        store.updateDispatch {
                            $0.brainAccountID = id
                            $0.brainModel = id.flatMap { store.account($0) }?.provider == .codex ? "gpt-6-luna" : "haiku"
                        }
                        voice.warmUpBrain()
                    })
                ) {
                    Text("Off (on-device only)").tag(UUID?.none)
                    // The brain runs on Claude or Codex; OpenCode subscriptions are for agents.
                    ForEach(store.accounts.filter { $0.provider != .opencode }) { account in
                        Text("\(account.label) (\(account.provider.displayName))").tag(Optional(account.id))
                    }
                }
                if let brainAccount {
                    ModelPicker(account: brainAccount, model: Binding(
                        get: { store.dispatchSettings.brainModel },
                        set: { model in store.updateDispatch { $0.brainModel = model }; voice.warmUpBrain() }))
                    HStack {
                        BrainStatusLabel(state: voice.brainState, available: voice.brainAvailable)
                        Spacer()
                        Button("Start Fresh Thread") { voice.resetBrainThread(); voice.warmUpBrain() }
                            .disabled(voice.brainState == .starting || !voice.brainAvailable)
                            .help("Ends the brain's current thread and starts a new one. Its memory of this session is cleared; the board is sent again with the next request.")
                    }
                }
            } header: {
                Text("Dispatch brain")
            } footer: {
                Text("Simple commands are always handled instantly on your Mac. The brain handles everything else and "
                     + "writes the finish summaries. It has no access to files or commands: Rogerdat sends it the board "
                     + "with each request. A small, fast model keeps it quick and cheap.")
            }

            Section {
                Picker("Voice", selection: Binding(
                    get: { settings.voiceID }, set: { id in store.updateDispatch { $0.voiceID = id }; voice.testVoice() })
                ) {
                    Text("Automatic (\(DispatchVoice.bestVoice?.name ?? "default"))").tag(String?.none)
                    ForEach(DispatchVoice.goodVoices, id: \.identifier) { v in
                        Text("\(v.name) · \(Locale.current.localizedString(forIdentifier: v.language) ?? v.language)")
                            .tag(Optional(v.identifier))
                    }
                }
                LabeledContent("Speed") {
                    HStack(spacing: 10) {
                        // Plays the radio check on release, so each setting can be heard.
                        Slider(value: Binding(get: { store.dispatchSettings.speed },
                                              set: { v in store.updateDispatch { $0.voiceSpeed = (v * 100).rounded() / 100 } }),
                               in: 0.75...1.25) { editing in   // centered on the natural pace
                            if !editing { voice.testVoice() }
                        }
                        .frame(maxWidth: 220)
                        Text(Self.speedLabel(store.dispatchSettings.speed))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 64, alignment: .trailing)
                        Button("Reset") { store.updateDispatch { $0.voiceSpeed = nil }; voice.testVoice() }
                            .buttonStyle(.borderless)
                            .disabled(store.dispatchSettings.voiceSpeed == nil)
                            .help("Back to \(Self.speedLabel(DispatchSettings.defaultVoiceSpeed))")
                    }
                }
                Toggle("Walkie-talkie effect", isOn: Binding(
                    get: { settings.radioEffect }, set: { on in store.updateDispatch { $0.radioEffect = on } }))
                HStack {
                    Text("Hold Right Option anywhere to talk to Dispatch.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Test Voice", systemImage: "speaker.wave.2") { voice.testVoice() }
                }
                if !voice.hasAccessibility {
                    HStack {
                        Text("The key only works while Rogerdat is in front.").font(.caption).foregroundStyle(.orange)
                        Spacer()
                        Button("Allow in All Apps…") { voice.requestAccessibility() }
                    }
                }
            } header: {
                Text("Voice")
            } footer: {
                HStack(alignment: .firstTextBaseline) {
                    Text(DispatchVoice.goodVoices.isEmpty
                         ? "Only basic voices are installed. Natural-sounding ones are a free download from Apple."
                         : "Only natural-sounding (Enhanced and Premium) voices are listed. More are a free download from Apple.")
                    Spacer()
                    Button("Get Voices…") {
                        // Spoken Content; voices download from its System voice menu → Manage Voices…
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.universalaccess?SpokenContent")!)
                    }
                    .help("Opens Spoken Content in System Settings. Choose System voice → Manage Voices…, then tick a Premium or Enhanced voice.")
                }
            }

            Section {
                LabeledContent("Commands logged", value: "\(DispatchMemory.logCount())")
                LabeledContent("Reply lines learned", value: "\(Radio.learnedCount)")
                Button("Show Log in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([DispatchMemory.logURL])
                }
                .disabled(DispatchMemory.logCount() == 0)
            } header: {
                Text("Learning")
            } footer: {
                Text("Every command is logged with how it was handled and how long it took. Wordings that keep going "
                     + "to the brain are candidates for the instant phrase list. Good brain replies become reusable lines, "
                     + "so instant replies keep varying.")
            }

            Section {
                Picker("Announce", selection: Binding(
                    get: { settings.announce }, set: { level in store.updateDispatch { $0.announce = level } })
                ) {
                    ForEach(DispatchSettings.Announce.allCases) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Announcements")
            } footer: {
                Text("Dispatch calls in when an agent finishes, asks something, gets blocked or hits a limit. "
                     + "\"Long runs\" skips quick answers under a minute. Finish calls include next steps when the brain is on.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)   // the radio's body shows through
        .radioTopBar("Dispatch")
    }
}

extension DispatchSettingsView {
    /// "Normal", "+4%", "−10%": relative to the voice's natural pace.
    static func speedLabel(_ speed: Double) -> String {
        let percent = Int(((speed - 1) * 100).rounded())
        return percent == 0 ? "Normal" : (percent > 0 ? "+\(percent)%" : "−\(-percent)%")
    }
}

/// The brain's state in words: starting, ready since when, or why it isn't.
private struct BrainStatusLabel: View {
    var state: BrainProcess.State
    var available: Bool

    var body: some View {
        HStack(spacing: 6) {
            switch state {
            case _ where !available:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("Unavailable (signed out or out of usage); using on-device only")
            case .starting:
                ProgressView().controlSize(.mini)
                Text("Starting fresh thread…")
            case .ready(let since):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Ready · fresh thread since \(since.formatted(date: .omitted, time: .shortened))")
            case .failed(let message):
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                Text(message)
            case .idle:
                Image(systemName: "circle.dotted").foregroundStyle(.secondary)
                Text("Starts with the next request")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .animation(.smooth, value: state)
    }
}
