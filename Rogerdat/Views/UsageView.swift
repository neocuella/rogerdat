import SwiftUI

/// Usage: each subscription's last and next seven days on a phosphor screen. Pills light up with use; ahead
/// of NOW they forecast from the current pace (running out, locked until the reset); past resets and early
/// ones are marked, and free resets on hand show as a badge. Hovering any of it tells more.
struct UsageView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Each subscription's current limit window: what's used so far, and how it's heading at the current pace.")
                    .foregroundStyle(.secondary)
                UsageScreen()
            }
            .padding(24)
            // Exactly the visible width (at most 1180): content can never widen the page past the window.
            .containerRelativeFrame(.horizontal) { width, _ in min(width, 1180) }
            .frame(maxWidth: .infinity)
        }
        .radioTopBar("Usage")
        .task { await store.refreshOpenCodeWeek() }
        // Fresh limits while the screen is open (both CLIs can be asked, without a turn).
        .task {
            while !Task.isCancelled {
                await store.refreshLimits()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }
}

// MARK: Screen

/// Subscriptions grouped by kind: a gray box per provider, each subscription its own small lit screen. The
/// day axis runs once above them all (every timeline lines up with it), the legend once below.
private struct UsageScreen: View {
    @Environment(AppStore.self) private var store
    static let labelWidth: CGFloat = 136, summaryWidth: CGFloat = 132, rowHeight: CGFloat = 60
    /// Inset of the timelines from the page edge: the group box's padding plus a screen's own.
    static let groupPadding: CGFloat = 10, screenPadding: CGFloat = 12

    /// What the pointer is on, said in a lit panel above it. Drawn by the screen, over the needle and every
    /// row (rows report it in the screen's coordinates).
    @State private var readout: ScreenReadout?
    @State private var readoutSize: CGSize = .zero
    @State private var width: CGFloat = 0
    static let space = "usageScreen"

    var body: some View {
        let now = Date.now
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Provider.allCases) { provider in
                    let accounts = store.accounts.filter { $0.provider == provider }
                    if !accounts.isEmpty {
                        ProviderGroup(provider: provider, accounts: accounts, now: now, readout: $readout)
                    }
                }
            }
            if store.accounts.isEmpty {
                Text("NO SUBSCRIPTIONS YET").font(.lcd(13)).foregroundStyle(Phosphor.dim).padding(.vertical, 20)
            }
            Legend().padding(.horizontal, Self.groupPadding + Self.screenPadding)
        }
        .coordinateSpace(.named(Self.space))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .overlay(alignment: .topLeading) {
            if let readout {
                // Centered over the pointer, just above its row, kept inside the screen's width.
                let x = min(max(0, readout.x - readoutSize.width / 2), max(0, width - readoutSize.width))
                ReadoutPanel(text: readout.text)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { readoutSize = $0 }
                    .offset(x: x, y: readout.y - readoutSize.height - 4)
                    .opacity(readoutSize == .zero ? 0 : 1)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// A readout's text and where it points: x over what's hovered, y the top of its row (screen coordinates).
private struct ScreenReadout: Equatable {
    var row: UUID
    var text: String
    var x: CGFloat
    var y: CGFloat
}

/// One provider's subscriptions in a gray box, under its name.
private struct ProviderGroup: View {
    var provider: Provider
    var accounts: [Account]
    var now: Date
    @Binding var readout: ScreenReadout?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: provider.symbol).font(.system(size: 11, weight: .semibold))
                Text(provider.displayName.uppercased()).font(.lcd(11))
                if accounts.count > 1 { Text("· \(accounts.count)").font(.lcd(11)) }
            }
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
            ForEach(accounts) { account in
                UsageRow(account: account, now: now, shown: $readout)
                    .frame(height: UsageScreen.rowHeight)
                    .padding(.horizontal, UsageScreen.screenPadding)
                    .padding(.vertical, 5)
                    .background(Phosphor.screenOn.opacity(0.55), in: .rect(cornerRadius: 9))
                    .background(Phosphor.screenOff, in: .rect(cornerRadius: 9))
                    .overlay(Scanlines().clipShape(.rect(cornerRadius: 9)).allowsHitTesting(false))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.black.opacity(0.8), lineWidth: 1.5))
            }
        }
        .padding(UsageScreen.groupPadding)
        .background(Color.white.opacity(0.035), in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.07), lineWidth: 1))
    }
}

