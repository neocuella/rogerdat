import SwiftUI

// MARK: Theme

/// Agent identity colors. Kept away from the status colors (orange, purple, red, green, gray)
/// so an agent's color is never mistaken for a status.
enum AgentPalette {
    static let colors: [Color] = [.blue, .teal, .indigo, .cyan, .mint,
                                  Color(red: 0.42, green: 0.50, blue: 0.62)]
    static let names = ["Blue", "Teal", "Indigo", "Cyan", "Mint", "Slate"]
    static var count: Int { colors.count }
}

extension AgentConfig {
    var color: Color { AgentPalette.colors[(colorIndex ?? 0) % AgentPalette.count] }
    var initial: String { String(name.prefix(1)).uppercased() }
}

extension AgentStatus {
    var color: Color {
        switch self {
        case .idle: .secondary
        case .working: .blue
        case .needsYou: .orange
        case .done: .green
        case .error: .red
        case .rateLimited: .purple
        case .interrupted: .gray
        }
    }
}

// MARK: Avatar with status ring

/// The agent's "seat": a colored disc with its initial, wrapped in a ring that shows status.
/// Working spins in the agent's color, needs-you pulses orange, done is solid green.
struct AgentAvatar: View {
    @Environment(AppStore.self) private var store
    var agent: AgentConfig
    var status: AgentStatus
    var size: CGFloat = 28
    /// Off for static surfaces (Activity), where the sidebar already shows live state.
    var showsRing = true
    /// Corner provider badge. Small avatars (bench pills) show the provider inline instead.
    var showsProvider = true

    var body: some View {
        let ringWidth = max(2, size * 0.07)
        let account = store.account(agent.accountID)
        ZStack {
            Circle()
                .fill(agent.color.gradient)
                .padding(showsRing ? ringWidth * 2 : 0)
            Text(agent.initial)
                .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            if showsRing { StatusRing(status: status, tint: agent.color, lineWidth: ringWidth) }
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) {
            if showsProvider, let provider = account?.provider {
                ProviderBadge(provider: provider, size: max(14, size * 0.5))
            }
        }
        .help(account.map { "\($0.provider.displayName) · \($0.label)" } ?? "")
    }
}

private struct StatusRing: View {
    var status: AgentStatus
    var tint: Color
    var lineWidth: CGFloat

    var body: some View {
        switch status {
        case .working:
            TimelineView(.animation) { context in
                let angle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6 * 360
                Circle()
                    .stroke(AngularGradient(colors: [tint.opacity(0), tint], center: .center),
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(angle))
            }
        case .needsYou:
            Circle()
                .stroke(Color.orange, lineWidth: lineWidth)
                .phaseAnimator([1.0, 0.35]) { ring, opacity in ring.opacity(opacity) }
                    animation: { _ in .easeInOut(duration: 0.9) }
        case .idle:
            Circle().stroke(Color.secondary.opacity(0.25), lineWidth: lineWidth)
        default:
            Circle().stroke(status.color, lineWidth: lineWidth)
        }
    }
}

/// Which CLI an agent runs on, as a small neutral disc on the avatar's corner.
/// Neutral on purpose: brand colors would collide with status colors (Claude's orange vs "needs you").
struct ProviderBadge: View {
    var provider: Provider
    var size: CGFloat

    var body: some View {
        Image(systemName: provider.symbol)
            .font(.system(size: size * 0.58, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Color(white: 0.16)))
            .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: max(1, size * 0.12)))
            .offset(x: size * 0.22, y: size * 0.22)
    }
}

// MARK: Status chip

/// Small tinted glass capsule: "Working · 2:14", "Needs you", "Done".
struct StatusChip: View {
    var runtime: AgentRuntime
    /// The agent's color, used while working (matching its spinning ring).
    var tint: Color

    var body: some View {
        let dot = runtime.status == .working ? tint : runtime.status.color
        HStack(spacing: 6) {
            Circle().fill(dot).frame(width: 6, height: 6)
            Text(label).lineLimit(1).truncationMode(.tail).frame(maxWidth: 200, alignment: .leading)
            if runtime.status == .working { ElapsedText(since: runtime.turnStartedAt) }
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .glassEffect(.regular.tint(runtime.status.needsAttention ? runtime.status.color.opacity(0.18) : .clear), in: .capsule)
    }

    private var label: String {
        switch runtime.status {
        case .working: runtime.currentStep.nonEmpty ?? "Working"
        case .idle: "Idle"
        default: runtime.statusNote.nonEmpty ?? runtime.status.label
        }
    }
}

struct ElapsedText: View {
    var since: Date?

    var body: some View {
        if let since {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(Duration.seconds(max(0, context.date.timeIntervalSince(since)).rounded())
                    .formatted(.time(pattern: .minuteSecond)))
                    .monospacedDigit()
            }
        }
    }
}

// MARK: Agent row

/// One-line agent summary used in the sidebar and the menu bar.
struct AgentRow: View {
    @Environment(AppStore.self) private var store
    var agent: AgentConfig

    var body: some View {
        let rt = store.runtime(for: agent.id)
        HStack(spacing: 10) {
            AgentAvatar(agent: agent, status: rt.status, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(agent.name)
                    .font(.body.weight(.medium))
                    .fontDesign(.rounded)
                Text(subtitle(rt))
                    .font(.caption)
                    .foregroundStyle(rt.status.needsAttention ? rt.status.color : .secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if rt.status == .working {
                ElapsedText(since: rt.turnStartedAt)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func subtitle(_ rt: AgentRuntime) -> String {
        switch rt.status {
        case .working: rt.currentStep
        case .idle: agent.role.nonEmpty ?? (store.account(agent.accountID)?.label ?? "")
        default: rt.statusNote.nonEmpty ?? rt.status.label
        }
    }
}
