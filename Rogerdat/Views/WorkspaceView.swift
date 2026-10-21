import SwiftUI

/// The main paradigm: every open agent gets a live, terminal-style card, so several subscriptions
/// can be watched at once. The board is a fixed rack of six slots (3x2; 2x2 in a small window): a card
/// keeps its slot while open, empty slots wait as bays, and more cards go to further pages.
struct WorkspaceView: View {
    @Environment(AppStore.self) private var store
    @Binding var showNewAgent: Bool
    @State private var page = 0

    private static let minCardSize = CGSize(width: 320, height: 190)

    var body: some View {
        Group {
            if let id = store.expandedAgentID, store.agent(id) != nil {
                AgentDetailView(agentID: id) { store.expandedAgentID = nil }
                    .id(id)
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            } else {
                // In a scroll view (that never scrolls) like every other screen, so the top bar treats it the
                // same: blended into the board, its background showing only on hover. (Without one, macOS
                // draws the bar's background all the time, a band with a line under it.)
                GeometryReader { geo in
                    ScrollView {
                        grid.frame(width: geo.size.width, height: geo.size.height)
                    }
                    .scrollDisabled(true)
                    .scrollIndicators(.never)
                }
                // In full screen the cards take the whole screen: the top bar hides, sliding in (with the menu
                // bar) when the pointer reaches the top edge.
                .windowToolbarFullScreenVisibility(.onHover)
                .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.3), value: store.expandedAgentID)
    }

    private var openAgents: [AgentConfig] {
        store.agents.filter(\.isOnWorkspace)
    }

    private var closedAgents: [AgentConfig] {
        store.agents.filter { !$0.isOnWorkspace }
    }

    // MARK: Grid

