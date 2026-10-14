import SwiftUI

/// "Continue on another subscription": the same agent moves to another subscription and starts a new
/// thread there with a handoff summary. Useful when one subscription hits its usage limit.
struct MoveAgentSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let agentID: UUID

    @State private var targetID: UUID?
    @State private var model = ""
    @State private var sendHandoff = true
    @State private var showPreview = false

    var body: some View {
        if let agent = store.agent(agentID), let current = store.account(agent.accountID) {
            let rt = store.runtime(for: agentID)
            let targets = store.accounts.filter { $0.id != current.id }
            let target = targetID.flatMap { store.account($0) }
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        AgentAvatar(agent: agent, status: rt.status, size: 36, showsRing: false)
                        Text("Continue \(agent.name) on another subscription")
                            .font(.title3.weight(.semibold)).fontDesign(.rounded)
                    }
                    Text("\(agent.name) keeps its name, focus and permissions, and starts a new thread on the subscription you pick. "
                         + "The conversation so far stays visible above it.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .padding([.horizontal, .top], 20)

                Form {
                    Section("Move to") {
                        ForEach(targets) { account in
                            targetRow(account, selected: targetID == account.id)
                                .contentShape(.rect)
                                .onTapGesture { select(account, agent: agent) }
                        }
                    }
                    if let target {
                        Section("On \(target.label)") {
                            ModelPicker(account: target, model: $model)
                            Toggle("Start right away with a handoff summary", isOn: $sendHandoff)
                            if sendHandoff {
                                DisclosureGroup("Preview summary", isExpanded: $showPreview) {
                                    ScrollView {
                                        Text(handoffText(agent, rt))
                                            .font(.caption.monospaced())
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .frame(maxHeight: 160)
                                }
                            } else {
                                Text("\(agent.name) will wait on the new subscription until you send it a message.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .formStyle(.grouped)

                HStack {
                    if rt.status == .working {
                        Label("\(agent.name)'s current task will be stopped", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }
                    Button("Continue on \(target?.label ?? "…")") {
                        if let target { rt.move(to: target, model: model, sendHandoff: sendHandoff) }
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(target == nil || !isUsable(target))
                }
                .padding()
            }
            .frame(width: 540, height: 600)
            .onAppear {
                if targetID == nil, let first = targets.first(where: { isUsable($0) && $0.provider == current.provider })
                    ?? targets.first(where: isUsable) {
                    select(first, agent: agent)
                }
            }
        }
    }

    private func targetRow(_ account: Account, selected: Bool) -> some View {
        let agents = store.agents.filter { $0.accountID == account.id }
        let busy = agents.filter { store.runtime(for: $0.id).status == .working }.count
        let limited = agents.contains { store.runtime(for: $0.id).status == .rateLimited }
        return HStack(spacing: 10) {
            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(selected ? Color.accentColor : .secondary)
            Image(systemName: account.provider.symbol).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(account.label).fontWeight(.medium)
                Text(rowDetail(account, agents: agents.count, busy: busy, limited: limited))
                    .font(.caption)
                    .foregroundStyle(limited || !isUsable(account) ? .orange : .secondary)
            }
            Spacer()
        }
        .opacity(isUsable(account) ? 1 : 0.5)
    }

    private func rowDetail(_ account: Account, agents: Int, busy: Int, limited: Bool) -> String {
        if !isUsable(account) { return "\(account.provider.displayName) · not signed in" }
        var parts = [account.provider.displayName, "\(agents) agent\(agents == 1 ? "" : "s")"]
        if busy > 0 { parts.append("\(busy) working") }
        if limited { parts.append("an agent here hit the usage limit") }
        return parts.joined(separator: " · ")
    }

    private func isUsable(_ account: Account?) -> Bool {
        guard let account else { return false }
        if case .signedOut = store.authStates[account.id] { return false }
        return true
    }

    private func select(_ account: Account, agent: AgentConfig) {
        guard isUsable(account) else { return }
        if targetID != account.id {
            targetID = account.id
            // Same CLI: keep the model. Different CLI: its models differ, so fall back to the default.
            model = store.account(agent.accountID)?.provider == account.provider ? agent.model : ""
        }
    }

    private func handoffText(_ agent: AgentConfig, _ rt: AgentRuntime) -> String {
        guard let account = store.account(agent.accountID), let project = store.project(agent.projectID) else { return "" }
        return AgentRuntime.handoff(agent: agent, from: account, project: project, transcript: rt.transcript,
                                    changedFiles: rt.changedFiles, status: rt.status, statusNote: rt.statusNote,
                                    currentStep: rt.currentStep, pendingDenials: rt.pendingDenials)
    }
}
