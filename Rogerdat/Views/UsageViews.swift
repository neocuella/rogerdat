import SwiftUI

/// Gray until a limit gets close: orange from 80%, red from 95%.
private func usageColor(_ percent: Double) -> Color {
    percent >= 95 ? .red : percent >= 80 ? .orange : .secondary
}

/// Two tiny bars for a subscription's 5-hour and weekly limits. Hover for numbers and reset times.
struct UsageMeter: View {
    @Environment(AppStore.self) private var store
    var accountID: UUID
    var compact = true

    var body: some View {
        if let usage = store.usage[accountID], usage.fiveHour != nil || usage.week != nil {
            HStack(spacing: compact ? 6 : 14) {
                if let five = usage.fiveHour { bar("5h", five) }
                if let week = usage.week { bar("7d", week) }
            }
            .fixedSize()
            .help(Self.describe(usage))
        }
    }

    private func bar(_ label: String, _ window: UsageWindow) -> some View {
        let pct = window.current
        let width: CGFloat = compact ? 30 : 90
        return HStack(spacing: 3) {
            Text(label)
                .font(.system(size: compact ? 10 : 11, weight: .semibold, design: .rounded))
                .foregroundStyle(pct >= 80 ? usageColor(pct) : Color.secondary)
                .fixedSize()
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.32))
                Capsule().fill(pct >= 80 ? usageColor(pct) : Color.primary.opacity(0.75))
                    .frame(width: max(3, width * pct / 100))
            }
            .frame(width: width, height: compact ? 4 : 5)
            if !compact {
                Text("\(Int(pct))%").font(.caption.monospacedDigit()).foregroundStyle(usageColor(pct))
                    .fixedSize()
            }
        }
    }

    static func describe(_ usage: AccountUsage) -> String {
        func line(_ name: String, _ w: UsageWindow?) -> String? {
            guard let w else { return nil }
            var s = "\(name): \(Int(w.current))% used"
            if let reset = w.resetsAt, reset > .now {
                s += reset.timeIntervalSinceNow < 86_400
                    ? ", resets \(reset.formatted(date: .omitted, time: .shortened))"
                    : ", resets \(reset.formatted(.dateTime.weekday(.wide).hour().minute()))"
            }
            return s
        }
        var lines = [line("5-hour limit", usage.fiveHour), line("Weekly limit", usage.week)].compactMap { $0 }
        lines.append("As of \(usage.updated.formatted(.relative(presentation: .named)))")
        return lines.joined(separator: "\n")
    }
}

/// The hairline under a card's header, filling as the thread's context window fills.
struct ContextBar: View {
    var context: ContextUsage?
    var tint: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.secondary.opacity(0.15))
                if let context {
                    Rectangle()
                        .fill(context.fraction >= 0.85 ? Color.orange : tint.opacity(0.75))
                        .frame(width: geo.size.width * context.fraction)
                }
            }
        }
        .frame(height: 2)
        .help(context.map(Self.describe) ?? "Context use appears after the first reply")
        .animation(.smooth, value: context?.used)
    }

    static func describe(_ c: ContextUsage) -> String {
        func k(_ n: Int) -> String { n >= 1000 ? "\(n / 1000)k" : "\(n)" }
        return "Context: \(k(c.used)) of \(k(c.window)) tokens (\(Int(c.fraction * 100))%)"
            + (c.fraction >= 0.85 ? "\nNearly full. The CLI will compact or summarize soon." : "")
    }
}