    private var grid: some View {
        GeometryReader { geo in
            let spacing: CGFloat = 12
            let area = CGSize(width: geo.size.width - 32, height: geo.size.height - 24)
            let fitsCols = max(1, Int((area.width + spacing) / (Self.minCardSize.width + spacing)))
            let fitsRows = max(1, Int((area.height + spacing) / (Self.minCardSize.height + spacing)))
            // Six slots, 3x2; a small window keeps what fits (2x2, 2x1, …).
            let cols = min(3, fitsCols), rows = min(2, fitsRows)
            let perPage = cols * rows
            let open = openAgents
            let lastSlot = open.compactMap(\.boardSlot).max() ?? 0
            let pages = max(1, lastSlot / perPage + 1)
            let current = min(page, pages - 1)
            let _ = { store.boardLayout = (cols, perPage, current) }()

            VStack(spacing: spacing) {
                ForEach(0..<rows, id: \.self) { row in
                    HStack(spacing: spacing) {
                        ForEach(0..<cols, id: \.self) { col in
                            let slot = current * perPage + row * cols + col
                            Group {
                                if let agent = open.first(where: { $0.boardSlot == slot }) {
                                    AgentCard(agent: agent)
                                        .transition(.scale(scale: 0.97).combined(with: .opacity))
                                } else {
                                    EmptyBay(slot: slot, available: closedAgents, newAgent: {
                                        store.newAgentSlot = slot
                                        showNewAgent = true
                                    })
                                        .transition(.opacity)
                                }
                            }
                            // Every slot the same size, whatever its content asks for.
                            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 12)
            // Clicking the board around the cards tunes the console back to Dispatch.
            .background { Color.clear.contentShape(.rect).onTapGesture { store.clearSelection() } }
            .background { slotShortcuts(page: current, perPage: perPage, open: open) }
            .animation(.smooth(duration: 0.3), value: open.map(\.boardSlot))
            .toolbar { toolbar(pages: pages, current: current) }
            .onChange(of: pages) { if page >= pages { page = pages - 1 } }
        }
        // The radio's speaker at the top, its console at the bottom.
        .radioTopBar("Agent Board", hidesInFullScreen: true)
        // The board's bottom is the radio: type to Dispatch on its LCD, or hold the talk button.
        .safeAreaBar(edge: .bottom) { DispatchConsole() }
    }

    /// ⌘1–⌘6 tune the console to the card in that slot of the page; Esc back to Dispatch.
    private func slotShortcuts(page: Int, perPage: Int, open: [AgentConfig]) -> some View {
        ZStack {
            ForEach(0..<perPage, id: \.self) { i in
                Button("") { store.selectSlot(page * perPage + i) }
                .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
            Button("") { store.clearSelection() }
                .keyboardShortcut(.cancelAction)
                .disabled(store.selectedSlot == nil)
        }
        .opacity(0)
        .allowsHitTesting(false)
    }

    @ToolbarContentBuilder
    private func toolbar(pages: Int, current: Int) -> some ToolbarContent {
        if pages > 1 {
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 6) {
                    Button { page = max(0, current - 1) } label: { Image(systemName: "chevron.left") }
                        .disabled(current == 0)
                    Text("\(current + 1)/\(pages)").font(.lcd(12)).foregroundStyle(Color(white: 0.6))
                    Button { page = min(pages - 1, current + 1) } label: { Image(systemName: "chevron.right") }
                        .disabled(current >= pages - 1)
                }
                .buttonStyle(KeyButtonStyle())
                .topBarTrailingEdge()
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }
}

// MARK: Card

/// A live, terminal-style view of one agent: header, a scrolling tail of what it is doing,
/// and a one-line input. Solid (not glass): it is content.
struct AgentCard: View {
    @Environment(AppStore.self) private var store
    @Environment(VoiceController.self) private var voice
    var agent: AgentConfig
    @State private var hovering = false
    @State private var headerWidth: CGFloat = 0
    private static let tailLength = 60
    /// Height of the fade at the top and bottom of a card's messages.
    private static let fade: CGFloat = 16

    var body: some View {
        let rt = store.runtime(for: agent.id)
        VStack(spacing: 0) {
            header(rt)
            Divider().opacity(0.5)
            tail(rt)
            footer(rt)
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.55), in: .rect(cornerRadius: 14))
        // Phosphor green, the board's one accent: faint on hover, a lit ring when the console is tuned to
        // this card or Dispatch is talking about it.
        .overlay {
            let ring = selected || voice.names(agent.id)
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(ring ? Phosphor.lit : (hovering ? Phosphor.lit.opacity(0.35) : Color.secondary.opacity(0.18)),
                              lineWidth: ring ? 1.5 : 1)
                .shadow(color: ring ? Phosphor.lit.opacity(0.45) : .clear, radius: 5)
        }
        .animation(.smooth(duration: 0.18), value: selected)
        .animation(.smooth(duration: 0.15), value: hovering)
        .onHover { hovering = $0 }
        // Click to tune the console to this agent; again to go back to Dispatch. Double-click expands.
        .contentShape(.rect)
        .simultaneousGesture(TapGesture().onEnded {
            if selected { store.clearSelection() } else if let slot = agent.boardSlot { store.selectSlot(slot) }
        })
        .onAppear { rt.loadHistoryIfNeeded() }
        .contextMenu { menuItems(rt) }
    }

    // MARK: Header

    private func header(_ rt: AgentRuntime) -> some View {
        HStack(spacing: 8) {
            // One row: who, on which plan, how much room it has left, and any words for the Chief.
            // Narrower cards drop the plan pill first, then move the gauges under the name.
            // Context only: the subscription's 5-hour and weekly limits are on its sidebar row.
            let gauges = AgentGauges(accountID: agent.accountID, context: rt.context,
                                     since: rt.turnStartedAt, working: rt.status == .working, limits: false)
            let name = Text(agent.name).font(.headline).fontDesign(.rounded).lineLimit(1).fixedSize()
            let pill = AccountPill(accountID: agent.accountID)
            let words = Group {
                // Not for failures (red light): the card already says what went wrong, in full, below.
                if ![.working, .idle, .error, .rateLimited].contains(rt.status) {
                    // Shortened to fit (a long error would otherwise widen the card); the whole text on hover.
                    Text(statusText(rt))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(rt.status.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(statusText(rt))
                }
            }
            // Narrower cards drop the plan pill first, then move the gauges under the name. Chosen from the
            // card's width (measured on resize): trying each layout to see which fits re-measured them all
            // on every timer tick and cost most of the app's CPU.
            let oneRowWidth: CGFloat = rt.status == .working ? 480 : 420
            if headerWidth >= oneRowWidth {
                HStack(spacing: 8) { name; pill; gauges; Spacer(minLength: 6); words }
            } else if headerWidth >= oneRowWidth - 140 {
                HStack(spacing: 8) { name; gauges; Spacer(minLength: 6); words }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) { name; pill; Spacer(minLength: 6); words }
                    gauges
                }
            }
            StatusLED(status: rt.status)
                .help(statusText(rt))
            Menu { menuItems(rt) } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerWidth = $0 }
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
        if store.account(agent.accountID)?.provider != .opencode {
            Button("Rename Thread…", systemImage: "pencil") { store.renamingAgentID = agent.id }
                .disabled(!RenameThreadSheet.available(agent, in: store) || rt.status == .working)
        }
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
                LazyVStack(alignment: .leading, spacing: 7) {
                    let items = rt.transcript.filter(\.isConversation).suffix(Self.tailLength)
                    if items.isEmpty {
                        Text(agent.role.nonEmpty.map { "Role: \($0)" } ?? "Ready. Send a message below.")
                            .foregroundStyle(.tertiary)
                    }
                    ForEach(items) { item in
                        TailLine(item: item, tint: agent.color).id(item.id)
                            .modifier(EdgeShrink())
                    }
                    if rt.status == .working {
                        Text("› \(rt.currentStep)")
                            .foregroundStyle(agent.color)
                            .lineLimit(1)
                            .id("step")
                    }
                    // The end of the tail, a fade's height below the last line: scrolling here keeps the newest
                    // line clear of the bottom fade.
                    Color.clear.frame(height: Self.fade - 7).id("end")
                }
                .font(.system(size: 11.5, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                // Room for the top fade, so the first line sits clear of it (the bottom has the end marker).
                .padding(.top, Self.fade)
            }
            .scrollIndicators(.never)
            // Lines fade out at the top and bottom edges as they scroll, like a lit screen's falloff.
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
                }
            }
            .onChange(of: rt.transcript.count) { scrollToEnd(proxy, rt) }
            .onChange(of: rt.currentStep) { scrollToEnd(proxy, rt) }
            .onAppear { scrollToEnd(proxy, rt) }
        }
        .contentShape(.rect)
        .onTapGesture(count: 2) { store.expandedAgentID = agent.id }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy, _ rt: AgentRuntime) {
        proxy.scrollTo("end", anchor: .bottom)
    }

