import AppKit
import CoreText
import QuartzCore
import SwiftUI

// The walkie-talkie details: a rubber console with a speaker grille, a backlit LCD, a push-to-talk
// button and status LEDs. Only Dispatch's surfaces and small card details use them; the rest of the
// app stays plain. Everything is drawn statically or animated by Core Animation, so it costs no
// per-frame work in the app.

// MARK: Palette and type

enum Phosphor {
    /// Lit LCD text and the talk ring: the green of a backlit radio screen.
    static let lit = Color(red: 0.62, green: 1.0, blue: 0.42)
    /// The app's accent (links, selections, prominent buttons): phosphor, a step deeper so white text on it reads.
    static let accent = Color(red: 0.36, green: 0.72, blue: 0.24)
    /// Unlit segments and placeholder text.
    static let dim = Color(red: 0.33, green: 0.52, blue: 0.25)
    /// The screen itself, off and on.
    static let screenOff = Color(red: 0.035, green: 0.06, blue: 0.035)
    static let screenOn = Color(red: 0.06, green: 0.13, blue: 0.05)
    static let rubber = Color(white: 0.085)
}

enum HardwareFont {
    static let name = "Departure Mono"

    /// Registers the bundled LCD font (SIL Open Font License, see Resources/Fonts).
    static func register() {
        guard let url = Bundle.main.url(forResource: "DepartureMono-Regular", withExtension: "otf") else { return }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }
}

extension Font {
    static func lcd(_ size: CGFloat) -> Font { .custom(HardwareFont.name, size: size) }
}

// MARK: Surfaces

/// A speaker-grille dot pattern, drawn once per size.
struct GrilleTexture: View {
    var spacing: CGFloat = 6
    var dot: CGFloat = 2.2

    var body: some View {
        Canvas { context, size in
            var holes = Path()
            var row = 0
            var y = spacing / 2
            while y < size.height {
                var x = spacing / 2 + (row.isMultiple(of: 2) ? 0 : spacing / 2)
                while x < size.width {
                    holes.addEllipse(in: CGRect(x: x - dot / 2, y: y - dot / 2, width: dot, height: dot))
                    x += spacing
                }
                y += spacing * 0.87
                row += 1
            }
            // A hole reads as a dark pit with a faint lit lower lip.
            context.fill(holes, with: .color(.black.opacity(0.75)))
            context.translateBy(x: 0, y: 0.6)
            context.stroke(holes, with: .color(.white.opacity(0.05)), lineWidth: 0.5)
        }
        .drawingGroup()
        .allowsHitTesting(false)
    }
}

/// Matte black rubber with a soft sheen toward the top.
struct RubberSurface: View {
    var body: some View {
        LinearGradient(colors: [Color(white: 0.13), Phosphor.rubber, Color(white: 0.06)],
                       startPoint: .top, endPoint: .bottom)
    }
}

// MARK: LED

/// A small domed status light. Working blinks green like a radio's transmit light, needing the Chief is
/// steady amber, problems are red, idle is dark glass. The blink is a Core Animation loop.
struct StatusLED: View {
    var status: AgentStatus
    var size: CGFloat = 9

    var body: some View {
        LEDLayer(color: Self.color(status), blinking: status == .working)
            .frame(width: size, height: size)
            .help(status.label)
    }

    static func color(_ status: AgentStatus) -> NSColor? {
        switch status {
        case .working: NSColor(Phosphor.lit)
        case .needsYou: .systemOrange
        case .error, .rateLimited: .systemRed
        case .idle, .done, .interrupted: nil
        }
    }
}

struct LEDLayer: NSViewRepresentable {
    var color: NSColor?
    var blinking: Bool

    func makeNSView(context: Context) -> LEDView { LEDView() }
    func updateNSView(_ view: LEDView, context: Context) { view.set(color: color, blinking: blinking) }
}

final class LEDView: NSView {
    private let lens = CAGradientLayer()
    private let shine = CALayer()
    private var current: (NSColor?, Bool)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        lens.type = .radial
        lens.startPoint = CGPoint(x: 0.5, y: 0.6)
        lens.endPoint = CGPoint(x: 1.1, y: 0.0)
        lens.borderWidth = 0.5
        lens.borderColor = NSColor.black.withAlphaComponent(0.6).cgColor
        layer?.addSublayer(lens)
        shine.backgroundColor = NSColor.white.withAlphaComponent(0.55).cgColor
        layer?.addSublayer(shine)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        lens.frame = bounds
        lens.cornerRadius = bounds.width / 2
        let s = bounds.width * 0.3
        shine.frame = CGRect(x: bounds.width * 0.24, y: bounds.height * 0.52, width: s, height: s * 0.7)
        shine.cornerRadius = s / 2
    }

    func set(color: NSColor?, blinking: Bool) {
        if let current, current.0 == color, current.1 == blinking { return }
        current = (color, blinking)
        lens.removeAnimation(forKey: "blink")
        if let color {
            lens.colors = [color.blended(withFraction: 0.35, of: .white)!.cgColor, color.cgColor,
                           color.blended(withFraction: 0.45, of: .black)!.cgColor]
            lens.shadowColor = color.cgColor
            lens.shadowRadius = 4
            lens.shadowOpacity = 0.9
            lens.shadowOffset = .zero
            shine.opacity = 0.7
        } else {
            // Off: dark glass, just the reflection.
            lens.colors = [NSColor(white: 0.28, alpha: 1).cgColor, NSColor(white: 0.12, alpha: 1).cgColor,
                           NSColor(white: 0.05, alpha: 1).cgColor]
            lens.shadowOpacity = 0
            shine.opacity = 0.25
        }
        if blinking {
            let blink = CAKeyframeAnimation(keyPath: "opacity")
            blink.values = [1, 1, 0.25, 1]
            blink.keyTimes = [0, 0.55, 0.75, 1]
            blink.duration = 1.4
            blink.repeatCount = .infinity
            lens.add(blink, forKey: "blink")
        }
    }
}

