import SwiftUI

struct AgentDetailView: View {
    @Environment(AppStore.self) private var store
    let agentID: UUID
    /// Set when shown expanded from the workspace grid: adds a back button (and Esc) to return.
    var onBack: (() -> Void)?
    @State private var showFiles = false
    /// The conversation's top is in view.
    @State private var atTop = false
    /// How much the Chief has kept scrolling up while already at the top, in points.
    @State private var pull: CGFloat = 0
    /// Pulled far enough: stopping (letting go of the trackpad, pausing the wheel) loads earlier messages.
    @State private var armed = false
    @State private var scrollMonitor: Any?
    /// Just arrived at the top: the rest of that scroll (wheel momentum) doesn't count until a short pause.
    @State private var pullBlocked = true
    @State private var pullGeneration = 0

    /// How much to keep scrolling up past the top to load earlier messages.
    private static let pullDistance: CGFloat = 220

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
                .radioTopBar(agent.name, status: rt.status) { EmptyView() }
                .toolbar {
                    // One group on the right, in a fixed order: status words, the gauges (limits, this thread's
                    // context, the turn's time; plan and project are on the sidebar row), then the keys at the edge.
                    ToolbarItem(placement: .primaryAction) {
                        HStack(spacing: 8) {
                            // Not for failures (the speaker's red light): the conversation says what went wrong.
                            if ![.working, .idle, .error, .rateLimited].contains(rt.status) {
                                Text(rt.statusNote.nonEmpty ?? rt.status.label)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(rt.status.color)
                                    .lineLimit(1)
                                    .help(rt.status.label)
                            }
                            // Only this thread's context: the subscription's limits are on its sidebar row.
                            AgentGauges(accountID: agent.accountID, context: rt.context,
                                        since: rt.turnStartedAt, working: rt.status == .working, plate: true, limits: false)
                                .help("\(agent.preset.displayName) permissions\(agent.isolated ? ", isolated worktree" : "")")
                            if !rt.changedFiles.isEmpty {
                                Button { showFiles.toggle() } label: {
                                    Label("\(rt.changedFiles.count)", systemImage: "doc.badge.ellipsis")
                                        .labelStyle(KeyLabelStyle())
                                }
                                .buttonStyle(KeyButtonStyle())
                                .help("\(rt.changedFiles.count) changed file\(rt.changedFiles.count == 1 ? "" : "s")")
                                .popover(isPresented: $showFiles, arrowEdge: .bottom) { changedFiles(rt) }
                            }
                            keys(agent, rt)
                        }
                        .topBarTrailingEdge()
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
        }
    }

    private func keys(_ agent: AgentConfig, _ rt: AgentRuntime) -> some View {
                        HStack(spacing: 6) {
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
                        .labelStyle(.iconOnly)
                        .buttonStyle(KeyButtonStyle())
    }

    private func transcript(_ agent: AgentConfig, _ rt: AgentRuntime) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    // Earlier parts of the thread: pull past the top (like pull-to-refresh) and let go, or click.
                    if rt.hasOlderHistory {
                        PullToLoad(progress: min(1, pull / Self.pullDistance), armed: armed,
                                   loading: rt.loadingOlderHistory) { loadOlder(rt, proxy) }
                            .frame(maxWidth: .infinity)
                            .id("older")
                    }
                    if rt.transcript.isEmpty && !rt.hasOlderHistory {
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
            // Follows new messages at the end; earlier history added above doesn't move the view.
            .onChange(of: rt.transcript.last?.id) { scrollToEnd(proxy, rt) }
            // Reaching the top after having been away from it loads more (wheel, trackpad or scroll bar).
            // Opening at the latest message doesn't count: the view starts away from the top.
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top <= 2 } action: { _, top in
                atTop = top
                pull = 0
                armed = false
                pullBlocked = true
            }
            // Scrolling up while already at the top fills the pull; stopping with it full loads. Read from the
            // scroll events themselves, so it works the same with a mouse wheel (which doesn't stretch past
            // the top on a Mac) and a trackpad.
            .onAppear { startPullMonitor(rt, proxy) }
            .onDisappear { if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }; scrollMonitor = nil }
            .onChange(of: rt.status) { scrollToEnd(proxy, rt) }
        }
    }

    private func startPullMonitor(_ rt: AgentRuntime, _ proxy: ScrollViewProxy) {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            MainActor.assumeIsolated {
                guard atTop, rt.hasOlderHistory, !rt.loadingOlderHistory, event.window?.isKeyWindow == true else { return }
                // Positive: toward the top. A wheel's line steps are scaled to points.
                let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
                guard delta != 0 else { return }
                // Stopped scrolling: a short pause with no more events (or the trackpad released).
                pullGeneration += 1
                let generation = pullGeneration
                if pullBlocked {
                    // Swallow the scroll that reached the top; a new one after a pause starts the pull.
                    Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        if generation == pullGeneration { pullBlocked = false }
                    }
                    return
                }
                if delta < 0 { pull = 0; armed = false; return }
                pull += delta
                if pull >= Self.pullDistance { armed = true }
                let released = event.phase == .ended || event.momentumPhase == .ended
                Task {
                    if !released { try? await Task.sleep(for: .milliseconds(350)) }
                    guard generation == pullGeneration || released else { return }
                    if armed { loadOlder(rt, proxy) }
                    pull = 0
                    armed = false
                }
            }
            return event
        }
    }

    /// Adds the next earlier batch above, keeping the message that was at the top in place.
    private func loadOlder(_ rt: AgentRuntime, _ proxy: ScrollViewProxy) {
        guard rt.hasOlderHistory, !rt.loadingOlderHistory else { return }
        let anchor = rt.transcript.first(where: \.isConversation)?.id
        Task {
            await rt.loadOlderHistory()
            if let anchor { proxy.scrollTo(anchor, anchor: .top) }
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
    var tint: Color = Phosphor.accent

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
                        .background(Phosphor.lit.opacity(0.16), in: .rect(cornerRadius: 16))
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

/// The top of a conversation with earlier history: an arrow in a ring that fills as the conversation is
/// pulled past its top, turning green when letting go will load. Clicking it loads too.
private struct PullToLoad: View {
    var progress: CGFloat
    var armed: Bool
    var loading: Bool
    var load: () -> Void

    var body: some View {
        Button(action: load) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 2)
                    Circle().trim(from: 0, to: loading ? 0.25 : progress)
                        .stroke(armed ? Phosphor.lit : Color.secondary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    if loading {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.up").font(.system(size: 9, weight: .bold))
                            .foregroundStyle(armed ? Phosphor.lit : Color.secondary)
                            .rotationEffect(.degrees(armed ? 180 : 0))
                    }
                }
                .frame(width: 18, height: 18)
                Text(loading ? "Loading earlier messages…"
                     : armed ? "Release to load earlier messages" : "Keep scrolling up to load earlier messages")
                    .font(.caption)
                    .foregroundStyle(armed ? Phosphor.lit : .secondary)
            }
            .padding(.vertical, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(loading)
        .help("Pull past the top, or click, to load earlier messages")
        .animation(.smooth(duration: 0.15), value: armed)
    }
}
