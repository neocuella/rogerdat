import SwiftUI

/// Usage: each subscription's last and next seven days on a phosphor screen. Pills light up with use; ahead
/// of NOW they forecast from the current pace (running out, locked until the reset); past resets and early
/// ones are marked, and free resets on hand show as a badge. Hovering any of it tells more.
struct UsageView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("How each subscription's limits went this week and how they're heading, at the current pace.")
                    .foregroundStyle(.secondary)
                UsageScreen()
            }
            .padding(24)
            .frame(maxWidth: 1180, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .radioTopBar("Usage")
        .task { await store.refreshOpenCodeWeek() }
        // Fresh limits while the screen is open (Codex can be asked; Claude reports with each turn).
        .task {
            while !Task.isCancelled {
                await store.refreshCodexUsage()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }
}

// MARK: Screen

/// The lit panel: the day axis with NOW, a row per subscription, and the legend.
private struct UsageScreen: View {
    @Environment(AppStore.self) private var store
    static let labelWidth: CGFloat = 230, summaryWidth: CGFloat = 230, rowHeight: CGFloat = 46

    var body: some View {
        let now = Date.now
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Color.clear.frame(width: Self.labelWidth, height: 1)
                DayAxis(now: now)
                Color.clear.frame(width: Self.summaryWidth, height: 1)
            }
            .frame(height: 34)
            ForEach(store.accounts) { account in
                UsageRow(account: account, now: now)
                    .frame(height: Self.rowHeight)
                Rectangle().fill(Phosphor.lit.opacity(0.07)).frame(height: 1)
            }
            if store.accounts.isEmpty {
                Text("NO SUBSCRIPTIONS YET").font(.lcd(13)).foregroundStyle(Phosphor.dim).padding(.vertical, 20)
            }
            Legend().padding(.top, 14)
        }
        .padding(18)
        // NOW: a dashed line down the middle of the timelines.
        .overlay {
            GeometryReader { geo in
                let x = 18 + Self.labelWidth + 14 + (geo.size.width - 36 - Self.labelWidth - Self.summaryWidth - 28) / 2
                Path { p in p.move(to: CGPoint(x: x, y: 40)); p.addLine(to: CGPoint(x: x, y: geo.size.height - 50)) }
                    .stroke(Phosphor.lit.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            .allowsHitTesting(false)
        }
        .background(Phosphor.screenOn.opacity(0.55), in: .rect(cornerRadius: 12))
        .background(Phosphor.screenOff, in: .rect(cornerRadius: 12))
        .overlay(Scanlines().clipShape(.rect(cornerRadius: 12)).allowsHitTesting(false))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.black.opacity(0.8), lineWidth: 1.5))
    }
}

/// Day names at each midnight across the 14 days, and NOW in the middle.
private struct DayAxis: View {
    var now: Date

    var body: some View {
        GeometryReader { geo in
            let span = UsageTimeline.span(now: now)
            let total = span.upperBound.timeIntervalSince(span.lowerBound)
            let calendar = Calendar.current
            let firstMidnight = calendar.startOfDay(for: span.lowerBound).addingTimeInterval(86_400)
            ZStack(alignment: .topLeading) {
                ForEach(0..<14, id: \.self) { i in
                    let day = firstMidnight.addingTimeInterval(Double(i) * 86_400)
                    let x = geo.size.width * day.timeIntervalSince(span.lowerBound) / total
                    if day < span.upperBound {
                        Text(day.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                            .font(.lcd(10)).foregroundStyle(Phosphor.dim)
                            .fixedSize()
                            .position(x: x + geo.size.width / 28, y: 22)   // over the middle of its day
                    }
                }
                Text("NOW").font(.lcd(11)).foregroundStyle(Phosphor.lit)
                    .fixedSize()
                    .position(x: geo.size.width / 2, y: 6)
            }
        }
    }
}

/// One subscription: who and its 5-hour window, the timeline, and the forecast in words.
private struct UsageRow: View {
    @Environment(AppStore.self) private var store
    var account: Account
    var now: Date