/// One subscription: who and its 5-hour window, the timeline, and the forecast in words.
private struct UsageRow: View {
    @Environment(AppStore.self) private var store
    var account: Account
    var now: Date
    @Binding var shown: ScreenReadout?
    @State private var width: CGFloat = 0
    /// Where this row sits on the screen, to place its readouts there.
    @State private var frame: CGRect = .zero
    /// Setting it shows (or, nil, hides) a readout over this row; x is in the row's coordinates.
    private var readout: Readout? {
        get { nil }
        nonmutating set {
            if let newValue {
                shown = ScreenReadout(row: account.id, text: newValue.text, x: frame.minX + newValue.x, y: frame.minY)
            } else if shown?.row == account.id {
                shown = nil
            }
        }
    }

    struct Readout: Equatable { var text: String; var x: CGFloat }
    /// The row's own coordinates, for placing readouts over what's hovered.
    static let space = "usageRow"

    var body: some View {
        let usage = store.usage[account.id]
        // Plans without a weekly limit follow their 5-hour windows.
        // Every row follows its 5-hour session (the limit that matters hour to hour; a weekly window has
        // nothing to show at that scale). Weekly limits are on the second line, the detail on hover.
        let window: UsageSample.Window = .fiveHour
        let samples = store.usageHistory.filter { $0.account == account.id && $0.window == window }
        let timeline = account.provider == .opencode ? nil
            : UsageTimeline.build(samples: samples, current: window == .week ? usage?.week : usage?.fiveHour,
                                  window: window, readAt: usage?.updated, now: now)
        HStack(spacing: 14) {
            let credits = store.resetCredits[account.id] ?? []
            VStack(alignment: .leading, spacing: 4) {
                // A long email runs to the column's edge and fades out (the whole of it on hover).
                Text(account.label).font(.callout.weight(.medium)).foregroundStyle(.primary).fixedSize()
                    .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
                        if case .active(let point) = phase { readout = Readout(text: identity(usage), x: point.x) }
                        else { readout = nil }
                    }
                HStack(spacing: 6) {
                    Text(subtitle(usage, window: window)).font(.lcd(10)).foregroundStyle(Phosphor.dim).fixedSize()
                        .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
                            if case .active(let point) = phase, account.provider != .opencode {
                                readout = Readout(text: weeklyHelp(usage), x: point.x)
                            } else { readout = nil }
                        }
                    if account.provider != .opencode {
                        ResetCreditsBadge(credits: credits, provider: account.provider)
                            .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
                                if case .active(let point) = phase {
                                    readout = Readout(text: ResetCreditsBadge.detail(credits, provider: account.provider), x: point.x)
                                } else { readout = nil }
                            }
                    }
                }
            }
            .frame(width: UsageScreen.labelWidth, alignment: .leading)
            .clipped()
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0),
                                       .init(color: .black, location: (UsageScreen.labelWidth - 14) / UsageScreen.labelWidth),
                                       .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }

            let stripX = UsageScreen.labelWidth + 14
            if let timeline {
                TimelineStrip(timeline: timeline, now: now, windowName: window == .week ? "Weekly limit" : "5-hour limit") { text, x in
                    readout = text.map { Readout(text: $0, x: stripX + x) }
                }
                .padding(.vertical, -TimelineStrip.overhang)
            } else {
                // OpenCode: no limits to forecast.
                ZStack {
                    TimelineStrip(timeline: .empty(now: now), now: now, windowName: "No limits", showsNow: false) { text, x in
                        readout = text.map { _ in Readout(text: "OpenCode has no limits: it runs on the providers\nconnected to it, paid as you go.", x: stripX + x) }
                    }
                    Text("NO LIMITS · PAY AS YOU GO").font(.lcd(10)).foregroundStyle(Phosphor.dim)
                }
                .padding(.vertical, -TimelineStrip.overhang)
            }

            VStack(alignment: .leading, spacing: 3) {
                if let timeline {
                    ForEach(Array(timeline.lines.enumerated()), id: \.offset) { index, line in
                        Text(line.text.uppercased()).font(.lcd(index == 0 ? 13 : 10))
                            .foregroundStyle(line.style == .warning ? Color.orange : line.style == .main ? Phosphor.lit : Phosphor.dim)
                    }
                } else if let week = store.openCodeWeek {
                    Text("\(week.cost) WEEK").font(.lcd(13)).foregroundStyle(Phosphor.lit)
                    Text("\(Self.tokens(week.tokens)) TOKENS").font(.lcd(10)).foregroundStyle(Phosphor.dim)
                    Text("\(week.sessions) SESSIONS").font(.lcd(10)).foregroundStyle(Phosphor.dim)
                } else {
                    Text("READING…").font(.lcd(11)).foregroundStyle(Phosphor.dim)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .frame(width: UsageScreen.summaryWidth, alignment: .leading)
            .contentShape(.rect)
            .onContinuousHover { phase in
                if case .active = phase { readout = Readout(text: summaryHelp(usage, window: window), x: width - UsageScreen.summaryWidth / 2) }
                else { readout = nil }
            }
        }
        .coordinateSpace(.named(Self.space))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(UsageScreen.space)) } action: { frame = $0 }
        #if DEBUG
        // Debug: ROGERDAT_DEMO_READOUT=<x> shows a readout on the first Codex row at that x of its timeline.
        .task {
            if let x = ProcessInfo.processInfo.environment["ROGERDAT_DEMO_READOUT"].flatMap(Double.init),
               store.accounts.first(where: { $0.provider == .codex })?.id == account.id {
                try? await Task.sleep(for: .seconds(1))
                readout = Readout(text: "Fri 06:00 – 12:00\nWeekly limit: up to 37% used, 63% left", x: UsageScreen.labelWidth + 14 + x)
            }
        }
        #endif
    }

    /// The whole picture of the row's window, on hover.
    private func summaryHelp(_ usage: AccountUsage?, window: UsageSample.Window) -> String {
        guard account.provider != .opencode else { return "OpenCode's last seven days: what it spent and used." }
        var lines: [String] = []
        for (name, reading) in [("Weekly limit", usage?.week), ("5-hour limit", usage?.fiveHour)] {
            guard let reading else { continue }
            var line = "\(name): \(Int((100 - reading.current).rounded()))% left (\(Int(reading.current.rounded()))% used)"
            if let reset = reading.resetsAt, reset > .now { line += ", resets \(reset.formatted(.dateTime.weekday(.wide).hour().minute()))" }
            lines.append(line)
        }
        for (model, cap) in (usage?.modelWeeks ?? [:]).sorted(by: { $0.key < $1.key }) {
            var line = "\(model) only, weekly: \(Int((100 - cap.current).rounded()))% left"
            if let reset = cap.resetsAt, reset > .now { line += ", resets \(reset.formatted(.dateTime.weekday(.wide).hour().minute()))" }
            lines.append(line)
        }
        if usage?.week == nil, usage?.modelWeeks?.isEmpty == false { lines.append("No weekly limit on the whole plan") }
        if let updated = usage?.updated { lines.append("Last reading \(updated.formatted(.relative(presentation: .named)))") }
        return lines.isEmpty ? "No readings yet." : lines.joined(separator: "\n")
    }

    /// "Claude · 5H 100% left, resets 12:30" (the 5-hour window, when the row follows the weekly one).
    /// The weekly limits, on hover over the second line.
    private func weeklyHelp(_ usage: AccountUsage?) -> String {
        let date = { (d: Date) in d.formatted(.dateTime.weekday(.wide)) + " " + d.formatted(date: .omitted, time: .shortened) }
        var lines: [String] = []
        if let week = usage?.week {
            var line = "Weekly limit: \(Int((100 - week.current).rounded()))% left (\(Int(week.current.rounded()))% used)"
            if let reset = week.resetsAt, reset > .now { line += "\nResets \(date(reset))" }
            lines.append(line)
        }
        for (model, cap) in (usage?.modelWeeks ?? [:]).sorted(by: { $0.key < $1.key }) {
            var line = "\(model) only, weekly: \(Int((100 - cap.current).rounded()))% left"
            if let reset = cap.resetsAt, reset > .now { line += "\nResets \(date(reset))" }
            lines.append(line)
        }
        if usage?.week == nil { lines.append("No weekly limit on the whole plan") }
        return lines.joined(separator: "\n")
    }

    /// The whole email and the plan, on hover over the email.
    private func identity(_ usage: AccountUsage?) -> String {
        var lines = [account.label]
        if let plan = usage?.plan, !plan.isEmpty { lines.append("\(account.provider.displayName) \(plan.capitalized) plan") }
        else { lines.append("\(account.provider.displayName) subscription") }
        return lines.joined(separator: "\n")
    }

    private func subtitle(_ usage: AccountUsage?, window: UsageSample.Window) -> String {
        // (The provider is the group's name; the plan shows on hover over the email.)
        // The weekly limit left: the whole plan's, else a weekly cap on one model ("FABLE WK").
        if account.provider == .opencode { return "PAY AS YOU GO" }
        if let week = usage?.week { return "WK \(Int((100 - week.current).rounded()))% LEFT" }
        if let (model, cap) = usage?.modelWeeks?.min(by: { $0.value.percent > $1.value.percent }) {
            return "\(model.uppercased()) WK \(Int((100 - cap.current).rounded()))%"
        }
        return usage == nil ? "" : "NO WEEKLY LIMIT"
    }

    static func tokens(_ count: Int) -> String {
        count >= 1_000_000 ? String(format: "%.1fM", Double(count) / 1_000_000)
            : count >= 1_000 ? "\(count / 1_000)K" : "\(count)"
    }
}