// MARK: LCD

/// A tiny backlit screen for a short reading, like a radio's channel display. Lit while `on`.
struct LCDChip<Content: View>: View {
    var on: Bool
    @ViewBuilder var content: Content

    var body: some View {
        content
            .font(.lcd(12))
            .monospacedDigit()
            .foregroundStyle(on ? Phosphor.lit : Phosphor.dim)
            .shadow(color: on ? Phosphor.lit.opacity(0.55) : .clear, radius: 3)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(on ? Phosphor.screenOn : Phosphor.screenOff, in: .rect(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.black.opacity(0.7), lineWidth: 1))
    }
}

/// Elapsed time as LCD digits ("01:38"), ticking once a second.
struct LCDTimer: View {
    var since: Date?
    var on: Bool

    var body: some View {
        LCDChip(on: on) {
            if let since, on {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(Self.format(context.date.timeIntervalSince(since)))
                }
            } else {
                Text("--:--")
            }
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }
}

// MARK: Push to talk

/// The round rubber talk button. Hold it to talk to Dispatch, like holding Right Option.
/// It sinks when pressed, its ring lights green while Dispatch listens, and the trackpad taps.
/// With `send` set (something typed on the LCD), it becomes the send key: arrow icon, a click sends.
struct PushToTalkButton: View {
    @Environment(VoiceController.self) private var voice
    var size: CGFloat = 52
    var send: (() -> Void)? = nil
    /// Shared with the console, so its screen can say what the button does.
    @Binding var hovering: Bool
    @State private var pressed = false

    var body: some View {
        let live = (voice.overlayVisible && voice.phase == .listening) || send != nil
        let recording = voice.overlayVisible && voice.phase == .listening
        let lifted = hovering && !pressed
        let outer = RoundedRectangle(cornerRadius: size * 0.24)
        let key = RoundedRectangle(cornerRadius: size * 0.17)
        ZStack {
            // The housing it sits in: dark metal, light catching its top edge.
            outer.fill(LinearGradient(colors: [Color(white: 0.26), Color(white: 0.08)], startPoint: .top, endPoint: .bottom))
            outer.strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .black.opacity(0.6)],
                                              startPoint: .top, endPoint: .bottom), lineWidth: 1)
            // The green halo, as before: lit while listening or ready to send, faint on hover.
            outer.strokeBorder(live ? Phosphor.lit : (lifted ? Phosphor.dim : .clear), lineWidth: 2)
                .shadow(color: live ? Phosphor.lit.opacity(0.8) : (lifted ? Phosphor.lit.opacity(0.35) : .clear), radius: 6)
                .padding(1)
            // The key: a square cap with a strong bevel (lit top edge, dark bottom edge), sinking when pressed.
            key.fill(LinearGradient(colors: [Color(white: pressed ? 0.12 : (lifted ? 0.27 : 0.22)), Color(white: pressed ? 0.09 : 0.11)],
                                    startPoint: .top, endPoint: .bottom))
                .overlay(key.strokeBorder(LinearGradient(colors: [.white.opacity(pressed ? 0.05 : 0.22), .clear, .black.opacity(0.7)],
                                                          startPoint: .top, endPoint: .bottom), lineWidth: 1.5))
                .overlay(key.inset(by: 3).strokeBorder(Color.black.opacity(0.25), lineWidth: 1))
                .padding(size * 0.13)
                .shadow(color: .black.opacity(pressed ? 0.2 : 0.75), radius: pressed ? 1 : (lifted ? 4 : 2.5),
                        y: pressed ? 0 : (lifted ? 3 : 2))
                .offset(y: pressed ? 1 : (lifted ? -0.5 : 0))
            // While listening it becomes the stop-and-send key.
            Image(systemName: send != nil ? "arrow.up" : (recording ? "stop.fill" : "mic.fill"))
                .font(.system(size: size * 0.24, weight: .semibold))
                // A faint top-to-bottom gradient for depth.
                .foregroundStyle(LinearGradient(colors: live ? [Phosphor.lit, Phosphor.lit.opacity(0.78)]
                                                       : [Color(white: lifted ? 0.76 : 0.47), Color(white: lifted ? 0.62 : 0.36)],
                                                startPoint: .top, endPoint: .bottom))
                // Pressed into the cap: a dark edge above, a lit one below.
                .shadow(color: .black.opacity(0.7), radius: 0, y: -0.8)
                .shadow(color: .white.opacity(0.12), radius: 0, y: 0.8)
                .offset(y: pressed ? 1 : (lifted ? -0.5 : 0))
        }
        .frame(width: size, height: size)
        .contentShape(.rect(cornerRadius: size * 0.24))
        .onHover { inside in
            hovering = inside
            if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        .animation(.smooth(duration: 0.15), value: hovering)
        // Click to start talking, click again to send (Right Option is the press-and-hold way).
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !pressed else { return }
                pressed = true
                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            }
            .onEnded { _ in
                pressed = false
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                if let send { send() } else { voice.toggleTalk() }
            })
        .animation(.easeOut(duration: 0.08), value: pressed)
        .animation(.smooth(duration: 0.2), value: live)
        .animation(.smooth(duration: 0.2), value: send == nil)
        .help(send != nil ? "Send (Return)"
              : live ? "Click to send what you said" : "Click to talk, click again to send (or hold Right Option)")
        .accessibilityLabel(send == nil ? "Push to talk" : "Send")
    }
}

