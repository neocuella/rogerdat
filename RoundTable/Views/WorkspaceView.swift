import SwiftUI

/// The main paradigm: every open agent gets a live, terminal-style card, so several subscriptions
/// can be watched at once. The grid divides the space by how many cards are open (1, 2, 3, 2x2,
/// 3x2, 3x3), never below a readable size; extra cards go to further pages.
struct WorkspaceView: View {
    @Environment(AppStore.self) private var store
    @Binding var showNewAgent: Bool
    @State private var page = 0
    @State private var projectFilter: UUID?

    private static let maxPerPage = 9
    private static let minCardSize = CGSize(width: 320, height: 190)

    var body: some View {
        Group {
            if let id = store.expandedAgentID, store.agent(id) != nil {
                AgentDetailView(agentID: id) { store.expandedAgentID = nil }
                    .id(id)
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            } else {
                grid
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.3), value: store.expandedAgentID)
        .onChange(of: store.expandedAgentID) { store.visibleAgentID = store.expandedAgentID }
    }

    private var openAgents: [AgentConfig] {
        store.agents.filter { $0.isOnWorkspace && (projectFilter == nil || $0.projectID == projectFilter) }
    }

    private var closedAgents: [AgentConfig] {
        store.agents.filter { !$0.isOnWorkspace && (projectFilter == nil || $0.projectID == projectFilter) }
    }

    // MARK: Grid

