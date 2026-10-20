import AppKit
import SwiftUI

// MARK: Theme

/// Agent identity colors: shades of the radio's phosphor green, so every screen stays in one palette. Kept
/// away from the warning colors (amber, red) so an agent's color is never mistaken for a problem.
enum AgentPalette {
    static let colors: [Color] = [Phosphor.lit,
                                  Color(red: 0.45, green: 0.95, blue: 0.72),   // mint
                                  Color(red: 0.84, green: 0.96, blue: 0.38),   // lime
                                  Color(red: 0.30, green: 0.80, blue: 0.56),   // sea
                                  Color(red: 0.68, green: 0.76, blue: 0.38),   // olive
                                  Color(red: 0.58, green: 0.72, blue: 0.58)]   // sage
    static let names = ["Phosphor", "Mint", "Lime", "Sea", "Olive", "Sage"]
    static var count: Int { colors.count }
}

extension AgentConfig {
    var color: Color { AgentPalette.colors[(colorIndex ?? 0) % AgentPalette.count] }
    var initial: String { String(name.prefix(1)).uppercased() }
}

extension AgentStatus {
    var color: Color {
        switch self {
        // As the cards' LEDs: lit green working, amber needs the Chief, red a problem (a limit included).
        case .idle: .secondary
        case .working: Phosphor.lit
        case .needsYou: .orange
        case .done: Phosphor.accent
        case .error: .red
        case .rateLimited: .red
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

    // Phosphor greens.
    private static let bright = NSColor(red: 0.62, green: 1.0, blue: 0.42, alpha: 1)
    private static let mint = NSColor(red: 0.35, green: 0.9, blue: 0.62, alpha: 1)
    private static let deep = NSColor(red: 0.2, green: 0.6, blue: 0.26, alpha: 1)
    private static let lobes = [
        Lobe(color: bright, width: 0.6, height: 1, from: 0.38, to: 0.26, breathe: (0.75, 1)),
        Lobe(color: mint, width: 0.5, height: 1.15, from: 0.44, to: 0.56, breathe: (1.05, 0.8)),
        Lobe(color: deep, width: 0.55, height: 0.9, from: 0.76, to: 0.64, breathe: (0.8, 1.05)),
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
        rim.colors = [NSColor.clear, Self.bright, Self.mint, Self.deep, NSColor.clear].map(\.cgColor)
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

// MARK: Link button

/// A text button in the accent green. macOS's own link style ignores the app's tint and stays system blue.
struct PhosphorLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Phosphor.accent)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(.rect)
    }
}

extension ButtonStyle where Self == PhosphorLinkStyle {
    static var phosphorLink: PhosphorLinkStyle { PhosphorLinkStyle() }
}

// MARK: Action button

/// A button for what to do next (Continue in a New Thread): green on a faint green panel, brighter on hover,
/// pressed in on click. `large` for the conversation's bars, small for a card's footer.
struct PhosphorActionStyle: ButtonStyle {
    var large = false

    func makeBody(configuration: Configuration) -> some View {
        ActionBody(configuration: configuration, large: large)
    }

    private struct ActionBody: View {
        var configuration: ButtonStyleConfiguration
        var large: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            let lit = hovering && enabled
            let shape = RoundedRectangle(cornerRadius: large ? 8 : 6)
            configuration.label
                .font(large ? .callout.weight(.medium) : .caption.weight(.medium))
                .foregroundStyle(Phosphor.accent.opacity(enabled ? (lit ? 1 : 0.85) : 0.4))
                .padding(.horizontal, large ? 12 : 8)
                .padding(.vertical, large ? 6 : 3)
                .background(Phosphor.accent.opacity(configuration.isPressed ? 0.26 : lit ? 0.18 : 0.08), in: shape)
                .overlay(shape.strokeBorder(Phosphor.accent.opacity(lit ? 0.5 : 0.2), lineWidth: 1))
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .contentShape(shape)
                .trackingHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: lit)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}