// MARK: Console

/// The Agent Board's bottom: a rubber console with a speaker grille, a backlit LCD for typing to
/// Dispatch (and showing what it hears and says), and the push-to-talk button. With `agentID`
/// (an expanded card), typing goes to that agent instead; the talk button is always Dispatch.
struct DispatchConsole: View {
    @Environment(AppStore.self) private var store
    @Environment(VoiceController.self) private var voice
    var agentID: UUID? = nil
    /// Debug: ROGERDAT_DEMO_TYPED=<text> starts with that typed, for screenshots.
    @State private var text = ProcessInfo.processInfo.environment["ROGERDAT_DEMO_TYPED"] ?? ""
    @State private var feedback = ""
    /// Debug: ROGERDAT_DEMO_HOVER=1 starts with the talk button hovered, for screenshots.
    @State private var buttonHovered = ProcessInfo.processInfo.environment["ROGERDAT_DEMO_HOVER"] != nil
    /// Where the invisible field says the text, cursor and selection are.
    @State private var field = LCDFieldState()
    private var focused: Bool { field.focused }
    @State private var screenWidth: CGFloat = 600
    /// The tube's turn-on sweep, 0 to 1.
    @State private var power: Double = 1
    /// Bumped when a card is selected, so the cursor lands in the console ready to type.
    @State private var focusToken = 0

    private var voiceMode: Bool { voice.overlayVisible && voice.inApp }
    private var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// Something typed and Dispatch isn't on the radio: the big button sends it.
    private var sendAction: (() -> Void)? {
        guard hasText, !voiceMode else { return nil }
        return { submit() }
    }

