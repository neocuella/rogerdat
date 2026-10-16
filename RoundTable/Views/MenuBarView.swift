import SwiftUI

struct MenuBarView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Round Table").font(.headline)
                Spacer()
                if store.attentionCount > 0 {
                    Text("\(store.attentionCount) need\(store.attentionCount == 1 ? "s" : "") you")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .padding(10)
            Divider()

            if store.agents.isEmpty {
                Text("No agents yet").foregroundStyle(.secondary).padding(10)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(sortedAgents) { agent in
                            let waiting = store.runtime(for: agent.id).status.needsAttention
                            Button { store.reveal(agent.id) } label: {
                                AgentRow(agent: agent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(waiting ? Color.orange.opacity(0.12) : .clear,
                                                in: .rect(cornerRadius: 10))
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(10)
                }
                .frame(maxHeight: 360)
            }

            Divider()
            VoiceStatusRow()
            Divider()
            MenuDispatchField()
            Divider()
            HStack {
                Button("Open Round Table") {
                    if MainWindow.open == nil { MainWindow.open = { openWindow(id: "main") } }
                    MainWindow.bringToFront()
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
            .padding(10)
        }
        .frame(width: 340)
        .onAppear { store.openMainWindow = store.openMainWindow ?? { openWindow(id: "main") } }
    }

    /// Agents that need the user first, then the rest in their usual order.
    private var sortedAgents: [AgentConfig] {
        let waiting = store.agents.filter { store.runtime(for: $0.id).status.needsAttention }
        return waiting + store.agents.filter { !store.runtime(for: $0.id).status.needsAttention }
    }
}

/// Compact dispatcher for the menu bar panel: "Rick: do X".
private struct MenuDispatchField: View {
    @Environment(AppStore.self) private var store
    @State private var text = ""
    @State private var feedback = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "text.bubble").foregroundStyle(.secondary)
                TextField("Rick: look for…", text: $text)
                    .textFieldStyle(.plain)
                    .onSubmit {
                        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                        feedback = store.dispatch(text)
                        text = ""
                    }
            }
            if !feedback.isEmpty {
                Text(feedback).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
    }
}

/// Push-to-talk hint, plus a way to grant Accessibility so the hotkey works in any app.
private struct VoiceStatusRow: View {
    @Environment(VoiceController.self) private var voice

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Hold Right Option to talk to Dispatch", systemImage: "antenna.radiowaves.left.and.right")
                .font(.callout)
            if !voice.hasAccessibility {
                HStack {
                    Text("Works only while Round Table is in front.").font(.caption).foregroundStyle(.secondary)
                    Button("Allow in all apps…") { voice.requestAccessibility() }
                        .buttonStyle(.phosphorLink).font(.caption)
                }
            }
            if let note = voice.modelNote {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
    }
}