/// The pills and markers of one row, drawn in one pass.
private struct TimelineStrip: View {
    var timeline: UsageTimeline
    var now: Date
    var windowName = "Limit"
    var showsNow = true
    /// The pointer moved over the strip: what's under it (nil when it leaves), and where (x in the strip).
    var onHover: (String?, CGFloat) -> Void = { _, _ in }
    @State private var size: CGSize = .zero

    var body: some View {
        Canvas { context, size in
            let count = timeline.cells.count
            let gap = Self.gap
            let width = (size.width - gap * CGFloat(count - 1)) / CGFloat(count)
            // The pills fill the middle; above them NOW's tab, below them the window's scale.
            let top = Self.topBand, height = size.height - Self.topBand - Self.bottomBand
            let x = { (date: Date) in self.x(date, width: size.width) }
            // A faint line at each day (or hour) through the pills, under them.
            let ticks = scaleTicks()
            for tick in ticks {
                var line = Path()
                line.move(to: CGPoint(x: x(tick), y: top)); line.addLine(to: CGPoint(x: x(tick), y: top + height + 4))
                context.stroke(line, with: .color(Phosphor.dim.opacity(0.35)), lineWidth: 1)
            }
            for (i, cell) in timeline.cells.enumerated() {
                Self.draw(cell, in: CGRect(x: CGFloat(i) * (width + gap), y: top, width: width, height: height), context)
            }
            for marker in timeline.markers {
                Self.draw(marker.kind, x: x(marker.at), top: top, height: height, label: false, context)
            }
            // The scale: when the window began, then each day's (or hour's) name, skipping any that would crowd.
            let labelY = top + height + Self.bottomBand / 2 + 1
            var free: CGFloat = 0
            let first = context.resolve(Text(Self.startLabel(timeline.start, window: windowName)).font(.lcd(9)).foregroundStyle(Phosphor.dim))
            context.draw(first, at: CGPoint(x: 0, y: labelY), anchor: .leading)
            free = first.measure(in: size).width + 10
            for tick in ticks {
                let label = context.resolve(Text(Self.tickLabel(tick, window: windowName)).font(.lcd(9)).foregroundStyle(Phosphor.dim))
                let at = x(tick) + 3, w = label.measure(in: size).width
                guard at >= free, at + w <= size.width else { continue }
                context.draw(label, at: CGPoint(x: at, y: labelY), anchor: .leading)
                free = at + w + 10
            }
            // NOW: this window's needle, hanging from a small lit tab.
            if showsNow, timeline.start <= now, now <= timeline.end {
                let nx = x(now)
                var glow = Path()
                glow.move(to: CGPoint(x: nx, y: top - 2)); glow.addLine(to: CGPoint(x: nx, y: top + height + 3))
                context.stroke(glow, with: .color(Phosphor.lit.opacity(0.25)), lineWidth: 5)
                context.stroke(glow, with: .color(Phosphor.lit), lineWidth: 1.5)
                let tab = context.resolve(Text("NOW").font(.lcd(8)).foregroundStyle(Phosphor.screenOff))
                let tw = tab.measure(in: size).width + 8
                let tx = min(max(0, nx - tw / 2), size.width - tw)
                context.fill(Path(roundedRect: CGRect(x: tx, y: 0, width: tw, height: Self.topBand - 1), cornerRadius: 3),
                             with: .color(Phosphor.lit))
                context.draw(tab, at: CGPoint(x: tx + tw / 2, y: (Self.topBand - 1) / 2), anchor: .center)
            }
        }
        .contentShape(.rect)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onContinuousHover { phase in
            guard case .active(let point) = phase, size.width > 0 else { onHover(nil, 0); return }
            onHover(text(at: point.x), point.x)
        }
    }