    var body: some View {
        HStack(spacing: 14) {
            // The console keeps one height; a taller screen (long text) rises out of it over the cards,
            // so nothing above has to move or redraw.
            Color.clear.frame(height: 40).frame(maxWidth: 760)
                .overlay(alignment: .bottom) { screen }
                .zIndex(1)
            // One button: hold to talk, or send what's typed.
            PushToTalkButton(send: sendAction, hovering: $buttonHovered)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background {
            // Same width and top corners as the cards above; square at the bottom, where it meets the window edge.
            let shape = UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14)
            ZStack {
                RubberSurface()
                GrilleTexture().opacity(0.9)
            }
            .clipShape(shape)
            // The top edge: a lit lip, as if molded.
            .overlay {
                shape.stroke(Color.white.opacity(0.13), lineWidth: 1)
                    .mask(LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.35)))
            }
            .shadow(color: .black.opacity(0.35), radius: 8, y: -2)
        }
        .padding(.horizontal, 16)
        .environment(\.colorScheme, .dark)
        .task { await demoGrow() }
        .onAppear { voice.barsOnScreen += 1 }
        .onChange(of: store.selectedSlot) { if agentID == nil, store.selectedSlot != nil { focusToken += 1 } }
        .onChange(of: store.selectedAgentID) { if agentID == nil, store.selectedAgentID != nil { focusToken += 1 } }
        .onDisappear { voice.barsOnScreen -= 1 }
    }

    /// The recessed screen: dark when idle, backlit green when typing or when Dispatch is on, drawn
    /// through the CRT shader. The text field on top is invisible: it takes the typing, and the screen
    /// shows it (a shader can't draw over an AppKit text field).
    private static let lineHeight: CGFloat = 20

    /// Debug: ROGERDAT_DEMO_GROW=1 steps the typed text through one, two and three lines, to watch the screen grow.
    private func demoGrow() async {
        #if DEBUG
        guard ProcessInfo.processInfo.environment["ROGERDAT_DEMO_GROW"] != nil else { return }
        let words = "Rick, I need you to go through every public route in the API, check the rate limiter on each one, make sure the limits match what we agreed with the client last week, and then write a short report"
        let steps = [String(words.prefix(40)), String(words.prefix(110)), words]
        try? await Task.sleep(for: .seconds(3))
        while !Task.isCancelled {
            for step in steps + steps.reversed().dropFirst() {
                text = step
                try? await Task.sleep(for: .seconds(1.2))
            }
        }
        #endif
    }
    /// The screen grows to this many lines of text, then scrolls.
    private static let maxLines = 3
    /// Space above the first typed line: a bit under half the spare height, because the pixel font's
    /// letters sit low in their line, so the text reads centered.
    private static let textTop: CGFloat = 1

    /// How many lines the screen shows now: the typed text's, or a long voice transcript's.
    private var visibleLines: Int {
        if voiceMode {
            // The words on screen at the LCD font's width; the level bars and margins take ~70 pt.
            let words = voice.phase == .replying ? voice.reply : voice.heard
            let perLine = max(10, Int((screenWidth - 70) / max(field.charWidth, 1)))
            return min(Self.maxLines, max(1, Int((Double(words.count) / Double(perLine)).rounded(.up))))
        }
        let lines = Int((field.contentHeight / Self.lineHeight).rounded())
        return min(Self.maxLines, max(1, hasText ? lines : 1))
    }

    private var screen: some View {
        // Backlit as soon as the screen is in use; the glow (bloom, soft shadow) only once there's something
        // real on it, so the dim placeholder stays crisp.
        let lit = focused || voiceMode || !feedback.isEmpty
        let glow = hasText || voiceMode || !feedback.isEmpty
        let talking = voiceMode && voice.phase == .replying
        let height = CGFloat(visibleLines - 1) * Self.lineHeight + 40
        return ZStack(alignment: .topLeading) {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !talking)) { timeline in
                display(lit: lit, glow: glow)
                    .modifier(CRTEffect(lit: glow ? 1 : 0, power: power, flicker: talking ? 1 : 0,
                                        time: timeline.date.timeIntervalSinceReferenceDate
                                            .truncatingRemainder(dividingBy: 1000)))
            }
            if !voiceMode && feedback.isEmpty {
                LCDTextField(text: $text, state: $field,
                             font: NSFont(name: HardwareFont.name, size: 14) ?? .monospacedSystemFont(ofSize: 14, weight: .regular),
                             lineHeight: Self.lineHeight,
                             maxLines: Self.maxLines,
                             onSubmit: submit,
                             onCancel: { if agentID == nil { store.clearSelection() } },
                             onArrow: { dx, dy in agentID == nil && store.moveSelection(dx: dx, dy: dy) },
                             focusToken: focusToken)
                    .frame(height: CGFloat(visibleLines) * Self.lineHeight)
                    .padding(.leading, 14)
                    .padding(.trailing, 14 + 12)   // room for the block cursor at the end
                    .padding(.top, Self.textTop)
            }
        }
        .frame(height: height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { screenWidth = $0 }
        .clipShape(.rect(cornerRadius: 8))
        // Recessed into the rubber: dark rim, light catching the bottom edge.
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.black.opacity(0.9), lineWidth: 1.5))
        .overlay(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.08), lineWidth: 1).offset(y: 1).mask(
                Rectangle().frame(height: 3).frame(maxHeight: .infinity, alignment: .bottom))
        }
        // Risen over the cards, it casts a shadow, as if lifted out of the console.
        // The higher it rises, the farther below it the shadow falls and the softer it gets.
        .background {
            let lift = CGFloat(visibleLines - 1)
            RoundedRectangle(cornerRadius: 8).fill(.black)
                .shadow(color: .black, radius: 3 + lift * 2, y: lift * 3)
                .shadow(color: .black.opacity(0.85), radius: 8 + lift * 9, y: lift * 9)
                .opacity(visibleLines > 1 ? 1 : 0)
                .animation(.spring(duration: 0.45, bounce: 0.25), value: visibleLines)
        }
        .overlay {
            // Light catching the lifted edge.
            RoundedRectangle(cornerRadius: 8).strokeBorder(
                LinearGradient(colors: [.white.opacity(0.16), .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.35)),
                lineWidth: 1)
                .opacity(visibleLines > 1 ? 1 : 0)
        }
        .frame(maxWidth: 760)
        .animation(.smooth(duration: 0.3), value: visibleLines)
        .onChange(of: lit) {
            // Lighting up plays the tube's turn-on once.
            guard lit else { return }
            power = 0
            withAnimation(.easeOut(duration: 0.32)) { power = 1 }
        }
    }

    /// What the screen shows, before the CRT pass.
    private func display(lit: Bool, glow: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if voiceMode {
                    // Long spoken messages wrap onto up to three lines, newest words kept in view.
                    VoiceLine(primary: Phosphor.lit, secondary: Phosphor.dim, tint: Phosphor.lit, lines: Self.maxLines,
                              maxCharacters: max(10, Int((screenWidth - 70) / max(field.charWidth, 1))) * Self.maxLines - 4)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.vertical, 10)
                } else if !feedback.isEmpty {
                    Text(feedback).lineLimit(1).padding(.vertical, 10)
                } else if buttonHovered && !hasText {
                    // Hovering the button: the screen says what it does.
                    HStack(spacing: 6) {
                        Text("CLICK TO TALK · OR HOLD RIGHT")
                        // The pixel font has no ⌥, so the key is the system symbol at the same size.
                        Image(systemName: "option").font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(Phosphor.dim)
                    .help("Hold this button, or hold the Right Option key")
                } else {
                    typed.padding(.top, Self.textTop)
                }
            }
            .font(.lcd(14))
            .foregroundStyle(Phosphor.lit)
            .shadow(color: glow ? Phosphor.lit.opacity(0.3) : .clear, radius: 2)
            .frame(maxWidth: .infinity, alignment: .leading)

        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(lit ? Phosphor.screenOn : Phosphor.screenOff)
        .animation(.smooth(duration: 0.2), value: lit)
    }

    /// The typed text, the selection and the block cursor, placed where the invisible text view has them
    /// (wrapped and scrolled the same way); the placeholder when empty.
    private var typed: some View {
        let height = CGFloat(visibleLines) * Self.lineHeight
        return Color.clear.frame(maxWidth: .infinity).frame(height: height).overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder).foregroundStyle(Phosphor.dim).lineLimit(1)
                        .frame(height: Self.lineHeight)
                } else {
                    ForEach(Array(field.selection.enumerated()), id: \.offset) { _, rect in
                        Rectangle().fill(Phosphor.lit.opacity(0.85))
                            .frame(width: rect.width, height: Self.lineHeight - 3)
                            .offset(x: rect.minX, y: rect.minY + 1.5)
                    }
                    lines
                    if !field.selection.isEmpty {
                        // Selected letters dark on the lit highlight, like an inverted LCD.
                        lines.foregroundStyle(Phosphor.screenOff)
                            .mask(alignment: .topLeading) {
                                ZStack(alignment: .topLeading) {
                                    ForEach(Array(field.selection.enumerated()), id: \.offset) { _, rect in
                                        Rectangle().frame(width: rect.width, height: Self.lineHeight).offset(x: rect.minX, y: rect.minY)
                                    }
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            }
                    }
                }
                if focused, field.selection.isEmpty, let caret = field.caret {
                    BlockCursor(width: field.charWidth, atEnd: atLineEnd(caret))
                        .frame(height: Self.lineHeight)
                        .offset(x: caret.minX, y: caret.minY)
                }
            }
        }
        .clipped()
    }

    private var lines: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(field.lines.enumerated()), id: \.offset) { _, line in
                // Lines slide with the screen; their words swap at once instead of cross-fading (no ghosting).
                Text(line.text).fixedSize().contentTransition(.identity)
                    .frame(height: Self.lineHeight).offset(y: line.y)
                    // A new line rises in from below as the screen opens (and sinks away as it closes).
                    .transition(.offset(y: Self.lineHeight).combined(with: .opacity))
            }
        }
    }

    /// The cursor is after the last character on its line (solid), not over one (see-through).
    private func atLineEnd(_ caret: CGRect) -> Bool {
        guard let line = field.lines.first(where: { abs($0.y - caret.minY) < 1 }) else { return true }
        return caret.minX >= CGFloat(line.text.count) * field.charWidth - 0.5
    }

    /// Who the console talks to: the expanded agent, the card selected on the board, or Dispatch.
    private var target: UUID? { agentID ?? store.selectedAgentID }

    /// An empty bay is selected on the board: Return adds an agent there.
    private var addingInBay: Bool { agentID == nil && store.selectedEmptySlot != nil }

    private var placeholder: String {
        if addingInBay { return "Return to add an agent here" }
        guard let agent = target.flatMap({ store.agent($0) }) else { return "Message Dispatch…" }
        return store.runtime(for: agent.id).status == .needsYou ? "Answer \(agent.name)…" : "Message \(agent.name)…"
    }

    private func submit() {
        if addingInBay, let slot = store.selectedEmptySlot {
            store.newAgentSlot = slot
            store.newAgentRequested = true
            return
        }
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        text = ""
        if let target {
            store.runtime(for: target).send(message)
            return
        }
        feedback = store.dispatch(message)
        Task {
            try? await Task.sleep(for: .seconds(4))
            feedback = ""
        }
    }
}

