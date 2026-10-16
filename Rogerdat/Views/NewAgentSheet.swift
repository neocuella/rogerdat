import SwiftUI

struct NewAgentSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var onCreate: (UUID) -> Void
    var preselectedAccount: UUID? = nil
    var preselectedProject: UUID? = nil

    @State private var name = ""
    @State private var choosingFolder = false
    private static let newProjectTag = UUID()
    @State private var accountID: UUID?
    @State private var projectID: UUID?
    @State private var threadID: String = ""   // "" = new thread
    @State private var threads: [ThreadInfo] = []
    @State private var loadingThreads = false
    @State private var role = ""
    @State private var preset: PermissionPreset = .standard
    @State private var isolated = false
    @State private var model = ""          // "" = the CLI's default
    @State private var effort: String?     // nil = the model's default

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Name", text: $name, prompt: Text("Rick"))
                if nameTaken {
                    Text("Another agent already uses this name.").font(.caption).foregroundStyle(.red)
                } else if let similar = store.similarlyNamedAgent(to: trimmedName) {
                    Text("Sounds close to \(similar.name). Voice commands may mix them up.")
                        .font(.caption).foregroundStyle(.orange)
                }

                Picker("Subscription", selection: $accountID) {
                    ForEach(store.accounts) { account in
                        Text("\(account.label) (\(account.provider.displayName))").tag(Optional(account.id))
                    }
                }
                Text("The Claude or Codex plan this agent runs on, and whose limits it uses.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Project", selection: Binding(
                    get: { projectID },
                    set: { value in
                        // "New Project…" opens the folder picker; the menu keeps the old choice meanwhile.
                        if value == Self.newProjectTag { choosingFolder = true } else { projectID = value }
                    })
                ) {
                    ForEach(store.projects) { Text($0.name).tag(Optional($0.id)) }
                    Divider()
                    Text("New Project…").tag(Optional(Self.newProjectTag))
                }
                Text("The folder it works in.").font(.caption).foregroundStyle(.secondary)
                Picker("Thread", selection: $threadID) {
                    Text("New thread").tag("")
                    if !threads.isEmpty { Divider() }
                    ForEach(threads) { thread in
                        Text("\(thread.title)  ·  \(thread.date.formatted(.relative(presentation: .named)))")
                            .tag(thread.id)
                    }
                }
                .overlay(alignment: .trailing) {
                    if loadingThreads { ProgressView().controlSize(.small).padding(.trailing, 28) }
                }

                TextField("Role", text: $role, prompt: Text("Optional. e.g. Owns the backend folder; doesn't touch the frontend."),
                          axis: .vertical)
                    .help("What this agent is for, kept on every turn. Leave it empty for an open thread.")
                    .lineLimit(2...5)

                Picker("Permissions", selection: $preset) {
                    ForEach(PermissionPreset.allCases) { Text($0.displayName).tag($0) }
                }
                Text(preset.summary).font(.caption).foregroundStyle(.secondary)

                if threadID.isEmpty {
                    Toggle("Isolated (own git worktree)", isOn: $isolated)
                }
                ModelPicker(account: accountID.flatMap { store.account($0) }, model: $model, effort: $effort)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Create Agent", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid)
            }
            .padding()
        }
        .frame(width: 520, height: 560)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            store.addProject(url: url)
            projectID = store.projects.first { $0.path == url.path }?.id ?? projectID
        }
        .onAppear {
            accountID = accountID ?? preselectedAccount ?? store.accounts.first?.id
            projectID = projectID ?? preselectedProject ?? store.projects.first?.id
            #if DEBUG
            InputDiagnostics.write("new agent sheet: project = \(projectID.flatMap { store.project($0)?.name } ?? "none")")
            #endif
        }
        .task(id: "\(accountID?.uuidString ?? "")|\(projectID?.uuidString ?? "")") { await loadThreads() }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    private var nameTaken: Bool { !trimmedName.isEmpty && store.agent(named: trimmedName) != nil }
    private var isValid: Bool { !trimmedName.isEmpty && !nameTaken && accountID != nil && projectID != nil }

    private func loadThreads() async {
        threadID = ""
        threads = []
        guard let accountID, let projectID,
              let account = store.account(accountID), let project = store.project(projectID) else { return }
        loadingThreads = true
        let found = await Task.detached { SessionDiscovery.threads(for: account, projectPath: project.path) }.value
        // Hide threads already attached to another agent.
        let used = Set(store.agents.compactMap(\.sessionID))
        threads = found.filter { !used.contains($0.id) }
        loadingThreads = false
    }

    private func create() {
        guard let accountID, let projectID else { return }
        let thread = threads.first { $0.id == threadID }
        var agent = AgentConfig(
            name: trimmedName, accountID: accountID, projectID: projectID,
            role: role.trimmingCharacters(in: .whitespacesAndNewlines), preset: preset,
            isolated: thread == nil && isolated,
            model: model.trimmingCharacters(in: .whitespaces),
            sessionID: thread?.id, threadTitle: thread?.title ?? "", onWorkspace: true)
        agent.effort = effort
        store.addAgent(agent)
        onCreate(agent.id)
        dismiss()
    }
}