    static let gap: CGFloat = 3, topBand: CGFloat = 12, bottomBand: CGFloat = 13

    /// Where a moment falls across the strip.
    private func x(_ date: Date, width: CGFloat) -> CGFloat {
        width * date.timeIntervalSince(timeline.start) / max(1, timeline.end.timeIntervalSince(timeline.start))
    }

    /// Each midnight in a weekly window, each hour in a 5-hour one (the scale's ticks).
    private func scaleTicks() -> [Date] {
        let calendar = Calendar.current
        var ticks: [Date] = []
        if windowName == "5-hour limit" {
            var t = calendar.dateInterval(of: .hour, for: timeline.start)?.end ?? timeline.start
            while t < timeline.end { ticks.append(t); t = t.addingTimeInterval(3600) }
        } else {
            var t = calendar.startOfDay(for: timeline.start).addingTimeInterval(86_400)
            while t < timeline.end { ticks.append(t); t = calendar.date(byAdding: .day, value: 1, to: t) ?? t.addingTimeInterval(86_400) }
        }
        return ticks
    }

    static func startLabel(_ date: Date, window: String) -> String {
        window == "5-hour limit" ? date.formatted(date: .omitted, time: .shortened).uppercased()
            : (date.formatted(.dateTime.weekday(.abbreviated)) + " " + date.formatted(date: .omitted, time: .shortened)).uppercased()
    }