// MARK: CRT

/// Runs the CRT shader (CRT.metal) over a view. Animatable, so the turn-on sweep can be animated.
struct CRTEffect: ViewModifier, Animatable {
    var lit: Double
    var power: Double
    var flicker: Double
    var time: Double

    var animatableData: Double {
        get { power }
        set { power = newValue }
    }

    func body(content: Content) -> some View {
        content.visualEffect { view, proxy in
            view.layerEffect(ShaderLibrary.crt(.float2(proxy.size), .float(lit), .float(power),
                                               .float(flicker), .float(time)),
                             maxSampleOffset: CGSize(width: 4, height: 4))
        }
    }
}

/// The LCD's cursor: a phosphor block that blinks twice a second.
struct BlockCursor: View {
    var width: CGFloat = 8
    /// After the last character; inside the text it's lighter so the letter under it shows.
    var atEnd = true

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let on = Int(context.date.timeIntervalSinceReferenceDate * 2).isMultiple(of: 2)
            Rectangle()
                .fill(Phosphor.lit)
                .frame(width: width, height: 16)
                .opacity(on ? (atEnd ? 0.9 : 0.5) : 0)
        }
    }
}

// MARK: Battery

/// A 10-segment LCD battery: each lit segment is 10% left. Green, amber at 30% or less, red at 10%;
/// all unlit while `remaining` is unknown.
struct LCDCells: View {
    var remaining: Double?
    var lit: Bool
    var cellWidth: CGFloat = 3
    var cellHeight: CGFloat = 9

    var body: some View {
        let left = remaining.map { Int((max(0, min(1, $0)) * 10).rounded()) } ?? 0
        let color = left <= 1 ? Color(red: 1, green: 0.32, blue: 0.25)
            : (left <= 3 ? Color(red: 1, green: 0.72, blue: 0.2) : Phosphor.lit)
        HStack(spacing: 1.5) {
            HStack(spacing: cellWidth < 3 ? 1 : 1.5) {
                ForEach(0..<10, id: \.self) { i in
                    let on = remaining != nil && i < left
                    Rectangle()
                        .fill(on ? color.opacity(lit ? 1 : 0.75) : Phosphor.dim.opacity(0.28))
                        .frame(width: cellWidth, height: cellHeight)
                }
            }
            .padding(1.5)
            .overlay(Rectangle().strokeBorder(Phosphor.dim.opacity(lit ? 0.9 : 0.6), lineWidth: 1))
            // The battery's nub.
            Rectangle().fill(Phosphor.dim.opacity(lit ? 0.9 : 0.6)).frame(width: 2, height: cellHeight * 0.55)
        }
        .shadow(color: remaining != nil && lit ? color.opacity(0.6) : .clear, radius: 2.5)
        .animation(.smooth, value: left)
    }
}

