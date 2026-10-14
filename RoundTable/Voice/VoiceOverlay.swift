import AppKit
import SwiftUI

/// Borderless, click-through panel floating over the desktop: the agents in a ring around Dispatch.
final class VoiceOverlayPanel {
    private var panel: NSPanel?
    private let controller: VoiceController
    private let store: AppStore

    init(controller: VoiceController, store: AppStore) {
        self.controller = controller
        self.store = store
    }

    func present() {
        if panel == nil {
            let size = NSSize(width: 620, height: 620)
            let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = .statusBar
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.contentView = NSHostingView(rootView: VoiceOverlayView().environment(controller).environment(store))
            self.panel = panel
        }
        guard let panel, let screen = NSScreen.main else { return }
        let frame = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.midY - panel.frame.height / 2))
        panel.orderFrontRegardless()
    }

    func dismiss() {
        panel?.orderOut(nil)
    }
}

struct VoiceOverlayView: View {
    @Environment(VoiceController.self) private var voice
    @Environment(AppStore.self) private var store

    var body: some View {
        let agents = Array(store.agents.prefix(12))
        GeometryReader { geo in
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let radius = min(geo.size.width, geo.size.height) / 2 - 60
            ZStack {
                hub
                    .frame(width: 250, height: 250)
                    .position(center)
                ForEach(Array(agents.enumerated()), id: \.element.id) { index, agent in
                    let angle = Angle.degrees(Double(index) / Double(max(agents.count, 1)) * 360 - 90)
                    seat(agent)
                        .position(x: center.x + radius * cos(angle.radians), y: center.y + radius * sin(angle.radians))
                }
            }
        }
        .opacity(voice.overlayVisible ? 1 : 0)
        .scaleEffect(voice.overlayVisible ? 1 : 0.92)
        .animation(.smooth(duration: 0.3), value: voice.overlayVisible)
        .animation(.spring(duration: 0.3), value: voice.highlighted)
    }

    /// Each agent is a circle, like the Dispatch hub: avatar on a round glass disc, name underneath.
    private func seat(_ agent: AgentConfig) -> some View {
        let lit = voice.highlighted.contains(agent.id)
        let rt = store.runtime(for: agent.id)
        let disc: CGFloat = lit ? 84 : 66
        return VStack(spacing: 6) {
            AgentAvatar(agent: agent, status: rt.status, size: lit ? 60 : 46)
                .frame(width: disc, height: disc)
                .glassEffect(.regular.tint(lit ? agent.color.opacity(0.3) : .clear), in: .circle)
                .shadow(color: lit ? agent.color.opacity(0.8) : .clear, radius: 16)
            Text(agent.name)
                .font(.system(size: lit ? 15 : 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 3)
        }
        .opacity(voice.highlighted.isEmpty || lit ? 1 : 0.55)
    }

    private var hub: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 30, weight: .semibold))
                .symbolEffect(.variableColor.iterative, isActive: voice.phase == .listening)
                .foregroundStyle(voice.phase == .listening ? Color.red : .primary)
            Text(headline)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .textCase(.uppercase)
                .foregroundStyle(.secondary)
            Text(bodyText)
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .multilineTextAlignment(.center)
                .lineLimit(4)
            if !voice.action.isEmpty {
                Text(voice.action)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassEffect(.regular, in: .circle)
    }

    private var icon: String {
        switch voice.phase {
        case .listening, .preparing: "mic.fill"
        case .thinking: "ellipsis"
        case .replying: "antenna.radiowaves.left.and.right"
        case .error: "exclamationmark.triangle.fill"
        case .idle: "mic"
        }
    }

    private var headline: String {
        switch voice.phase {
        case .listening: "Listening"
        case .preparing: "Getting ready"
        case .thinking: "Dispatch"
        case .replying: "Dispatch"
        case .error: "Problem"
        case .idle: ""
        }
    }

    private var bodyText: String {
        switch voice.phase {
        case .listening: voice.heard.isEmpty ? "Go ahead, Chief." : voice.heard
        case .preparing(let message): message
        case .thinking: voice.heard
        case .replying: voice.reply
        case .error(let message): message
        case .idle: ""
        }
    }
}