    // MARK: Footer

    @ViewBuilder
    private func footer(_ rt: AgentRuntime) -> some View {
        if let denial = rt.pendingDenials.first {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                Text(denial.summary).font(.caption).lineLimit(1)
                Spacer()
                Button("Allow Once") { rt.allow(denial, always: false) }.buttonStyle(PhosphorActionStyle())
                Button("Always") { rt.allow(denial, always: true) }.buttonStyle(PhosphorActionStyle())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        } else if rt.status == .rateLimited, store.accounts.count > 1 {
            HStack {
                Text("Out of usage on this subscription").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Continue Elsewhere…") { store.movingAgentID = agent.id }.buttonStyle(PhosphorActionStyle())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        } else if rt.status == .error, rt.refusedInOpenThread != nil {
            HStack {
                Text("Thread open in another app").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Continue in a New Thread") { rt.continueInNewThread() }
                    .buttonStyle(PhosphorActionStyle())
                    .help("Carries on in a copy of this thread, with its whole history. The original stays as it is in the other app.")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        } else if rt.status == .interrupted {
            HStack {
                Text("Interrupted when Rogerdat closed").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Resume") { rt.resume() }.buttonStyle(PhosphorActionStyle())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }

    private var selected: Bool { store.selectedAgentID == agent.id }
}

/// One compact line in a card's tail.
struct TailLine: View {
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
        VStack(alignment: .leading, spacing: 6) {
            line
            // Images sit where they happened in the conversation, as small thumbnails.
            let images = Array(NSOrderedSet(array: item.imagePaths.map(ImagePaths.normalize))) as? [String] ?? []
            if !images.isEmpty {
                HStack(spacing: 6) {
                    ForEach(images.filter { FileManager.default.fileExists(atPath: $0) }, id: \.self) { path in
                        ImageThumbnail(path: path, maxHeight: 96, maxWidth: 170)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var line: some View {
        switch item.kind {
        case .user:
            // The Chief's messages: a bubble on the right, in the radio's phosphor green.
            HStack(spacing: 0) {
                Spacer(minLength: 28)
                Text(item.text).foregroundStyle(.primary)
                    .modifier(Bubble(fill: Phosphor.lit.opacity(0.16)))
            }
        case .assistant:
            // Inline styling only (the full layout is in the expanded view), but the whole message: the card
            // scrolls. Not selectable: a click on a card selects the card (copying is in the expanded view).
            MarkdownInline.text(Self.compact(item.text)).foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(Bubble(fill: Color.white.opacity(0.05)))
        case .tool:
            Text("· \(item.text)").foregroundStyle(item.failed ? .red : .secondary).lineLimit(1)
        case .thinking:
            EmptyView()
        case .notice:
            Text("— \(item.text) —").foregroundStyle(.tertiary).lineLimit(1)
        case .image:
            EmptyView()   // the thumbnail below is the line
        case .error:
            Text("✕ \(item.text)").foregroundStyle(.red).lineLimit(3)
        }
    }
}

/// A message bubble on a card: a softly filled rounded box.
private struct Bubble: ViewModifier {
    var fill: Color

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(fill, in: .rect(cornerRadius: 8))
    }
}

/// Messages shrink and dim a little as they reach the card's top or bottom edge, like text curving away on a
/// small screen. Applied while drawing (no relayout), so scrolling stays cheap.
private struct EdgeShrink: ViewModifier {
    func body(content: Content) -> some View {
        content.scrollTransition(.interactive.threshold(.visible(0.5)), axis: .vertical) { view, phase in
            view
                .scaleEffect(1 - 0.06 * abs(phase.value), anchor: phase.value < 0 ? .bottom : .top)
                .opacity(1 - 0.35 * abs(phase.value))
        }
    }
}

// MARK: Empty bay

/// An empty slot on the board: a recessed bay with a faint grille, waiting for a card. Click it to pick
/// which agent goes there.
private struct EmptyBay: View {
    @Environment(AppStore.self) private var store
    var slot: Int
    var available: [AgentConfig]
    var newAgent: () -> Void
    @State private var hovering = false
    @State private var picking = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14)
        let selected = store.selectedEmptySlot == slot
        let lit = hovering || selected
        // With nobody to pick, it goes straight to New Agent; otherwise it lists who can go here.
        Button { if available.isEmpty { newAgent() } else { picking = true } } label: {
            ZStack {
                shape.fill(Color.black.opacity(0.16))
                GrilleTexture(spacing: 7, dot: 1.8).opacity(lit ? 0.5 : 0.3).clipShape(shape)
                VStack(spacing: 6) {
                    Image(systemName: "plus").font(.system(size: 15, weight: .medium))
                    Text(available.isEmpty ? "NEW AGENT" : "OPEN AN AGENT").font(.lcd(11))
                }
                .foregroundStyle(lit ? Phosphor.lit.opacity(0.8) : Phosphor.dim.opacity(0.7))
                .shadow(color: lit ? Phosphor.lit.opacity(0.4) : .clear, radius: 3)
            }
            .overlay(shape.strokeBorder(Color.secondary.opacity(hovering ? 0.3 : 0.16),
                                        style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
            // Selected from the keyboard: the same green ring as a selected card.
            .overlay {
                shape.strokeBorder(Phosphor.lit, lineWidth: 1.5)
                    .shadow(color: Phosphor.lit.opacity(0.45), radius: 5)
                    .opacity(selected ? 1 : 0)
            }
            .animation(.smooth(duration: 0.18), value: selected)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.15), value: hovering)
        .help(available.isEmpty ? "Create an agent" : "Put an agent in this slot")
        .popover(isPresented: $picking, arrowEdge: .bottom) { picker }
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(available) { agent in
                PickRow(agent: agent) { picking = false }
                    .environment(\.boardSlot, slot)
            }
            if !available.isEmpty { Divider().padding(.vertical, 4) }
            Button { picking = false; newAgent() } label: {
                Label("New Agent…", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        }
        .padding(8)
        .frame(width: 280)
    }
}

/// One agent in an empty bay's picker; choosing it opens its card in that bay.
private struct PickRow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.boardSlot) private var slot
    var agent: AgentConfig
    var done: () -> Void
    @State private var hovering = false

    var body: some View {
        let rt = store.runtime(for: agent.id)
        Button {
            store.setOnWorkspace(agent.id, true, slot: slot)
            done()
        } label: {
            HStack(spacing: 8) {
                StatusDot(status: rt.status, tint: agent.color)
                Text(agent.name).fontWeight(.medium).fontDesign(.rounded)
                AccountPill(accountID: agent.accountID, maxEmailWidth: 60)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(hovering ? Color.secondary.opacity(0.14) : .clear, in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private extension EnvironmentValues {
    @Entry var boardSlot: Int? = nil
}