/// One small LCD for an agent: what's left of its subscription's 5-hour and weekly limits and of its
/// thread's context, as batteries, plus the turn's time while it works. Lit while working.
struct AgentGauges: View {
    @Environment(AppStore.self) private var store
    var accountID: UUID
    var context: ContextUsage?
    var since: Date?
    var working: Bool
    /// In the top bar: the display plate's recessed panel and size, beside the title plate.
    var plate = false
    /// The subscription's 5-hour and weekly limits (off where the sidebar already shows them).
    var limits = true

    var body: some View {
        let usage = store.usage[accountID]
        HStack(spacing: 7) {
            if limits, let five = usage?.fiveHour { gauge("5H", remaining: 1 - five.current / 100) }
            if limits, let week = usage?.week { gauge("7D", remaining: 1 - week.current / 100) }
            gauge("CTX", remaining: context.map { 1 - $0.fraction })
                .help(context.map { ContextBar.describe($0) + "\n\(Int(((1 - $0.fraction) * 100).rounded()))% left" }
                      ?? "Context left appears after the first reply")
        }
        .foregroundStyle(working ? Phosphor.lit : (plate ? Color(white: 0.55) : Color.secondary))
        .shadow(color: working ? Phosphor.lit.opacity(0.45) : .clear, radius: 2)
        .padding(.horizontal, plate ? 10 : 8)
        .frame(height: plate ? 24 : AccountPill.height)
        .background {
            if plate {
                // The same unlit display as the title plate; a faint green while working.
                RecessedPanel(cornerRadius: 6)
                    .overlay(RoundedRectangle(cornerRadius: 6).fill(working ? Phosphor.lit.opacity(0.06) : .clear))
                    .environment(\.colorScheme, .dark)
            } else {
                // The same capsule as the plan pill beside it on a card.
                Capsule().fill(Color.secondary.opacity(0.12))
                    .overlay(Capsule().fill(working ? Phosphor.lit.opacity(0.07) : .clear))
            }
        }
        .fixedSize()
        .help(limits ? usage.map(UsageMeter.describe) ?? "" : "")
    }

    private func gauge(_ label: String, remaining: Double?) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.lcd(plate ? 10 : 9))
            LCDCells(remaining: remaining, lit: working, cellWidth: 2, cellHeight: plate ? 7 : 6)
        }
    }
}

// MARK: Subscription limits

/// A subscription's 5-hour and weekly limits as batteries (what's left), the same look as the cards'
/// gauges. `detailed` (the Subscriptions page) adds "% left" and when each limit resets.
struct UsageBatteries: View {
    @Environment(AppStore.self) private var store
    var accountID: UUID
    var detailed = false

    var body: some View {
        if let usage = store.usage[accountID], usage.fiveHour != nil || usage.week != nil {
            Group {
                if detailed {
                    HStack(spacing: 18) {
                        if let five = usage.fiveHour { detailedGauge("5H", five) }
                        if let week = usage.week { detailedGauge("7D", week) }
                    }
                } else {
                    HStack(spacing: 7) {
                        if let five = usage.fiveHour { gauge("5H", five) }
                        if let week = usage.week { gauge("7D", week) }
                    }
                    .foregroundStyle(Color.secondary)
                    .padding(.horizontal, 8)
                    .frame(height: AccountPill.height)
                    .background(Color.secondary.opacity(0.12), in: .capsule)
                }
            }
            .fixedSize()
            .help(UsageMeter.describe(usage))
        }
    }

