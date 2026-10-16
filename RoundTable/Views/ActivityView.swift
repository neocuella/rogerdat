import SwiftUI

/// Home view. The sidebar says who exists and their state; this says what is waiting on you
/// (answerable in place) and what happened recently across all agents.
struct ActivityView: View {
    @Environment(AppStore.self) private var store
    @Binding var selection: SidebarItem?
    /// The timeline shows the last 24 hours, a page at a time; older events load on request.
    @State private var showOlder = false
    @State private var limit = 30
    private let pageSize = 30

    var body: some View {
        let waiting = store.agents.filter { store.runtime(for: $0.id).status.needsAttention }
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !waiting.isEmpty {
                    section("Needs You") {
                        ForEach(waiting) { agent in
                            AttentionCard(agent: agent) { selection = .agent(agent.id) }
                        }
                    }
                }
                section("Recent") {
                    let dayAgo = Date.now.addingTimeInterval(-86_400)
                    let recent = store.activity.filter { $0.date > dayAgo }
                    let events = showOlder ? store.activity : recent
                    if store.activity.isEmpty {
                        Text("Nothing yet. Send a task with the bar below, like  Rick: check the API tests.")
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        if events.isEmpty {
                            Text("Nothing in the last 24 hours.").foregroundStyle(.secondary).padding(.vertical, 8)
                        }
                        VStack(spacing: 0) {
                            ForEach(events.prefix(limit)) { event in
                                if let agent = store.agent(event.agentID) {
                                    ActivityRow(event: event, agent: agent) { selection = .agent(agent.id) }
                                }
                            }
                        }
                        if events.count > limit {
                            Button("Show more") { limit += pageSize }.buttonStyle(.phosphorLink).padding(.leading, 10)
                        } else if !showOlder && store.activity.count > recent.count {
                            Button("Show earlier activity") { showOlder = true; limit += pageSize }
                                .buttonStyle(.phosphorLink).padding(.leading, 10)
                        }
                    }
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
            // Clicking around the cards goes back to Dispatch.
            .background { Color.clear.contentShape(.rect).onTapGesture { store.clearSelection() } }
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
        // The same radio console as the board: Dispatch, or the agent picked with Answer.
        .safeAreaBar(edge: .bottom) { DispatchConsole() }
        .onDisappear { store.clearSelection() }
        .radioTopBar("Activity", detail: subtitle)
        .animation(.smooth, value: waiting.map(\.id))
    }

    private var subtitle: String {
        let statuses = store.agents.map { store.runtime(for: $0.id).status }
        let working = statuses.filter { $0 == .working }.count
        let waiting = statuses.filter(\.needsAttention).count
        var parts: [String] = []
        if waiting > 0 { parts.append("\(waiting) need\(waiting == 1 ? "s" : "") you") }
        parts.append(working > 0 ? "\(working) working" : "All quiet")
        return parts.joined(separator: " · ")
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.title3.weight(.semibold))
                .fontDesign(.rounded)
            content()
        }
    }
}

/// A waiting agent: a question answered through the console (Answer tunes it to the agent), a permission request with
/// Allow buttons, or a problem with a link to the conversation.
private struct AttentionCard: View {
    @Environment(AppStore.self) private var store
    var agent: AgentConfig
    var open: () -> Void