    var body: some View {
        let usage = store.usage[account.id]
        // Plans without a weekly limit follow their 5-hour windows.
        let window: UsageSample.Window = usage?.week != nil ? .week : .fiveHour
        let samples = store.usageHistory.filter { $0.account == account.id && $0.window == window }
        let timeline = account.provider == .opencode ? nil
            : UsageTimeline.build(samples: samples, current: window == .week ? usage?.week : usage?.fiveHour,
                                  window: window, readAt: usage?.updated, now: now)
        HStack(spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: account.provider.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Phosphor.lit)
                    .frame(width: 24, height: 24)
                    .background(Phosphor.lit.opacity(0.1), in: .rect(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.label).font(.callout.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                    Text(subtitle(usage, window: window)).font(.lcd(10)).foregroundStyle(Phosphor.dim).lineLimit(1)
                }
            }
            .frame(width: UsageScreen.labelWidth, alignment: .leading)

            if let timeline {
                TimelineStrip(timeline: timeline, now: now, windowName: window == .week ? "Weekly limit" : "5-hour limit")
            } else {
                // OpenCode: no limits to forecast.
                ZStack {
                    TimelineStrip(timeline: UsageTimeline(cells: Array(repeating: .noData, count: UsageTimeline.cellCount),
                                                          markers: [], headline: "", detail: "", warning: false), now: now,
                                  windowName: "No limits")
                        .help("OpenCode has no limits: it runs on the providers connected to it, paid as you go.")
                    Text("NO LIMITS · PAY AS YOU GO").font(.lcd(10)).foregroundStyle(Phosphor.dim)
                }
            }

            HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if let timeline {
                    Text(timeline.headline).font(.lcd(13))
                        .foregroundStyle(timeline.warning ? Color.orange : Phosphor.lit)
                    Text(timeline.detail).font(.lcd(10)).foregroundStyle(Phosphor.dim)
                } else if let week = store.openCodeWeek {
                    Text("\(week.cost) this week").font(.lcd(13)).foregroundStyle(Phosphor.lit)
                    Text("\(Self.tokens(week.tokens)) tokens · \(week.sessions) sessions").font(.lcd(10)).foregroundStyle(Phosphor.dim)
                } else {
                    Text("Reading…").font(.lcd(11)).foregroundStyle(Phosphor.dim)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .help(summaryHelp(usage, window: window))
            ResetCreditsBadge(credits: store.resetCredits[account.id] ?? [], provider: account.provider)
            }
            .frame(width: UsageScreen.summaryWidth, alignment: .leading)
        }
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
        if let updated = usage?.updated { lines.append("Last reading \(updated.formatted(.relative(presentation: .named)))") }
        if account.provider == .claude { lines.append("Claude reports its limits with each turn.") }
        return lines.isEmpty ? "No readings yet." : lines.joined(separator: "\n")
    }