    static func tickLabel(_ date: Date, window: String) -> String {
        window == "5-hour limit" ? date.formatted(.dateTime.hour()).uppercased()
            : date.formatted(.dateTime.weekday(.abbreviated)).uppercased()
    }

    /// What's at this x: a marker within a few points, else the pill.
    private func text(at x: CGFloat) -> String {
        if let marker = timeline.markers.min(by: { abs(self.x($0.at, width: size.width) - x) < abs(self.x($1.at, width: size.width) - x) }),
           abs(self.x(marker.at, width: size.width) - x) <= 5 {
            return markerHelp(marker)
        }
        let count = timeline.cells.count, gap = Self.gap
        let width = (size.width - gap * CGFloat(count - 1)) / CGFloat(count)
        return cellHelp(min(count - 1, max(0, Int(x / (width + gap)))))
    }

    private func cellHelp(_ i: Int) -> String {
        let start = timeline.start.addingTimeInterval(Double(i) * timeline.cellLength)
        let end = start.addingTimeInterval(timeline.cellLength)
        let time = { (d: Date) in d.formatted(date: .omitted, time: .shortened) }
        let when = windowName == "5-hour limit" ? "\(time(start)) – \(time(end))"
            : "\(start.formatted(.dateTime.weekday(.abbreviated))) \(time(start)) – \(time(end))"
        let what = switch timeline.cells[i] {
        case .used(let level):
            "\(windowName): \(Int((level * 100).rounded()))% used by then, \(Int(((1 - level) * 100).rounded()))% left"
        case .projected(let level):
            "Expected at this pace: \(Int((level * 100).rounded()))% used, \(Int(((1 - level) * 100).rounded()))% left"
        case .runsOut: "runs out here at this pace"
        case .locked: "locked until the reset"
        case .newWindow: "a new window: nothing read since the last reset"
        case .noData: windowName == "No limits" ? "no limits" : "no readings"
        }
        return "\(when)\n\(what)"
    }

