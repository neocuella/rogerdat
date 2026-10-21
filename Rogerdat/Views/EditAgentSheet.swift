import SwiftUI

/// Changes what can safely change on an existing agent. Subscription, project and thread are fixed:
/// the history lives in that subscription's folder for that project.
struct EditAgentSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let agentID: UUID

    @State private var name = ""
    @State private var colorIndex = 0
    @State private var role = ""
    @State private var preset: PermissionPreset = .standard
    @State private var model = ""
    @State private var effort: String?
    @State private var rules: [String] = []
    @State private var loaded = false
    @State private var confirmDelete = false

    var body: some View {
        if let agent = store.agent(agentID) {
            let account = store.account(agent.accountID)
            let rt = store.runtime(for: agentID)
            VStack(spacing: 0) {
                Form {
                    Section {
                        HStack(spacing: 12) {
                            TextField("Name", text: $name, prompt: Text("Name"))
                                .labelsHidden()
                                .textFieldStyle(.plain)
                                .font(.title2.weight(.semibold))
                                .fontDesign(.rounded)
                        }
                        if nameTaken {
                            Text("Another agent already uses this name.").font(.caption).foregroundStyle(.red)
                        } else if let similar = store.similarlyNamedAgent(to: trimmedName, excluding: agentID) {
                            Text("Sounds close to \(similar.name). Voice commands may mix them up.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        LabeledContent("Color") { ColorSwatches(index: $colorIndex) }
                    }

                    Section {
                        TextField("Role", text: $role, prompt: Text("Optional. e.g. Owns the backend folder; doesn't touch the frontend."),
                                  axis: .vertical)
                            .lineLimit(2...5)
                            .labelsHidden()
                    } header: {
                        Text("Role")
                    } footer: {
                        Text("What this agent is for, kept on every turn. Leave it empty for an open thread.")
                    }

                    Section("Behavior") {
                        Picker("Permissions", selection: $preset) {
                            ForEach(PermissionPreset.allCases) { Text($0.displayName).tag($0) }
                        }
                        Text(preset.summary).font(.caption).foregroundStyle(.secondary)
                        ModelPicker(account: account, model: $model, effort: $effort)
                    }

                    if account?.provider == .claude {
                        Section("Remembered permissions") {
                            if rules.isEmpty {
                                Text("None yet. Anything you approve with Always Allow appears here.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            ForEach(rules, id: \.self) { rule in
                                HStack {
                                    Text(rule).font(.callout.monospaced()).lineLimit(2)
                                    Spacer()
                                    Button("Remove", systemImage: "minus.circle.fill") { rules.removeAll { $0 == rule } }
                                        .labelStyle(.iconOnly)
                                        .buttonStyle(.borderless)
                                        .foregroundStyle(.red)
                                }
                            }
                        }
                    }

                    Section {
                        LabeledContent("Subscription",
                                       value: account.map { "\($0.provider.displayName) · \($0.label)" } ?? "Unknown")
                        LabeledContent("Project", value: store.project(agent.projectID)?.name ?? "Unknown")
                        LabeledContent("Thread") {
                            HStack(spacing: 8) {
                                Text(threadLabel(agent)).lineLimit(1).truncationMode(.tail)
                                if RenameThreadSheet.available(agent, in: store) {
                                    Button("Rename…") {
                                        dismiss()
                                        store.renamingAgentID = agentID
                                    }
                                    .disabled(rt.status == .working)
                                }
                            }
                        }
                        LabeledContent("Isolated", value: agent.isolated ? "Own git worktree" : "No")
                        if store.accounts.count > 1 {
                            Button("Continue on Another Subscription…") {
                                dismiss()
                                store.movingAgentID = agentID
                            }
                        }
                    } header: {
                        Text("Fixed")
                    } footer: {
                        Text("The conversation is stored with this subscription and project. To switch subscription, continue the agent on another one; its history comes along.")
                    }

                    Section {
                        Button("Delete Agent…", role: .destructive) { confirmDelete = true }
                    }
                }
                .formStyle(.grouped)

                HStack {
                    if rt.status == .working && hasChanges(agent) {
                        Label("Applies after \(agent.name) finishes the current task", systemImage: "clock")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }
                    Button("Save") { save(agent) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(trimmedName.isEmpty || nameTaken || !hasChanges(agent))
                }
                .padding()
            }
            .frame(width: 540, height: 640)
            .onAppear { if !loaded { load(agent) } }
            .confirmationDialog("Delete \(agent.name)?", isPresented: $confirmDelete) {
                Button("Delete Agent", role: .destructive) {
                    dismiss()
                    store.deleteAgent(agentID)
                }
            } message: {
                Text("\(agent.name) is removed from Rogerdat. The thread itself stays in the CLI and can be attached again later.")
            }
        }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    private var nameTaken: Bool {
        guard let other = store.agent(named: trimmedName) else { return false }
        return other.id != agentID
    }

    private func threadLabel(_ agent: AgentConfig) -> String {
        if let title = agent.threadTitle.nonEmpty { return title }
        if let sid = agent.sessionID { return "Thread \(sid.prefix(8))" }
        return "New thread (not started yet)"
    }

    private func load(_ agent: AgentConfig) {
        name = agent.name
        colorIndex = agent.colorIndex ?? 0
        role = agent.role
        preset = agent.preset
        model = agent.model
        effort = agent.effort
        rules = agent.allowedTools ?? []
        loaded = true
    }

    private func hasChanges(_ agent: AgentConfig) -> Bool {
        trimmedName != agent.name || colorIndex != (agent.colorIndex ?? 0) || role != agent.role
            || preset != agent.preset || model != agent.model || effort != agent.effort || rules != (agent.allowedTools ?? [])
    }

    private func save(_ agent: AgentConfig) {
        // Only focus, permissions, model and rules change how the CLI runs; name and color are display-only.
        let affectsRun = role != agent.role || preset != agent.preset || model != agent.model || effort != agent.effort
            || rules != (agent.allowedTools ?? []) || trimmedName != agent.name
        store.updateAgent(agentID) {
            $0.name = trimmedName
            $0.colorIndex = colorIndex
            $0.role = role.trimmingCharacters(in: .whitespacesAndNewlines)
            $0.preset = preset
            $0.model = model.trimmingCharacters(in: .whitespaces)
            $0.effort = effort
            $0.allowedTools = rules.isEmpty ? nil : rules
        }
        if affectsRun { store.runtime(for: agentID).settingsChanged() }
        dismiss()
    }
}