    /// "Claude · 5H 100% left, resets 12:30" (the 5-hour window, when the row follows the weekly one).
    private func subtitle(_ usage: AccountUsage?, window: UsageSample.Window) -> String {
        var parts = [account.provider.displayName.uppercased()]
        if let plan = usage?.plan, !plan.isEmpty { parts[0] += " \(plan.uppercased())" }
        if window == .week, let five = usage?.fiveHour {
            var text = "5H \(Int((100 - five.current).rounded()))%"
            if let reset = five.resetsAt, reset > .now { text += " · \(UsageTimeline.when(reset))" }
            parts.append(text)
        } else if window == .fiveHour, usage != nil {
            parts.append("5-HOUR LIMIT")
        }
        return parts.joined(separator: " · ")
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

    var body: some View {
        Canvas { context, size in
            let count = timeline.cells.count
            let gap: CGFloat = 2
            let width = (size.width - gap * CGFloat(count - 1)) / CGFloat(count)
            let height: CGFloat = 26, top = (size.height - height) / 2
            for (i, cell) in timeline.cells.enumerated() {
                let rect = CGRect(x: CGFloat(i) * (width + gap), y: top, width: width, height: height)
                let pill = Path(roundedRect: rect, cornerRadius: 3)
                switch cell {
                case .used(let level):
                    context.fill(pill, with: .color(Phosphor.lit.opacity(Self.glow(level))))
                case .projected(let level):
                    context.fill(pill, with: .color(Phosphor.lit.opacity(Self.glow(level) * 0.75)))
                    context.stroke(pill, with: .color(Phosphor.lit.opacity(0.35)), lineWidth: 0.75)
                case .runsOut:
                    context.fill(pill, with: .color(Color.orange.opacity(0.55)))
                    let dot = Path(ellipseIn: CGRect(x: rect.midX - 4, y: rect.midY - 4, width: 8, height: 8))
                    context.fill(dot, with: .color(Color.orange))
                case .locked:
                    context.fill(pill, with: .color(Color.red.opacity(0.14)))
                    var stripes = Path()
                    var x = rect.minX - height
                    while x < rect.maxX {
                        stripes.move(to: CGPoint(x: x, y: rect.maxY))
                        stripes.addLine(to: CGPoint(x: x + height, y: rect.minY))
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
            // Markers: resets (a lit tick), early resets (a dashed tick and a star), running out (an amber dot).
            let span = UsageTimeline.span(now: now)
            let total = span.upperBound.timeIntervalSince(span.lowerBound)
            for marker in timeline.markers {
                let x = size.width * marker.at.timeIntervalSince(span.lowerBound) / total
                switch marker.kind {
                case .reset:
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: top - 4)); line.addLine(to: CGPoint(x: x, y: top + height + 4))
                    context.stroke(line, with: .color(Phosphor.lit), lineWidth: 1.5)
                    if marker.at > now {
                        context.draw(Text("RESET").font(.lcd(9)).foregroundStyle(Phosphor.lit),
                                     at: CGPoint(x: x + 4, y: top + height / 2), anchor: .leading)
                    }
                case .earlyReset:
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: top - 4)); line.addLine(to: CGPoint(x: x, y: top + height + 4))
                    context.stroke(line, with: .color(Phosphor.lit), style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
                    context.draw(Text("✦").font(.system(size: 10)).foregroundStyle(Phosphor.lit),
                                 at: CGPoint(x: x, y: top - 8))
                case .ranOut:
                    let dot = Path(ellipseIn: CGRect(x: x - 3.5, y: top + height / 2 - 3.5, width: 7, height: 7))
                    context.fill(dot, with: .color(Color.orange))
                }
            }
        }
        .overlay { hoverTargets }
    }

    /// Hover areas over the drawing: each pill's stretch and use, and each marker's event.
    private var hoverTargets: some View {
        GeometryReader { geo in
            let count = timeline.cells.count, gap: CGFloat = 2
            let width = (geo.size.width - gap * CGFloat(count - 1)) / CGFloat(count)
            let span = UsageTimeline.span(now: now)
            let total = span.upperBound.timeIntervalSince(span.lowerBound)
            ZStack(alignment: .topLeading) {
                ForEach(0..<count, id: \.self) { i in
                    // Placed by position, not offset: a tooltip keeps the area of the view's layout frame.
                    Color.clear.contentShape(.rect)
                        .frame(width: width + gap, height: geo.size.height)
                        .help(cellHelp(i))
                        .position(x: CGFloat(i) * (width + gap) + (width + gap) / 2, y: geo.size.height / 2)
                }
                ForEach(Array(timeline.markers.enumerated()), id: \.offset) { _, marker in
                    let x = geo.size.width * marker.at.timeIntervalSince(span.lowerBound) / total
                    Color.clear.contentShape(.rect)
                        .frame(width: 10, height: geo.size.height)
                        .help(markerHelp(marker))
                        .position(x: x, y: geo.size.height / 2)
                }
            }
        }
    }

    private func cellHelp(_ i: Int) -> String {
        let start = UsageTimeline.span(now: now).lowerBound.addingTimeInterval(Double(i) * UsageTimeline.hoursPerCell * 3600)
        let end = start.addingTimeInterval(UsageTimeline.hoursPerCell * 3600)
        let when = "\(start.formatted(.dateTime.weekday(.abbreviated).hour().minute()))–\(end.formatted(.dateTime.hour().minute()))"
        let what = switch timeline.cells[i] {
        case .used(let level):
            "\(windowName): up to \(Int((level * 100).rounded()))% used, \(Int(((1 - level) * 100).rounded()))% left"
        case .projected(let level):
            "\(windowName), at this pace: about \(Int((level * 100).rounded()))% used, \(Int(((1 - level) * 100).rounded()))% left"
        case .runsOut: "runs out here at this pace"
        case .locked: "locked until the reset"
        case .newWindow: "a new window: no forecast yet"
        case .noData: windowName == "No limits" ? "no limits" : "no readings"
        }
        return "\(when): \(what)"
    }

    private func markerHelp(_ marker: UsageTimeline.Marker) -> String {
        let when = marker.at.formatted(.dateTime.weekday(.wide).hour().minute())
        return switch marker.kind {
        case .reset: marker.at > now ? "\(windowName) resets \(when)" : "\(windowName) reset \(when)"
        case .earlyReset: "\(windowName) reset early, \(when): a free reset used, or one the provider gave"
        case .ranOut: "\(windowName) ran out \(when)"
        }
    }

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

private struct Legend: View {
    var body: some View {
        HStack(spacing: 18) {
            HStack(spacing: 4) {
                Text("USED").font(.lcd(10)).foregroundStyle(Phosphor.dim)
                ForEach([0.1, 0.4, 0.6, 0.9], id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2).fill(Phosphor.lit.opacity(TimelineStrip.glow(level)))
                        .frame(width: 12, height: 12)
                }
                Text("UNDER 25 · 50 · 75 · 100%").font(.lcd(10)).foregroundStyle(Phosphor.dim)
            }
            legend(Circle().fill(Color.orange).frame(width: 8, height: 8), "RUNS OUT")
            legend(RoundedRectangle(cornerRadius: 2).fill(Color.red.opacity(0.4)).frame(width: 12, height: 12), "LOCKED UNTIL RESET")
            legend(Rectangle().fill(Phosphor.lit).frame(width: 2, height: 12), "RESET")
            legend(Text("✦").font(.system(size: 10)).foregroundStyle(Phosphor.lit), "EARLY RESET")
            legend(RoundedRectangle(cornerRadius: 2).strokeBorder(Phosphor.dim, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                .frame(width: 12, height: 12), "NEW WINDOW")
            legend(Text("↺").font(.lcd(11)).foregroundStyle(Phosphor.lit), "FREE RESETS")
            Spacer(minLength: 0)
            Text("HOVER FOR DETAIL").font(.lcd(10)).foregroundStyle(Phosphor.dim.opacity(0.7))
        }
        .lineLimit(1)
    }

    private func legend(_ swatch: some View, _ label: String) -> some View {
        HStack(spacing: 5) { swatch; Text(label).font(.lcd(10)).foregroundStyle(Phosphor.dim) }
    }
}

/// Free resets on hand, as a small lit badge ("↺3"); each one and when it expires on hover.
private struct ResetCreditsBadge: View {
    var credits: [ResetCredit]
    var provider: Provider

    var body: some View {
        let available = credits.filter { $0.status == "available" }
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
        Group {
            if available.isEmpty {
                Text("↺0").foregroundStyle(Phosphor.dim.opacity(0.6))
                    .help(provider == .claude ? "Claude doesn't report free resets." : "No free resets on hand.")
            } else {
                Text("↺\(available.count)").foregroundStyle(Phosphor.lit)
                    .help((["\(available.count) free reset\(available.count == 1 ? "" : "s") on hand:"] + available.map { credit in
                        "· \(credit.title)" + (credit.expiresAt.map { ", expires \($0.formatted(.dateTime.month(.abbreviated).day()))" } ?? "")
                    }).joined(separator: "\n"))
            }
        }
        .font(.lcd(12))
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Phosphor.lit.opacity(available.isEmpty ? 0.03 : 0.1), in: .rect(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Phosphor.lit.opacity(available.isEmpty ? 0.12 : 0.35), lineWidth: 1))
        .opacity(provider == .opencode ? 0 : 1)
    }
}