    private func markerHelp(_ marker: UsageTimeline.Marker) -> String {
        let when = marker.at.formatted(.dateTime.weekday(.wide).hour().minute())
        return switch marker.kind {
        case .reset: marker.at > now ? "\(windowName) resets\n\(when)" : "\(windowName) reset\n\(when)"
        case .earlyReset: "\(windowName) reset early, \(when)\nA free reset used, or one the provider gave"
        case .ranOut: "\(windowName) ran out\n\(when)"
        }
    }

    /// One pill, as on the timeline (the legend draws its samples with this too).
    static func draw(_ cell: UsageTimeline.Cell, in rect: CGRect, _ context: GraphicsContext) {
        let pill = Path(roundedRect: rect, cornerRadius: 3)
        switch cell {
        case .used(let level):
            context.fill(pill, with: .color(Phosphor.lit.opacity(glow(level))))
        case .projected(let level):
            // Expected, not yet used: a dot-matrix fill (brighter dots, more use expected) in a lit outline.
            context.stroke(pill, with: .color(Phosphor.lit.opacity(0.45)), lineWidth: 0.75)
            var dots = Path()
            let step: CGFloat = 3, size: CGFloat = 1.3
            var y = rect.minY + 2.5
            while y + size <= rect.maxY - 2 {
                var x = rect.minX + (rect.width - (floor((rect.width - 3) / step) * step + size)) / 2
                while x + size <= rect.maxX - 1.5 {
                    dots.addRect(CGRect(x: x, y: y, width: size, height: size))
                    x += step
                }
                y += step
            }
            context.fill(dots, with: .color(Phosphor.lit.opacity(min(1, glow(level) + 0.25))))
        case .runsOut:
            context.fill(pill, with: .color(Color.orange.opacity(0.55)))
            let dot = min(8, rect.width + 1)
            context.fill(Path(ellipseIn: CGRect(x: rect.midX - dot / 2, y: rect.midY - dot / 2, width: dot, height: dot)),
                         with: .color(Color.orange))
        case .locked:
            context.fill(pill, with: .color(Color.red.opacity(0.14)))
            var stripes = Path()
            var x = rect.minX - rect.height
            while x < rect.maxX {
                stripes.move(to: CGPoint(x: x, y: rect.maxY))
                stripes.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
                x += 5
            }
            context.drawLayer { layer in
                layer.clip(to: pill)
                layer.stroke(stripes, with: .color(Color.red.opacity(0.6)), lineWidth: 1.2)
            }
        case .newWindow:
            context.stroke(pill, with: .color(Phosphor.dim.opacity(0.55)), style: StrokeStyle(lineWidth: 0.75, dash: [2, 2]))
        case .noData:
            context.stroke(pill, with: .color(Phosphor.dim.opacity(0.22)), lineWidth: 0.75)
        }
    }

