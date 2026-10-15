import AppKit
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

// MARK: Status dot

/// An agent's live state as one small dot: gray idle, its color pulsing while working,
/// orange pulsing when it needs the Chief, the status color otherwise.
struct StatusDot: View {
    var status: AgentStatus
    var tint: Color
    var size: CGFloat = 7

    var body: some View {
        let color = status == .working ? tint : (status == .idle ? Color.secondary.opacity(0.45) : status.color)
        // The pulse is a Core Animation loop: a SwiftUI repeating animation redrew every frame (several dots
        // while agents work cost about a quarter of the app's CPU).
        PulsingDot(color: NSColor(color), pulsing: status == .working || status == .needsYou)
            .frame(width: size, height: size)
    }
}

private struct PulsingDot: NSViewRepresentable {
    var color: NSColor
    var pulsing: Bool

    func makeNSView(context: Context) -> PulsingDotView { PulsingDotView() }
    func updateNSView(_ view: PulsingDotView, context: Context) { view.set(color: color, pulsing: pulsing) }
}

final class PulsingDotView: NSView {
    private let dot = CALayer()
    private var current: (NSColor, Bool)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(dot)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        dot.frame = bounds
        dot.cornerRadius = bounds.width / 2
    }

    func set(color: NSColor, pulsing: Bool) {
        if let current, current.0 == color, current.1 == pulsing { return }
        current = (color, pulsing)
        // Resolve dynamic colors (light/dark) for the layer.
        var cg = color.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { cg = color.cgColor }
        dot.backgroundColor = cg
        dot.removeAnimation(forKey: "pulse")
        guard pulsing else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.3
        pulse.duration = 0.8
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        dot.add(pulse, forKey: "pulse")
    }
}

// MARK: Account pill

/// Which subscription an agent runs on: "Codex rick@garageexit.com" in a small capsule.
/// The email fades out at the pill's edge: the start is enough to tell accounts apart.
struct AccountPill: View {
    /// Shared with the gauges beside it, so the header's capsules line up.
    static let height: CGFloat = 18
    @Environment(AppStore.self) private var store
    var accountID: UUID
    var maxEmailWidth: CGFloat = 78

    var body: some View {
        if let account = store.account(accountID) {
            HStack(spacing: 4) {
                Text(account.provider.displayName).fontWeight(.semibold).foregroundStyle(.secondary)
                if account.label.contains("@") {
                    FadingText(text: account.label, maxWidth: maxEmailWidth).foregroundStyle(.tertiary)
                }
            }
            .font(.system(size: 10.5, design: .rounded))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: Self.height)
            .background(Color.secondary.opacity(0.12), in: .capsule)
            .fixedSize()
            .help("\(account.provider.displayName) · \(account.label)")
        }
    }
}

/// Text cut at a width with a soft fade instead of an ellipsis.
struct FadingText: View {
    var text: String
    var maxWidth: CGFloat

    var body: some View {
        Text(text)
            .fixedSize()
            .frame(maxWidth: maxWidth, alignment: .leading)
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0.6), .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .clipped()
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
        HStack(spacing: 8) {
            StatusDot(status: rt.status, tint: agent.color)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(agent.name)
                        .font(.body.weight(.medium))
                        .fontDesign(.rounded)
                        .lineLimit(1)
                        .fixedSize()
                    AccountPill(accountID: agent.accountID, maxEmailWidth: 46)
                }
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
        // What the thread is about, as the CLI named it; the focus until it has a name.
        case .idle: agent.threadTitle.nonEmpty ?? agent.role.nonEmpty ?? "New thread"
        default: rt.statusNote.nonEmpty ?? rt.status.label
        }
    }
}

// MARK: Card glow

/// While an agent works: soft color rising from the card's bottom edge, like a voice glow.
/// Three gradient lobes sway and breathe on slow, offset loops, with a faint lit rim along the
/// bottom. Built from Core Animation layers, whose loops run in the window server: the app does
/// no per-frame work, so many cards can glow at once.
struct CardGlow: View {
    var active: Bool
    var cornerRadius: CGFloat
    /// How far the color rises; nil uses 45% of the view, up to 150 pt.
    var reach: CGFloat? = nil
    /// Rise and fall with the microphone level instead of breathing on its own.
    var followsVoice = false

