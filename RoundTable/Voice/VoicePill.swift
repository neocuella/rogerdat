import AppKit
import SwiftUI

/// When Round Table isn't in front: a slim pill that drops from its menu bar icon while the Chief
/// talks, shows the words as they come, then Dispatch's reply, and slides back up. Click-through.
final class VoicePillPanel {
    private var panel: NSPanel?
    private let controller: VoiceController
    private let store: AppStore
    private static let size = NSSize(width: 460, height: 90)

    init(controller: VoiceController, store: AppStore) {
        self.controller = controller
        self.store = store
    }

    func present() {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = .statusBar
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.contentView = NSHostingView(rootView: VoicePillView().environment(controller).environment(store))
            self.panel = panel
        }
        guard let panel else { return }
        panel.setFrameOrigin(origin())
        panel.orderFrontRegardless()
    }

    func dismiss() {
        panel?.orderOut(nil)
    }

    /// Centered under the menu bar icon, kept on its screen; top center of the screen if the icon is hidden.
    private func origin() -> NSPoint {
        let size = Self.size
        if let icon = NSApp.windows.first(where: { $0.className.contains("NSStatusBarWindow") && $0.isVisible })?.frame,
           let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: icon.midX, y: icon.midY)) }) {
            let x = min(max(icon.midX - size.width / 2, screen.frame.minX + 8), screen.frame.maxX - size.width - 8)
            return NSPoint(x: x, y: icon.minY - size.height)
        }
        let frame = NSScreen.main?.visibleFrame ?? .zero
        return NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height)
    }
}

struct VoicePillView: View {
    @Environment(VoiceController.self) private var voice

    var body: some View {
        let shown = voice.overlayVisible && !voice.inApp
        VoiceLine()
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 14)
            .frame(height: 34)
            .frame(minWidth: 140, maxWidth: 400)
            .glassEffect(.regular, in: .capsule)
            .overlay {
                CardGlow(active: voice.phase == .listening || voice.phase == .thinking, cornerRadius: 17,
                         reach: 26, followsVoice: voice.phase == .listening)
            }
            .fixedSize()
            // Drops out from under the menu bar, springs a little, slides back up when done.
            .scaleEffect(shown ? 1 : 0.6, anchor: .top)
            .offset(y: shown ? 0 : -30)
            .opacity(shown ? 1 : 0)
            .animation(.spring(duration: 0.45, bounce: 0.3), value: shown)
            .animation(.smooth(duration: 0.25), value: voice.phase)
            .padding(.top, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Dispatch's state in one line, shared by the pill and the app's bottom bar: an icon, then the
/// Chief's words (newest kept in view) or Dispatch's reply.
struct VoiceLine: View {
    @Environment(VoiceController.self) private var voice
    @Environment(AppStore.self) private var store
    /// Text and bar colors; the board's LCD passes its phosphor greens.
    var primary: Color = .primary
    var secondary: Color = .secondary
    var tint: Color = .accentColor
    /// How many lines long words may wrap onto (the pill keeps one).
    var lines = 1
    /// When the words don't fit: keep about this many of the latest characters, cut at a word.
    var maxCharacters: Int? = nil

    var body: some View {
        HStack(alignment: lines > 1 ? .top : .center, spacing: 8) {
            Group {
                if voice.phase == .listening || voice.phase == .thinking {
                    LevelBars(followsVoice: voice.phase == .listening).foregroundStyle(tint)
                } else {
                    Image(systemName: icon).foregroundStyle(iconStyle)
                }
            }
            .frame(width: 18)
            Text(text.isEmpty ? placeholder : Self.tail(text, maxCharacters))
                .foregroundStyle(text.isEmpty ? secondary : primary)
                .lineLimit(lines)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                // While talking, the newest words matter: cut the start, not the end.
                .truncationMode(voice.phase == .replying ? .tail : .head)
                .contentTransition(.opacity)
        }
        .help(voice.phase == .replying ? voice.reply : voice.heard)
    }

    /// The newest words of a long transcript: "…" and the end, starting at a word.
    static func tail(_ text: String, _ limit: Int?) -> String {
        guard let limit, text.count > limit, limit > 10 else { return text }
        let end = String(text.suffix(limit - 1))
        let start = end.firstIndex(of: " ").map { end.index(after: $0) } ?? end.startIndex
        return "…" + end[start...]
    }

    private var icon: String {
        switch voice.phase {
        case .error: "exclamationmark.triangle.fill"
        default: "antenna.radiowaves.left.and.right"
        }
    }

    private var iconStyle: Color {
        switch voice.phase {
        case .error: .orange
        default: secondary
        }
    }

    private var text: String {
        switch voice.phase {
        case .listening, .thinking: voice.heard
        case .replying: voice.reply
        case .preparing(let message), .error(let message): message
        case .idle: ""
        }
    }

    private var placeholder: String {
        if voice.phase == .thinking { return voice.directAgentID == nil ? "Dispatch is thinking…" : "Sending…" }
        if let id = voice.directAgentID, let name = store.agent(id)?.name { return "Talking to \(name)…" }
        return "Listening…"
    }
}

/// Four small bars: the mic level while listening, a slow ripple while Dispatch thinks.
/// Redrawn 15 times a second in a tiny Canvas; a symbol effect here cost far more.
struct LevelBars: View {
    var followsVoice: Bool

    private static let shape: [Double] = [0.55, 1, 0.75, 0.45]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let level = followsVoice ? min(1, SpeechListener.level.value * 8) : 0
            Canvas { context, size in
                let barWidth: CGFloat = 2.5
                let spacing = (size.width - barWidth * 4) / 3
                for (i, base) in Self.shape.enumerated() {
                    let wave = followsVoice ? level * (0.6 + 0.4 * sin(t * 9 + Double(i) * 1.7))
                                            : 0.35 + 0.25 * sin(t * 3 - Double(i) * 0.9)
                    let h = max(barWidth, size.height * min(1, 0.18 + base * wave))
                    let rect = CGRect(x: CGFloat(i) * (barWidth + spacing), y: (size.height - h) / 2, width: barWidth, height: h)
                    context.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .foreground)
                }
            }
        }
        .frame(width: 16, height: 16)
    }
}