    private var grid: some View {
        GeometryReader { geo in
            let spacing: CGFloat = 12
            let area = CGSize(width: geo.size.width - 32, height: geo.size.height - 24)
            let maxCols = max(1, Int((area.width + spacing) / (Self.minCardSize.width + spacing)))
            let maxRows = max(1, Int((area.height + spacing) / (Self.minCardSize.height + spacing)))
            let capacity = min(Self.maxPerPage, maxCols * maxRows)
            let agents = openAgents
            let pages = max(1, Int(ceil(Double(agents.count) / Double(capacity))))
            let current = min(page, pages - 1)
            let slice = Array(agents.dropFirst(current * capacity).prefix(capacity))
            let cols = min(maxCols, Self.columns(for: slice.count))
            let rows = slice.isEmpty ? 0 : Int(ceil(Double(slice.count) / Double(cols)))

            VStack(spacing: spacing) {
                if slice.isEmpty {
                    emptyState
                } else {
                    ForEach(0..<rows, id: \.self) { row in
                        HStack(spacing: spacing) {
                            ForEach(slice.dropFirst(row * cols).prefix(cols)) { agent in
                                AgentCard(agent: agent)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                            // Keep the last row's cards the same width as the others.
                            let missing = cols - slice.dropFirst(row * cols).prefix(cols).count
                            ForEach(0..<missing, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 12)
            .animation(.smooth(duration: 0.3), value: slice.map(\.id))
            .toolbar { toolbar(pages: pages, current: current) }
            .onChange(of: pages) { if page >= pages { page = pages - 1 } }
        }
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: 0) {
                if !closedAgents.isEmpty {
                    Bench(agents: closedAgents)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                FloatingBar(agentID: nil)
            }
            .animation(.smooth(duration: 0.3), value: closedAgents.map(\.id))
        }
        .navigationTitle("Agent Board")
        .navigationSubtitle(subtitle)
    }

    /// Columns for n cards: 1, 2, 3, 2x2, 3x2, 3x3.
    static func columns(for count: Int) -> Int {
        switch count {
        case 0, 1: 1
        case 2: 2
        case 3: 3
        case 4: 2
        default: 3
        }
    }

    private var subtitle: String {
        let statuses = openAgents.map { store.runtime(for: $0.id).status }
        let working = statuses.filter { $0 == .working }.count
        let waiting = statuses.filter(\.needsAttention).count
        var parts = ["\(openAgents.count) open"]
        if working > 0 { parts.append("\(working) working") }
        if waiting > 0 { parts.append("\(waiting) need\(waiting == 1 ? "s" : "") you") }
        return parts.joined(separator: " · ")
    }

    @ToolbarContentBuilder
    private func toolbar(pages: Int, current: Int) -> some ToolbarContent {
        ToolbarItem {
            Picker("Project", selection: $projectFilter) {
                Text("All Projects").tag(UUID?.none)
                ForEach(store.projects) { Text($0.name).tag(Optional($0.id)) }
            }
            .pickerStyle(.menu)
            .onChange(of: projectFilter) { page = 0 }
        }
        if pages > 1 {
            ToolbarSpacer(.fixed)
            ToolbarItem {
                HStack(spacing: 4) {
                    Button { page = max(0, current - 1) } label: { Image(systemName: "chevron.left") }
                        .disabled(current == 0)
                    Text("\(current + 1) / \(pages)").monospacedDigit().font(.callout)
                    Button { page = min(pages - 1, current + 1) } label: { Image(systemName: "chevron.right") }
                        .disabled(current >= pages - 1)
                }
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No cards open", systemImage: "rectangle.grid.2x2")
        } description: {
            Text(closedAgents.isEmpty ? "Create an agent to see it work here."
                                      : "Pick an agent below, or give one a task:  Rick: check the API tests")
        } actions: {
            if closedAgents.isEmpty { Button("New Agent") { showNewAgent = true } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: Card

/// A live, terminal-style view of one agent: header, a scrolling tail of what it is doing,
/// and a one-line input. Solid (not glass): it is content.
struct AgentCard: View {
    @Environment(AppStore.self) private var store
    var agent: AgentConfig
    @State private var draft = ""
    @State private var hovering = false

    private static let tailLength = 60

    var body: some View {
        let rt = store.runtime(for: agent.id)
        VStack(spacing: 0) {
            header(rt)
            ContextBar(context: rt.context, tint: agent.color)
            tail(rt)
            let images = rt.recentImages
            if !images.isEmpty {
                ImageStrip(paths: images).padding(.horizontal, 12).padding(.bottom, 6)
            }
            footer(rt)
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.55), in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .strokeBorder(hovering ? agent.color.opacity(0.5) : Color.secondary.opacity(0.18)))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .onAppear { rt.loadHistoryIfNeeded() }
        .contextMenu { menuItems(rt) }
    }

    // MARK: Header

    private func header(_ rt: AgentRuntime) -> some View {
        HStack(spacing: 8) {
            AgentAvatar(agent: agent, status: rt.status, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(agent.name).font(.headline).fontDesign(.rounded)
                HStack(spacing: 6) {
                    Text(store.account(agent.accountID).map { "\($0.provider.displayName) · \($0.label)" } ?? "")
                        .font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                    UsageMeter(accountID: agent.accountID)
                }
            }
            Spacer(minLength: 6)
            Text(statusText(rt))
                .font(.caption.weight(.medium))
                .foregroundStyle(rt.status == .working ? agent.color : (rt.status == .idle ? .secondary : rt.status.color))
                .lineLimit(1)
            if rt.status == .working {
                ElapsedText(since: rt.turnStartedAt).font(.caption).foregroundStyle(.secondary)
            }
            Menu { menuItems(rt) } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(.rect)
        .onTapGesture(count: 2) { store.expandedAgentID = agent.id }
    }

    private func statusText(_ rt: AgentRuntime) -> String {
        switch rt.status {
        case .working: "Working"
        case .idle: "Idle"
        default: rt.statusNote.nonEmpty ?? rt.status.label
        }
    }

    @ViewBuilder
    private func menuItems(_ rt: AgentRuntime) -> some View {
        Button("Expand", systemImage: "arrow.up.left.and.arrow.down.right") { store.expandedAgentID = agent.id }
        Button("Edit…", systemImage: "slider.horizontal.3") { store.editingAgentID = agent.id }
        Button("Continue on Another Subscription…", systemImage: "arrow.right.arrow.left") {
            store.movingAgentID = agent.id
        }
        .disabled(store.accounts.count < 2)
        Button("Open in Terminal", systemImage: "terminal") { rt.openInTerminal() }
        if rt.status == .working {
            Button("Stop", systemImage: "stop.fill") { rt.stop() }
        }
        Divider()
        Button("Close Card", systemImage: "xmark") { store.setOnWorkspace(agent.id, false) }
    }

    // MARK: Tail

    private func tail(_ rt: AgentRuntime) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    let items = rt.transcript.filter(\.isConversation).suffix(Self.tailLength)
                    if items.isEmpty {
                        Text(agent.role.nonEmpty.map { "Focus: \($0)" } ?? "Ready. Send a message below.")
                            .foregroundStyle(.tertiary)
                    }
                    ForEach(items) { item in
                        TailLine(item: item, tint: agent.color).id(item.id)
                    }
                    if rt.status == .working {
                        Text("› \(rt.currentStep)")
                            .foregroundStyle(agent.color)
                            .lineLimit(1)
                            .id("step")
                    }
                }
                .font(.system(size: 11.5, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .scrollIndicators(.never)
            .onChange(of: rt.transcript.count) { scrollToEnd(proxy, rt) }
            .onChange(of: rt.currentStep) { scrollToEnd(proxy, rt) }
            .onAppear { scrollToEnd(proxy, rt) }
        }
        .contentShape(.rect)
        .onTapGesture(count: 2) { store.expandedAgentID = agent.id }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy, _ rt: AgentRuntime) {
        if rt.status == .working { proxy.scrollTo("step", anchor: .bottom) }
        else if let last = rt.transcript.last { proxy.scrollTo(last.id, anchor: .bottom) }
    }

    // MARK: Footer

    @ViewBuilder
    private func footer(_ rt: AgentRuntime) -> some View {
        if let denial = rt.pendingDenials.first {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                Text(denial.summary).font(.caption).lineLimit(1)
                Spacer()
                Button("Allow Once") { rt.allow(denial, always: false) }.controlSize(.small)
                Button("Always") { rt.allow(denial, always: true) }.controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        } else if rt.status == .rateLimited, store.accounts.count > 1 {
            HStack {
                Text("Out of usage on this subscription").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Continue Elsewhere…") { store.movingAgentID = agent.id }.controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        } else if rt.status == .interrupted {
            HStack {
                Text("Interrupted when Round Table closed").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Resume") { rt.resume() }.controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        HStack(spacing: 6) {
            Text("›").font(.system(size: 13, weight: .semibold, design: .monospaced)).foregroundStyle(agent.color)
            TextField(rt.status == .needsYou ? "Answer \(agent.name)…" : "Message \(agent.name)…", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .onSubmit {
                    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    rt.send(text)
                    draft = ""
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.06))
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 14, bottomTrailingRadius: 14))
    }
}

/// One compact line in a card's tail.
private struct TailLine: View {
    var item: TranscriptItem
    var tint: Color

    /// Block Markdown flattened for a card: no heading marks, bullets as "•", table rows as plain text.
    static func compact(_ text: String) -> String {
        text.components(separatedBy: "\n").compactMap { line -> String? in
            var l = line.trimmingCharacters(in: .whitespaces)
            if l.firstMatch(of: /^\|?\s*:?-{3,}/) != nil || l.hasPrefix("```") { return nil }
            l = l.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
            l = l.replacingOccurrences(of: #"^[-*+]\s+"#, with: "• ", options: .regularExpression)
            if l.hasPrefix("|") { l = l.trimmingCharacters(in: CharacterSet(charactersIn: "| ")).replacingOccurrences(of: " | ", with: " · ") }
            return l
        }.joined(separator: "\n").replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
    }

    var body: some View {
        switch item.kind {
        case .user:
            Text("› \(item.text)").foregroundStyle(tint).lineLimit(3)
        case .assistant:
            // Inline styling only: cards stay compact; the full layout is in the expanded view.
            MarkdownInline.text(Self.compact(item.text)).foregroundStyle(.primary).lineLimit(8).textSelection(.enabled)
        case .tool:
            Text("· \(item.text)").foregroundStyle(item.failed ? .red : .secondary).lineLimit(1)
        case .thinking:
            EmptyView()
        case .notice:
            Text("— \(item.text) —").foregroundStyle(.tertiary).lineLimit(1)
        case .image:
            Text("▣ image").foregroundStyle(.secondary)
        case .error:
            Text("✕ \(item.text)").foregroundStyle(.red).lineLimit(3)
        }
    }
}

// MARK: Bench

/// A small strip of the agents that aren't on the grid, so you always know who is available.
/// Click a pill to open that agent's card. Rings still show live status.
private struct Bench: View {
    @Environment(AppStore.self) private var store
    var agents: [AgentConfig]

    var body: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(agents) { agent in
                        let rt = store.runtime(for: agent.id)
                        Button { store.setOnWorkspace(agent.id, true) } label: {
                            HStack(spacing: 6) {
                                AgentAvatar(agent: agent, status: rt.status, size: 18, showsProvider: false)
                                Text(agent.name).font(.callout.weight(.medium)).fontDesign(.rounded)
                                if let provider = store.account(agent.accountID)?.provider {
                                    Image(systemName: provider.symbol)
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.secondary)
                                }
                                if rt.status.needsAttention || rt.status == .working {
                                    Circle()
                                        .fill(rt.status == .working ? agent.color : rt.status.color)
                                        .frame(width: 5, height: 5)
                                }
                            }
                            .padding(.leading, 4)
                            .padding(.trailing, 10)
                            .padding(.vertical, 4)
                            .glassEffect(.regular.interactive(), in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .help(help(agent, rt))
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 2)
            }
        }
        .scrollIndicators(.never)
        .frame(maxWidth: 680)
        .padding(.horizontal, 20)
        .padding(.top, 4)
    }

    private func help(_ agent: AgentConfig, _ rt: AgentRuntime) -> String {
        var parts: [String] = []
        if !agent.role.isEmpty { parts.append(agent.role) }
        if let account = store.account(agent.accountID) { parts.append("\(account.provider.displayName) · \(account.label)") }
        if rt.status != .idle { parts.append(rt.statusNote.nonEmpty ?? rt.status.label) }
        parts.append("Click to open")
        return parts.joined(separator: "\n")
    }
}