    /// One marker, as on the timeline: a reset (a lit tick, "RESET" ahead of now), an early reset (a dashed
    /// tick and a star), running out (an amber dot).
    static func draw(_ kind: UsageTimeline.MarkerKind, x: CGFloat, top: CGFloat, height: CGFloat, label: Bool,
                     _ context: GraphicsContext) {
        switch kind {
        case .reset:
            var line = Path()
            line.move(to: CGPoint(x: x, y: top - 4)); line.addLine(to: CGPoint(x: x, y: top + height + 4))
            context.stroke(line, with: .color(Phosphor.lit), lineWidth: 1.5)
            if label {
                context.draw(Text("RESET").font(.lcd(9)).foregroundStyle(Phosphor.lit),
                             at: CGPoint(x: x + 4, y: top + height / 2), anchor: .leading)
            }
        case .earlyReset:
            var line = Path()
            line.move(to: CGPoint(x: x, y: top - 4)); line.addLine(to: CGPoint(x: x, y: top + height + 4))
            context.stroke(line, with: .color(Phosphor.lit), style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
            context.draw(Text("✦").font(.system(size: 10)).foregroundStyle(Phosphor.lit), at: CGPoint(x: x, y: top - 3))
        case .ranOut:
            context.fill(Path(ellipseIn: CGRect(x: x - 3.5, y: top + height / 2 - 3.5, width: 7, height: 7)),
                         with: .color(Color.orange))
        }
    }

    static let pillHeight: CGFloat = 47
    /// How far the strip reaches past its row, above and below.
    static let overhang: CGFloat = 6

    /// Brightness by how much of the limit was used: four steps, like the legend.
    static func glow(_ level: Double) -> Double {
        level < 0.25 ? 0.16 : level < 0.5 ? 0.34 : level < 0.75 ? 0.58 : 0.9
    }
}

/// Faint horizontal lines across the panel, like a small LCD.
private struct Scanlines: View {
    var body: some View {
        Canvas { context, size in
            var y: CGFloat = 0
            while y < size.height {
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(.black.opacity(0.18)))
                y += 3
            }
        }
    }
}

