import SwiftUI

/// The one input in the app: a floating glass capsule. With an agent it messages that agent;
/// without one it dispatches by name ("Rick: …"). Questions and permission requests rise out of it
/// as a tinted glass card. Phase 2 voice will morph this same capsule into the listening HUD.
struct FloatingBar: View {
    @Environment(AppStore.self) private var store
    var agentID: UUID?

    @State private var text = ""
    @State private var feedback = ""
    @FocusState private var focused: Bool
    @Namespace private var glass

    var body: some View {
        let agent = agentID.flatMap { store.agent($0) }
        let rt = agentID.map { store.runtime(for: $0) }

        GlassEffectContainer(spacing: 10) {
            VStack(spacing: 10) {
                if let agent, let rt, !rt.pendingDenials.isEmpty {
                    permissionCard(agent, rt)
                        .glassEffectID("card", in: glass)
                } else if let agent, let rt, rt.status == .needsYou {
                    questionCard(agent, rt)
                        .glassEffectID("card", in: glass)
                } else if let agent, let rt, rt.status == .interrupted {
                    interruptedCard(agent, rt)
                        .glassEffectID("card", in: glass)
                } else if !feedback.isEmpty {
                    Text(feedback)
                        .font(.callout)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .glassEffect(.regular, in: .capsule)
                        .glassEffectID("card", in: glass)
                }

                capsule(agent, rt)
                    .glassEffectID("bar", in: glass)
            }
        }
        .frame(maxWidth: 680)
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .animation(.smooth(duration: 0.35), value: rt?.status)
        .animation(.smooth(duration: 0.35), value: rt?.pendingDenials.count)
        .animation(.smooth(duration: 0.35), value: feedback)
        .onAppear { if rt?.status == .needsYou { focused = true } }
        .onChange(of: rt?.status) { if rt?.status == .needsYou { focused = true } }
    }

    // MARK: Capsule

    private func capsule(_ agent: AgentConfig?, _ rt: AgentRuntime?) -> some View {
        let waiting = rt?.status == .needsYou
        return HStack(alignment: .bottom, spacing: 10) {
            Group {
                if let agent {
                    AgentAvatar(agent: agent, status: rt?.status ?? .idle, size: 26)
                } else {
                    Image(systemName: "circle.hexagongrid")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                }
            }
            TextField(placeholder(agent, waiting: waiting), text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.body)
                .lineLimit(1...6)
                .focused($focused)
                .onSubmit(submit)
                .padding(.vertical, 4)

            if let rt, rt.status == .working {
                Button { rt.stop() } label: { Image(systemName: "stop.fill") }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .help("Stop \(agent?.name ?? "agent")")
            }
            Button(action: submit) { Image(systemName: "arrow.up") }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .tint(agent?.color ?? .accentColor)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .glassEffect(.regular.tint(waiting ? Color.orange.opacity(0.15) : .clear).interactive(),
                     in: .rect(cornerRadius: 22))
    }

    private func placeholder(_ agent: AgentConfig?, waiting: Bool) -> String {
        guard let agent else { return "Rick: look for…   or   Rick and Ana: check…" }
        return waiting ? "Answer \(agent.name)…" : "Message \(agent.name)…"
    }

    // MARK: Cards

    private func questionCard(_ agent: AgentConfig, _ rt: AgentRuntime) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "questionmark.bubble.fill").foregroundStyle(.orange)
            Text("\(agent.name) is waiting for your answer").font(.callout.weight(.medium))
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular.tint(.orange.opacity(0.28)), in: .rect(cornerRadius: 16))
    }

    private func interruptedCard(_ agent: AgentConfig, _ rt: AgentRuntime) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "pause.circle.fill").foregroundStyle(.secondary)
            Text("\(agent.name) was interrupted when Round Table closed").font(.callout.weight(.medium))
            Spacer()
            Button("Resume") { rt.resume() }
                .buttonStyle(.glassProminent)
                .tint(agent.color)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }

    private func permissionCard(_ agent: AgentConfig, _ rt: AgentRuntime) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("\(agent.name) needs permission", systemImage: "hand.raised.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.orange)
            ForEach(rt.pendingDenials) { denial in
                HStack(spacing: 8) {
                    Text(denial.summary)
                        .font(.callout)
                        .lineLimit(2)
                        .help(denial.rule)
                    Spacer()
                    Button("Allow Once") { rt.allow(denial, always: false) }
                        .buttonStyle(.glass)
                    Button("Always Allow") { rt.allow(denial, always: true) }
                        .buttonStyle(.glassProminent)
                        .tint(.orange)
                        .help("Remember for \(agent.name): \(denial.rule)")
                }
            }
        }
        .padding(14)
        .glassEffect(.regular.tint(.orange.opacity(0.12)), in: .rect(cornerRadius: 18))
    }

    // MARK: Actions

    private func submit() {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        if let agentID {
            store.runtime(for: agentID).send(message)
        } else {
            feedback = store.dispatch(message)
            Task {
                try? await Task.sleep(for: .seconds(4))
                feedback = ""
            }
        }
        text = ""
    }
}
