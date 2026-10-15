import SwiftUI

struct AgentDetailView: View {
    @Environment(AppStore.self) private var store
    let agentID: UUID
    /// Set when shown expanded from the workspace grid: adds a back button (and Esc) to return.
    var onBack: (() -> Void)?
    @State private var showFiles = false

    init(agentID: UUID, onBack: (() -> Void)? = nil) {
        self.agentID = agentID
        self.onBack = onBack
    }

    var body: some View {
        if let agent = store.agent(agentID) {
            let rt = store.runtime(for: agentID)
            transcript(agent, rt)
                .safeAreaBar(edge: .bottom) {
                    // Questions and permission requests above; the same console as the board, aimed at this agent.
                    VStack(spacing: 0) {
                        FloatingBar(agentID: agentID, cardsOnly: true)
                        DispatchConsole(agentID: agentID)
                    }
                }
                .scrollEdgeEffectStyle(.soft, for: .all)
                .onAppear { rt.loadHistoryIfNeeded() }
                .navigationTitle("")
                .toolbar {
                    // Laid out like a card's header: name and plan, then where it works and its limits.
                    ToolbarItem(placement: .navigation) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(agent.name).font(.headline).fontDesign(.rounded).lineLimit(1).fixedSize()
                                AccountPill(accountID: agent.accountID, maxEmailWidth: 120)
                            }
                            HStack(spacing: 8) {
                                if let project = store.project(agent.projectID) {
                                    Label(project.name, systemImage: "folder").labelStyle(.titleAndIcon)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                LCDUsage(accountID: agent.accountID)
                            }
                        }
                        .padding(.leading, 6)
                        .help("\(agent.preset.displayName) permissions\(agent.isolated ? ", isolated worktree" : "")")
                    }
                    .sharedBackgroundVisibility(.hidden)

                    // Status the way the card shows it: words only when there's something to read, then timer and LED.
                    ToolbarItem(placement: .primaryAction) {
                        HStack(spacing: 8) {
                            let hasWords = rt.status != .working && rt.status != .idle
                            if hasWords {
                                Text(rt.statusNote.nonEmpty ?? rt.status.label)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(rt.status.color)
                                    .lineLimit(1)
                            }
                            AgentReadout(context: rt.context, since: rt.turnStartedAt, working: rt.status == .working,
                                         showsTimer: !hasWords)
                            StatusLED(status: rt.status)
                        }
                        .padding(.horizontal, 4)
                        .help(rt.status == .working ? (rt.currentStep.nonEmpty ?? "Working") : rt.status.label)
                    }
                    .sharedBackgroundVisibility(.hidden)

                    if !rt.changedFiles.isEmpty {
                        ToolbarItem(placement: .primaryAction) {
                            Button { showFiles.toggle() } label: {
                                Label("\(rt.changedFiles.count) changed", systemImage: "doc.badge.ellipsis")
                                    .labelStyle(.titleAndIcon)
                            }
                            .popover(isPresented: $showFiles, arrowEdge: .bottom) { changedFiles(rt) }
                        }
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button("Edit", systemImage: "slider.horizontal.3") { store.editingAgentID = agentID }
                            .help("Edit \(agent.name)")
                        Button("Open in Terminal", systemImage: "terminal") { rt.openInTerminal() }
                            .help("Stop here and continue this same thread in the real CLI")
                        if let onBack {
                            Button(action: onBack) { Label("Agent Board", systemImage: "rectangle.grid.2x2") }
                                .keyboardShortcut(.cancelAction)
                                .help("Back to the Agent Board (Esc)")
                        }
                    }
                }
        }
    }

    private func transcript(_ agent: AgentConfig, _ rt: AgentRuntime) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if rt.transcript.isEmpty {
                        emptyState(agent, rt.status)
                    }
                    // Only the conversation and what needs the Chief; tool steps live in the CLI ("Open in Terminal").
                    ForEach(rt.transcript.filter(\.isConversation)) { item in
                        TranscriptRow(item: item, tint: agent.color).id(item.id)
                    }
                    if rt.status == .working {
                        WorkingLine(step: rt.currentStep, since: rt.turnStartedAt, tint: agent.color)
                            .id("working")
                    }
                }
                .frame(maxWidth: 760)
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: rt.transcript.count) { scrollToEnd(proxy, rt) }
            .onChange(of: rt.status) { scrollToEnd(proxy, rt) }
        }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy, _ rt: AgentRuntime) {
        withAnimation {
            if rt.status == .working { proxy.scrollTo("working", anchor: .bottom) }
            else if let last = rt.transcript.last(where: \.isConversation) { proxy.scrollTo(last.id, anchor: .bottom) }
        }
    }

    private func emptyState(_ agent: AgentConfig, _ status: AgentStatus) -> some View {
        VStack(spacing: 12) {
            Text(agent.name).font(.title.weight(.semibold)).fontDesign(.rounded)
            AccountPill(accountID: agent.accountID)
            if !agent.role.isEmpty {
                Text(agent.role).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Text(agent.sessionID == nil ? "New thread. Send a message to start."
                                        : "Continuing an existing thread. Earlier history stays in the CLI.")
                .font(.callout)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    private func changedFiles(_ rt: AgentRuntime) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Changed files").font(.headline).padding(.bottom, 4)
            ForEach(rt.changedFiles, id: \.self) { path in
                Text(path).font(.caption.monospaced()).textSelection(.enabled)
            }
        }
        .padding()
        .frame(minWidth: 320, alignment: .leading)
    }
}

struct TranscriptRow: View {
    var item: TranscriptItem
    var tint: Color = .accentColor

    var body: some View {
        switch item.kind {
        case .user:
            HStack {
                Spacer(minLength: 80)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(item.text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(tint.opacity(0.16), in: .rect(cornerRadius: 16))
                    if !item.detail.isEmpty {
                        Text(item.detail).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        case .assistant:
            MarkdownView(text: item.text)
        case .thinking:
            DisclosureGroup {
                markdown(item.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Label("Thinking", systemImage: "sparkles").font(.caption).foregroundStyle(.secondary)
            }
        case .tool:
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    if !item.detail.isEmpty { code(item.detail) }
                    if !item.output.isEmpty { code(item.output).foregroundStyle(item.failed ? .red : .secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Label(item.text, systemImage: item.failed ? "exclamationmark.triangle" : "chevron.left.forwardslash.chevron.right")
                    .font(.caption)
                    .foregroundStyle(item.failed ? .red : .secondary)
                    .lineLimit(1)
            }
        case .image:
            ImageThumbnail(path: item.text, caption: item.detail)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .notice:
            Text(item.text).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        case .error:
            Label(item.text, systemImage: "xmark.octagon")
                .font(.callout)
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }
    }

    private func markdown(_ text: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attributed = try? AttributedString(markdown: text, options: options) { return Text(attributed) }
        return Text(text)
    }

    private func code(_ text: String) -> some View {
        Text(text)
            .font(.caption.monospaced())
            .textSelection(.enabled)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    }
}

/// While an agent works: one live line that replaces itself, so a long run never looks frozen.
struct WorkingLine: View {
    var step: String
    var since: Date?
    var tint: Color

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).tint(tint)
            Text(step.nonEmpty ?? "Working").lineLimit(1)
            ElapsedText(since: since)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.smooth, value: step)
    }
}
