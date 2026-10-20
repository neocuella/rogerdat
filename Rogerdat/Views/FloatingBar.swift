import SwiftUI

/// The one input in the app: a floating glass capsule. With an agent it messages that agent;
/// without one it dispatches by name ("Rick: …"). Questions and permission requests rise out of it
/// as a tinted glass card. While the Chief talks to Dispatch, the same capsule shows the words and
/// a glow that follows the voice.
struct FloatingBar: View {
    @Environment(AppStore.self) private var store
    @Environment(VoiceController.self) private var voice
    var agentID: UUID?
    /// Only the question and permission cards, for above the board console (which is the input).
    var cardsOnly = false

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
                } else if let agent, let rt, rt.status == .error, rt.refusedInOpenThread != nil {
                    openElsewhereCard(agent, rt)
                        .glassEffectID("card", in: glass)
                } else if !feedback.isEmpty {
                    Text(feedback)
                        .font(.callout)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .glassEffect(.regular, in: .capsule)
                        .glassEffectID("card", in: glass)
                }

                if !cardsOnly {
                    capsule(agent, rt)
                        .glassEffectID("bar", in: glass)
                }
            }
        }
        .frame(maxWidth: 680)
        .padding(.horizontal, 20)
        .padding(.bottom, cardsOnly ? 8 : 16)
        .animation(.smooth(duration: 0.35), value: rt?.status)
        .animation(.smooth(duration: 0.35), value: rt?.pendingDenials.count)
        .animation(.smooth(duration: 0.35), value: rt?.refusedInOpenThread)
        .animation(.smooth(duration: 0.35), value: feedback)
        .onAppear {
            if !cardsOnly { voice.barsOnScreen += 1 }
            if rt?.status == .needsYou { focused = true }
        }
        .onDisappear { if !cardsOnly { voice.barsOnScreen -= 1 } }
        .onChange(of: rt?.status) { if rt?.status == .needsYou { focused = true } }
    }

    // MARK: Capsule

    /// Dispatch is using this bar right now.
    private var voiceMode: Bool { voice.overlayVisible && voice.inApp }

    private func capsule(_ agent: AgentConfig?, _ rt: AgentRuntime?) -> some View {
        let waiting = rt?.status == .needsYou
        return Group {
            if voiceMode {
                VoiceLine()
                    .font(.body)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .padding(.leading, 10)
                    .padding(.trailing, 6)
                    .padding(.vertical, 6)
                    .transition(.opacity)
            } else {
                inputRow(agent, rt, waiting: waiting)
                    .transition(.opacity)
            }
        }
        .glassEffect(.regular.tint(waiting && !voiceMode ? Color.orange.opacity(0.15) : .clear).interactive(),
                     in: .rect(cornerRadius: 22))
        // On top of the glass, which would otherwise mute it.
        .overlay {
            CardGlow(active: voiceMode && (voice.phase == .listening || voice.phase == .thinking), cornerRadius: 22,
                     reach: 40, followsVoice: voice.phase == .listening)
        }
        .animation(.smooth(duration: 0.25), value: voiceMode)
    }

    private func inputRow(_ agent: AgentConfig?, _ rt: AgentRuntime?, waiting: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 10) {
            Group {
                if let agent, let provider = store.account(agent.accountID)?.provider {
                    Image(systemName: provider.symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(agent.color)
                        .frame(width: 26, height: 26)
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
                .tint(agent?.color ?? Phosphor.accent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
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
            Text("\(agent.name) was interrupted when Rogerdat closed").font(.callout.weight(.medium))
            Spacer()
            Button("Resume") { rt.resume() }
                .buttonStyle(PhosphorActionStyle(large: true))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }

    /// The message was refused: the thread is open in another app (ThreadLock). Carrying on in a fork of it.
    private func openElsewhereCard(_ agent: AgentConfig, _ rt: AgentRuntime) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.on.rectangle").foregroundStyle(.secondary)
            Text("\(agent.name)'s thread is open in another app").font(.callout.weight(.medium))
            Spacer()
            Button("Continue in a New Thread") { rt.continueInNewThread() }
                .buttonStyle(PhosphorActionStyle(large: true))
                .help("Carries on in a copy of this thread, with its whole history. The original stays as it is in the other app.")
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
                        .buttonStyle(PhosphorActionStyle(large: true))
                    Button("Always Allow") { rt.allow(denial, always: true) }
                        .buttonStyle(PhosphorActionStyle(large: true))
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