    private func gauge(_ label: String, _ window: UsageWindow) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.lcd(9))
            LCDCells(remaining: 1 - window.current / 100, lit: false, cellWidth: 2, cellHeight: 6)
        }
    }

    private func detailedGauge(_ label: String, _ window: UsageWindow) -> some View {
        let left = max(0, 100 - Int(window.current.rounded()))
        return HStack(spacing: 8) {
            Text(label).font(.lcd(11)).foregroundStyle(.secondary)
            LCDCells(remaining: 1 - window.current / 100, lit: true, cellWidth: 4, cellHeight: 11)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(left)% left").font(.caption.monospacedDigit())
                if let reset = window.resetsAt, reset > .now {
                    Text("Resets \(reset.timeIntervalSinceNow < 86_400 ? reset.formatted(date: .omitted, time: .shortened) : reset.formatted(.dateTime.weekday(.abbreviated).hour().minute()))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: Speaker

/// The radio's speaker, in the board's top bar: a grid of punched holes, with an LED at its end that
/// shows Dispatch: dark when idle, steady green while the Chief talks, blinking amber while it thinks,
/// blinking green while it speaks. Drawn once; the LED blinks with Core Animation.
struct SpeakerGrille: View {
    @Environment(VoiceController.self) private var voice
    var columns = 26
    var rows = 4
    /// On an agent's screen: when Dispatch isn't on the air, the LED shows this agent's state instead,
    /// so the bar has one light, not two.
    var agentStatus: AgentStatus? = nil

    private static let hole: CGFloat = 4.5
    private static let pitch: CGFloat = 7.5
    /// The grille's width (the LED sits after it), for centering it.
    static var width: CGFloat { CGFloat(26 - 1) * pitch + hole }

    var body: some View {
        HStack(spacing: 10) {
            Canvas { context, size in
                var pits = Path(), lips = Path()
                for row in 0..<rows {
                    for col in 0..<columns {
                        let rect = CGRect(x: CGFloat(col) * Self.pitch, y: CGFloat(row) * Self.pitch,
                                          width: Self.hole, height: Self.hole)
                        pits.addEllipse(in: rect)
                        lips.addEllipse(in: rect.offsetBy(dx: 0, dy: 0.7))
                    }
                }
                // A faint lit lower edge under each hole, then the dark pit: punched into the surface.
                context.fill(lips, with: .color(.white.opacity(0.07)))
                context.fill(pits, with: .color(.black.opacity(0.85)))
            }
            .frame(width: CGFloat(columns - 1) * Self.pitch + Self.hole,
                   height: CGFloat(rows - 1) * Self.pitch + Self.hole + 1)
            .drawingGroup()

            LEDLayer(color: ledColor, blinking: voice.overlayVisible ? (voice.phase == .thinking || voice.phase == .replying)
                                                                  : agentStatus == .working)
                .frame(width: 8, height: 8)
                .help(ledHelp)
        }
        // Its own size, always: the toolbar otherwise squeezes it when space changes (e.g. hiding the sidebar).
        .fixedSize()
        .allowsHitTesting(true)
    }

    private var ledColor: NSColor? {
        guard voice.overlayVisible else { return agentStatus.flatMap(StatusLED.color) }
        switch voice.phase {
        case .listening, .replying: return NSColor(Phosphor.lit)
        case .thinking, .preparing: return .systemOrange
        case .error: return .systemRed
        case .idle: return nil
        }
    }

    private var ledHelp: String {
        guard voice.overlayVisible else { return agentStatus.map(\.label) ?? "Dispatch: standing by" }
        switch voice.phase {
        case .listening: return "Dispatch: listening"
        case .thinking, .preparing: return "Dispatch: thinking"
        case .replying: return "Dispatch: talking"
        case .error: return "Dispatch: problem"
        case .idle: return "Dispatch: standing by"
        }
    }
}

// MARK: Display plate and keys

/// The top bar's title as the radio's unlit display: a recessed panel with the name in gray pixel type.
/// Green stays for things that are live; these are labels.
struct DisplayPlate: View {
    var title: String
    var detail: String = ""

    var body: some View {
        HStack(spacing: 10) {
            Text(title.uppercased()).font(.lcd(13)).foregroundStyle(Color(white: 0.62))
            if !detail.isEmpty {
                Text(detail.uppercased()).font(.lcd(10)).foregroundStyle(Color(white: 0.42))
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(height: 24)
        .background(RecessedPanel(cornerRadius: 6))
        .fixedSize()
        .environment(\.colorScheme, .dark)
    }
}

/// A recessed panel: darker than the bar, a dark rim, and light catching its lower edge.
struct RecessedPanel: View {
    var cornerRadius: CGFloat
    var pressed = false
    var lit = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        shape.fill(Color.black.opacity(pressed ? 0.42 : (lit ? 0.22 : 0.3)))
            .overlay(shape.strokeBorder(Color.black.opacity(0.55), lineWidth: 1))
            .overlay(alignment: .bottom) {
                shape.stroke(Color.white.opacity(0.07), lineWidth: 1).offset(y: 1)
                    .mask(Rectangle().frame(height: 3).frame(maxHeight: .infinity, alignment: .bottom))
            }
    }
}

/// A top-bar button as a hardware key: a recessed square with the icon (and any label, in pixel type)
/// in gray; lighter on hover, pressed in on click.
struct KeyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        KeyBody(configuration: configuration)
    }

    private struct KeyBody: View {
        var configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.lcd(11))
                .textCase(.uppercase)
                .foregroundStyle(Color(white: hovering && enabled ? 0.82 : 0.6).opacity(enabled ? 1 : 0.45))
                .padding(.horizontal, 7)
                .frame(minWidth: 28, minHeight: 24)
                .background(RecessedPanel(cornerRadius: 6, pressed: configuration.isPressed, lit: hovering && enabled))
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .contentShape(.rect(cornerRadius: 6))
                .trackingHover { hovering = $0 }
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
                .environment(\.colorScheme, .dark)
        }
    }
}

/// Icon and title side by side, sized for a key (for keys that show their name).
struct KeyLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: 12, weight: .medium))
            configuration.title
        }
    }
}

/// Every screen's top bar, the same radio: the title plate on the left, the speaker in the center.
/// (Each screen adds its own keys on the right.)
struct RadioTopBar<Accessory: View>: ViewModifier {
    var title: String
    var detail: String = ""
    /// Shown on the right, before the screen's keys (e.g. an agent's gauges).
    var accessory: Accessory
    /// An agent's screen: the speaker's LED shows its state.
    var agentStatus: AgentStatus? = nil
    /// The screen hides its bar in full screen, sliding in with the menu bar and the window buttons beside
    /// it: laid out as in a window then (the sidebar key with the title, never in the sidebar's row).
    var hidesInFullScreen = false
    /// Full screen with the bar kept, which has its own layout.
    private var keptFullScreenBar: Bool { fullScreen && !hidesInFullScreen }

