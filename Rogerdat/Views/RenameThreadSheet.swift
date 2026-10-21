import SwiftUI

/// Renames an agent's thread, in the CLI's own records: the provider's apps show the new name too.
struct RenameThreadSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let agentID: UUID

    @State private var name = ""
    @State private var renaming = false
    @State private var failure: String?
    @FocusState private var focused: Bool

    /// Claude and Codex threads that have started (a new thread has nothing to rename until its first message).
    static func available(_ agent: AgentConfig, in store: AppStore) -> Bool {
        agent.sessionID != nil && store.account(agent.accountID).map { $0.provider != .opencode } == true
    }

    var body: some View {
        if let agent = store.agent(agentID), let account = store.account(agent.accountID) {
            let rt = store.runtime(for: agentID)
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Rename \(agent.name)'s Thread").font(.title3.weight(.semibold)).fontDesign(.rounded)
                    Text("The new name also shows in \(account.provider == .claude ? "Claude Code and Claude Desktop" : "the Codex app") "
                         + "when they share this subscription's folder.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                TextField("Thread name", text: $name, prompt: Text("Thread name"))
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { rename(agent) }
                if let failure {
                    Text(failure).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                } else if rt.status == .working {
                    Label("\(agent.name) is working. Rename the thread once it's done.", systemImage: "clock")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    if renaming { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }
                    Button("Rename") { rename(agent) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(trimmed.isEmpty || trimmed == agent.threadTitle || renaming || rt.status == .working)
                }
            }
            .padding(20)
            .frame(width: 420)
            .onAppear {
                name = agent.threadTitle
                focused = true
            }
        }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func rename(_ agent: AgentConfig) {
        guard !trimmed.isEmpty, trimmed != agent.threadTitle, !renaming else { return }
        renaming = true
        failure = nil
        Task {
            failure = await store.runtime(for: agentID).renameThread(trimmed)
            renaming = false
            if failure == nil { dismiss() }
        }
    }
}