/// What the timeline's shapes mean, each drawn exactly as it appears there: the pills (stretches of time)
/// on one line, the marks (things that happened, or will) on the next.
private struct Legend: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 18) {
                caption("PILLS")
                FlowLayout(spacing: 18, lineSpacing: 8) {
                item("LESS TO MORE USED", width: 4 * 8 + 3 * 2) { context, size in
                    for (i, level) in [0.1, 0.4, 0.6, 0.9].enumerated() {
                        TimelineStrip.draw(.used(level), in: CGRect(x: CGFloat(i) * 10, y: 0, width: 8, height: size.height), context)
                    }
                }
                item("EXPECTED AT THIS PACE") { context, size in TimelineStrip.draw(.projected(0.5), in: rect(size), context) }
                item("RUNS OUT") { context, size in TimelineStrip.draw(.runsOut, in: rect(size), context) }
                item("NOTHING LEFT UNTIL RESET") { context, size in TimelineStrip.draw(.locked, in: rect(size), context) }
                }
            }
            HStack(alignment: .top, spacing: 18) {
                caption("MARKS")
                FlowLayout(spacing: 18, lineSpacing: 8) {
                item("RESET EARLY: FREE OR GIFTED", width: 12) { context, size in
                    TimelineStrip.draw(.earlyReset, x: size.width / 2, top: 8, height: size.height - 10, label: false, context)
                }
                item("RAN OUT", width: 10) { context, size in
                    TimelineStrip.draw(.ranOut, x: size.width / 2, top: 2, height: size.height - 4, label: false, context)
                }
                HStack(spacing: 6) {
                    Text("↺3").font(.lcd(11)).foregroundStyle(Phosphor.lit)
                    label("FREE RESETS LEFT")
                }
                }
            }
        }
        .lineLimit(1)
    }

    private func rect(_ size: CGSize) -> CGRect { CGRect(x: 0, y: 0, width: 8, height: size.height) }

    private func caption(_ text: String) -> some View {
        Text(text).font(.lcd(10)).foregroundStyle(Phosphor.dim.opacity(0.6)).frame(width: 44, alignment: .leading)
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.lcd(10)).foregroundStyle(Phosphor.dim)
    }

    private func item(_ text: String, width: CGFloat = 8,
                      draw: @escaping (GraphicsContext, CGSize) -> Void) -> some View {
        HStack(spacing: 6) {
            Canvas { context, size in draw(context, size) }.frame(width: width, height: 18)
            label(text)
        }
    }
}

/// Free resets on hand, as a small lit badge ("↺3"); each one and when it expires on hover.
private struct ResetCreditsBadge: View {
    var credits: [ResetCredit]
    var provider: Provider

    static func detail(_ credits: [ResetCredit], provider: Provider) -> String {
        let available = credits.filter { $0.status == "available" }
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
        guard !available.isEmpty else {
            return provider == .claude ? "Claude doesn't report free resets" : "No free resets on hand"
        }
        return (["\(available.count) free reset\(available.count == 1 ? "" : "s") on hand"] + available.map { credit in
            "· \(credit.title)" + (credit.expiresAt.map { ", expires \($0.formatted(.dateTime.month(.abbreviated).day()))" } ?? "")
        }).joined(separator: "\n")
    }

    var body: some View {
        let available = credits.filter { $0.status == "available" }
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
        Group {
            if available.isEmpty {
                Text("↺0").foregroundStyle(Phosphor.dim.opacity(0.6))
            } else {
                Text("↺\(available.count)").foregroundStyle(Phosphor.lit)
            }
        }
        .font(.lcd(10))
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .background(Phosphor.lit.opacity(available.isEmpty ? 0.03 : 0.1), in: .rect(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Phosphor.lit.opacity(available.isEmpty ? 0.12 : 0.35), lineWidth: 1))
        .opacity(provider == .opencode ? 0 : 1)
    }
}

/// The hover readout: a small lit panel, like a second line of the radio's screen.
private struct ReadoutPanel: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.lcd(11))
            .foregroundStyle(Phosphor.lit)
            .lineSpacing(3)
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Phosphor.screenOff.opacity(0.97), in: .rect(cornerRadius: 6))
            .background(Phosphor.screenOn, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Phosphor.lit.opacity(0.45), lineWidth: 1))
            .shadow(color: .black.opacity(0.6), radius: 8, y: 3)
    }
}

/// Lays its views out in a row, wrapping onto the next line when they don't fit (the legend, on narrow windows).
private struct FlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let extra = rows[rows.count - 1].items.isEmpty ? size.width : size.width + spacing
            if rows[rows.count - 1].width + extra > width, !rows[rows.count - 1].items.isEmpty {
                rows.append(Row())
            }
            let gap = rows[rows.count - 1].items.isEmpty ? 0 : spacing
            rows[rows.count - 1].items.append(index)
            rows[rows.count - 1].width += gap + size.width
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows
    }
}