    /// Where the screen's middle is, and where macOS put the speaker before nudging it (window coordinates).
    /// Where the screen's middle is, and where macOS put the speaker before nudging it (window coordinates).
    @Environment(\.sidebarVisible) private var sidebarVisible
    @Environment(\.fullScreen) private var fullScreen
    @Environment(\.toggleSidebar) private var toggleSidebar
    @State private var screenMidX: CGFloat = 0
    @State private var speakerMidX: CGFloat = 0

    /// Where macOS puts the first item, corrected, mirroring the last key on the right: in a window, 19 pt from
    /// the sidebar's edge when it's open (when closed, the window buttons' own 9 pt spacing after them); in full screen with the
    /// sidebar closed, 14 pt from the screen's edge, and with it open the title 14 pt from the sidebar's edge (the
    /// key is in the sidebar's row then). (Measured; macOS's own spacing differs in each case.)
    private var leadingPull: CGFloat {
        switch (keptFullScreenBar, sidebarVisible) {
        case (false, true): 14
        case (false, false): -5
        case (true, false): 8
        case (true, true): 9
        }
    }

    func body(content: Content) -> some View {
        let nudge = screenMidX > 0 && speakerMidX > 0 ? (screenMidX - speakerMidX).rounded() : 0
        return content
            .preference(key: TitleCarriesSidebarKey.self, value: true)
            .preference(key: BarHidesInFullScreenKey.self, value: hidesInFullScreen)
            // (The screen's own keys, on the right, follow the same layout.)
            .environment(\.fullScreen, keptFullScreenBar)
            .navigationTitle("")
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midX } action: { screenMidX = $0 }
            .toolbar {
                // The sidebar key and the title in one item, so the gap between them is exactly the right-hand
                // keys' spacing. (In full screen with the sidebar open, the key sits in the sidebar's own row.)
                ToolbarItem(placement: .navigation) {
                    HStack(spacing: 8) {
                        if let toggleSidebar, !(keptFullScreenBar && sidebarVisible) {
                            SidebarButton(visible: sidebarVisible, toggle: toggleSidebar)
                        }
                        DisplayPlate(title: title, detail: detail)
                    }
                    .offset(x: leadingPull)
                }
                    .sharedBackgroundVisibility(.hidden)
                // macOS centers this between the items on either side, so it drifts toward the lighter side;
                // nudged back to the middle of the screen. The slot is widened by the nudge on both sides
                // (its center doesn't move), so the nudged speaker is never clipped.
                ToolbarItem(placement: .principal) {
                    SpeakerGrille(agentStatus: agentStatus)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midX } action: { speakerMidX = $0 - nudge }
                        .offset(x: nudge)
                        .padding(.horizontal, abs(nudge))
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .primaryAction) { accessory }
                    .sharedBackgroundVisibility(.hidden)
            }
    }
}

extension View {
    func radioTopBar(_ title: String, detail: String = "", hidesInFullScreen: Bool = false) -> some View {
        modifier(RadioTopBar(title: title, detail: detail, accessory: EmptyView(), hidesInFullScreen: hidesInFullScreen))
    }

    func radioTopBar<Accessory: View>(_ title: String, status: AgentStatus? = nil,
                                      @ViewBuilder accessory: () -> Accessory) -> some View {
        modifier(RadioTopBar(title: title, accessory: accessory(), agentStatus: status))
    }
}

extension EnvironmentValues {
    /// Whether the main window's sidebar is showing.
    @Entry var sidebarVisible = true
    /// Shows or hides the sidebar (set by the main window, for the sidebar key next to the title).
    @Entry var toggleSidebar: (() -> Void)? = nil
    /// The main window is in full screen (no window buttons; the toolbar spans the screen).
    @Entry var fullScreen = false
}


/// The last group of buttons on the right of the top bar, mirroring the left side (macOS otherwise leaves it only
/// a few points): in a window, as far from the edge as the window buttons; in full screen, as the sidebar key.
private struct TopBarTrailingEdge: ViewModifier {
    @Environment(\.fullScreen) private var fullScreen

    func body(content: Content) -> some View {
        content.padding(.trailing, fullScreen ? 8.5 : 14)
    }
}

extension View {
    func topBarTrailingEdge() -> some View { modifier(TopBarTrailingEdge()) }
}

/// A screen with a title plate reports it: the plate carries the sidebar key.
struct TitleCarriesSidebarKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// A screen whose bar hides in full screen reports it: the sidebar key stays with its title then.
struct BarHidesInFullScreenKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// Shows or hides the sidebar: the icon in a small rounded square.
struct SidebarButton: View {
    var visible: Bool
    var toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: "sidebar.left")
        }
        .buttonStyle(KeyButtonStyle())
        .keyboardShortcut("s", modifiers: [.command, .control])
        .help(visible ? "Hide Sidebar (⌃⌘S)" : "Show Sidebar (⌃⌘S)")
    }
}

// MARK: Hover anywhere

extension View {
    /// Like onHover, but also in windows that aren't key (the menu bar panel, which never is; SwiftUI's
    /// onHover goes quiet there, so keys looked dead).
    func trackingHover(_ action: @escaping (Bool) -> Void) -> some View {
        overlay(HoverTracker(action: action).allowsHitTesting(false))
    }
}

private struct HoverTracker: NSViewRepresentable {
    var action: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.action = action
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) { view.action = action }

    final class TrackingView: NSView {
        var action: (Bool) -> Void = { _ in }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        override func mouseEntered(with event: NSEvent) { action(true) }
        override func mouseExited(with event: NSEvent) { action(false) }
        // Clicks go through to the button underneath.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