    var body: some View {
        let rt = store.runtime(for: agent.id)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(agent.name).font(.headline).fontDesign(.rounded)
                        AccountPill(accountID: agent.accountID)
                    }
                    Text(headline(rt)).font(.caption).foregroundStyle(rt.status.color)
                }
                Spacer()
                Button("Open", action: open).buttonStyle(.phosphorLink)
            }

            if !rt.pendingDenials.isEmpty {
                ForEach(rt.pendingDenials) { denial in
                    HStack {
                        Text(denial.summary).font(.callout).lineLimit(2).help(denial.rule)
                        Spacer()
                        Button("Allow Once") { rt.allow(denial, always: false) }
                        Button("Always Allow") { rt.allow(denial, always: true) }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                    }
                }
            } else if rt.status == .needsYou {
                if !rt.lastAgentMessage.isEmpty {
                    // Formatted like the cards: headings, links and lists without their Markdown marks.
                    MarkdownInline.text(TailLine.compact(rt.lastAgentMessage))
                        .font(.callout)
                        .lineLimit(5)
                }
                // Answered in the console below, like any agent selected on the board.
                HStack {
                    if selected {
                        Label("Type your answer in the console below", systemImage: "arrow.down")
                            .font(.caption).foregroundStyle(Phosphor.lit)
                    }
                    Spacer()
                    Button(selected ? "Cancel" : "Answer") {
                        if selected { store.clearSelection() } else { store.selectedAgentID = agent.id }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(selected ? .secondary : Phosphor.accent)
                }
            } else if rt.status == .interrupted {
                HStack {
                    Text("\(agent.name) was in the middle of a task when Round Table closed.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Resume") { rt.resume() }
                        .buttonStyle(.borderedProminent)
                        .tint(agent.color)
                }
            } else if rt.status == .rateLimited {
                HStack {
                    Text("This subscription is out of usage for now.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Continue on Another Subscription…") { store.movingAgentID = agent.id }
                }
            } else if !rt.statusNote.isEmpty {
                Text(rt.statusNote).font(.callout).foregroundStyle(.secondary).lineLimit(3)
            }
        }
        .padding(16)
        // Neutral on purpose: the colored status label under the name already carries the status.
        .background(Color.secondary.opacity(0.07), in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16)
            .strokeBorder(selected ? Phosphor.lit : Color.secondary.opacity(0.15), lineWidth: selected ? 1.5 : 1))
        .shadow(color: selected ? Phosphor.lit.opacity(0.35) : .clear, radius: 5)
        .animation(.smooth(duration: 0.18), value: selected)
    }

    private var selected: Bool { store.selectedAgentID == agent.id }

    private func headline(_ rt: AgentRuntime) -> String {
        if !rt.pendingDenials.isEmpty { return "Needs permission" }
        switch rt.status {
        case .needsYou: return "Has a question"
        case .rateLimited: return "Hit the usage limit"
        case .error: return "Ran into a problem"
        case .interrupted: return "Interrupted"
        default: return rt.status.label
        }
    }

}

private struct ActivityRow: View {
    var event: ActivityEvent
    var agent: AgentConfig
    var open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: symbol)
                    .font(.callout)
                    .foregroundStyle(color)
                    .frame(width: 18)
                Text("\(Text(agent.name).fontWeight(.semibold).foregroundStyle(agent.color)) \(sentence)")
                    .lineLimit(2)
                Spacer(minLength: 12)
                Text(event.date, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(hovering ? Color.secondary.opacity(0.08) : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private var sentence: AttributedString {
        let text = event.text
        switch event.kind {
        case .sent: return AttributedString("was asked: \(text)")
        case .edited:
            var file = AttributedString(text)
            file.font = .body.monospaced()
            return AttributedString("edited ") + file
        case .finished: return AttributedString(text.isEmpty ? "finished" : "finished: \(text)")
        case .question: return AttributedString("asked: \(text)")
        case .blocked: return AttributedString("needs permission: \(text)")
        case .failed: return AttributedString("ran into a problem: \(text)")
        case .limit: return AttributedString("hit the usage limit")
        case .moved: return AttributedString("moved to another subscription: \(text)")
        }
    }

    private var symbol: String {
        switch event.kind {
        case .sent: "arrow.up.right"
        case .edited: "pencil"
        case .finished: "checkmark.circle.fill"
        case .question: "questionmark.bubble.fill"
        case .blocked: "hand.raised.fill"
        case .failed: "xmark.octagon.fill"
        case .limit: "gauge.with.dots.needle.100percent"
        case .moved: "arrow.right.arrow.left"
        }
    }

    private var color: Color {
        switch event.kind {
        case .sent, .edited: .secondary
        case .finished: Phosphor.accent
        case .question, .blocked: .orange
        case .failed: .red
        case .limit: .red
        case .moved: .secondary
        }
    }
}