    var body: some View {
        ZStack {
            if active {
                GlowLayers(reach: reach, followsVoice: followsVoice)
                    .id(followsVoice)
                    .transition(.opacity.animation(.easeInOut(duration: 0.8)))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .allowsHitTesting(false)
    }
}

private struct GlowLayers: NSViewRepresentable {
    var reach: CGFloat?
    var followsVoice: Bool

    func makeNSView(context: Context) -> GlowLayerView {
        let view = GlowLayerView()
        view.reach = reach
        view.followsVoice = followsVoice
        return view
    }
    func updateNSView(_ view: GlowLayerView, context: Context) {}
}

final class GlowLayerView: NSView {
    private struct Lobe {
        var color: NSColor
        /// Width and height as shares of the card width and of the glow height.
        var width: CGFloat, height: CGFloat
        /// Horizontal sway between two centers, as shares of the card width.
        var from: CGFloat, to: CGFloat
        var breathe: (CGFloat, CGFloat)
    }

    private static let violet = NSColor(red: 0.62, green: 0.38, blue: 1, alpha: 1)
    private static let teal = NSColor(red: 0.2, green: 0.78, blue: 0.82, alpha: 1)
    private static let blue = NSColor(red: 0.3, green: 0.5, blue: 1, alpha: 1)
    private static let lobes = [
        Lobe(color: violet, width: 0.6, height: 1, from: 0.38, to: 0.26, breathe: (0.75, 1)),
        Lobe(color: teal, width: 0.5, height: 1.15, from: 0.44, to: 0.56, breathe: (1.05, 0.8)),
        Lobe(color: blue, width: 0.55, height: 0.9, from: 0.76, to: 0.64, breathe: (0.8, 1.05)),
    ]

    private var builtSize: CGSize = .zero
    var reach: CGFloat?
    var followsVoice = false
    private var levelTimer: Timer?
    private var smoothed: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        guard bounds.size != builtSize, bounds.width > 0, bounds.height > 0 else { return }
        builtSize = bounds.size
        build()
    }

    /// Rebuilt only when the card's size changes; the loops themselves never touch the app again.
    private func build() {
        guard let root = layer else { return }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        let w = bounds.width
        let h = reach ?? min(150, bounds.height * 0.45)

        for lobe in Self.lobes {
            let gradient = CAGradientLayer()
            gradient.type = .radial
            // Stronger when it follows a voice: it's small and has to read at a glance.
            let alpha: CGFloat = followsVoice ? 0.6 : 0.38
            gradient.colors = [lobe.color.withAlphaComponent(alpha).cgColor,
                               lobe.color.withAlphaComponent(alpha / 3).cgColor,
                               lobe.color.withAlphaComponent(0).cgColor]
            gradient.locations = [0, 0.5, 1]
            gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 1)
            let height = h * lobe.height
            // Centered on the bottom edge (y = 0 in this unflipped view), so only the top half shows.
            gradient.bounds = CGRect(x: 0, y: 0, width: w * lobe.width, height: height * 2)
            gradient.position = CGPoint(x: w * lobe.from, y: 0)
            root.addSublayer(gradient)
            gradient.add(Self.loop("position.x", from: w * lobe.from, to: w * lobe.to, duration: 7), forKey: "sway")
            if followsVoice {
                gradient.transform = CATransform3DMakeScale(1, 0.2, 1)
            } else {
                gradient.add(Self.loop("transform.scale.y", from: lobe.breathe.0, to: lobe.breathe.1, duration: 4.3),
                             forKey: "breathe")
            }
        }

        let rim = CAGradientLayer()
        rim.colors = [NSColor.clear, Self.violet, Self.teal, Self.blue, NSColor.clear].map(\.cgColor)
        rim.startPoint = CGPoint(x: 0, y: 0.5)
        rim.endPoint = CGPoint(x: 1, y: 0.5)
        rim.opacity = 0.8
        rim.bounds = CGRect(x: 0, y: 0, width: w * 0.8, height: 1.5)
        rim.position = CGPoint(x: w * 0.5, y: 0.75)
        root.addSublayer(rim)
        rim.add(Self.loop("position.x", from: w * 0.45, to: w * 0.55, duration: 7), forKey: "sway")
    }

    // MARK: Voice

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        levelTimer?.invalidate()
        levelTimer = nil
        guard followsVoice, window != nil else { return }
        // The mic level 15 times a second; Core Animation eases between samples.
        levelTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyLevel() }
        }
    }

    private func applyLevel() {
        let raw = CGFloat(min(1, SpeechListener.level.value * 8))
        // Rise fast, fall slowly, like a meter.
        smoothed += (raw - smoothed) * (raw > smoothed ? 0.6 : 0.2)
        CATransaction.begin()
        CATransaction.setAnimationDuration(1.0 / 15)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
        for (i, lobe) in (layer?.sublayers ?? []).filter({ ($0 as? CAGradientLayer)?.type == .radial }).enumerated() {
            // Each lobe answers a little differently, so it moves like a voice, not a bar.
            lobe.transform = CATransform3DMakeScale(1, 0.2 + smoothed * (0.9 + 0.3 * CGFloat(i % 2)), 1)
        }
        CATransaction.commit()
    }

    private static func loop(_ keyPath: String, from: CGFloat, to: CGFloat, duration: Double) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.autoreverses = true
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        return animation
    }
}
