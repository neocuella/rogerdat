import SwiftUI

/// The menu bar panel: a pocket version of the radio, in the same parts. The speaker and Dispatch's light on
/// top with the name plate; the lit key to the Agent Board; a small screen with each subscription's 5-hour
/// limit; the line to Dispatch; and the keys.
struct MenuBarView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // The main key: straight to the board, the window brought back if it was closed.
            Button {
                open { store.openBoard() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "rectangle.grid.2x2").font(.system(size: 12, weight: .semibold))
                    Text("OPEN AGENT BOARD").font(.lcd(13)).fixedSize()
                    Spacer()
                    Text("\(store.agents.count)").font(.lcd(13))
                        .foregroundStyle(store.attentionCount > 0 ? Color.orange : Phosphor.lit)
                        .help(boardHelp)
                }
                .foregroundStyle(Phosphor.lit)
                .shadow(color: Phosphor.lit.opacity(0.5), radius: 3)
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(Phosphor.screenOn, in: .rect(cornerRadius: 8))
                .overlay(Scanlines().clipShape(.rect(cornerRadius: 8)).allowsHitTesting(false))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Phosphor.lit.opacity(0.35), lineWidth: 1))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.black.opacity(0.7), lineWidth: 1).padding(-1))
                .contentShape(.rect)
            }
            .buttonStyle(LitKeyStyle())
            .keyboardShortcut("o", modifiers: .command)

            if !store.accounts.isEmpty {
                PanelScreen {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("5-HOUR LIMITS").font(.lcd(9)).foregroundStyle(Phosphor.dim)
                        ForEach(store.accounts) { account in MenuLimitRow(account: account) }
                    }
                }
            }

            MenuDispatchField()
            VoiceStatusRow()

            HStack(spacing: 8) {
                Button { open { store.openUsage() } } label: {
                    Label("Usage", systemImage: "gauge.with.dots.needle.50percent").labelStyle(KeyLabelStyle())
                }
                // The radio's speaker between the keys, with Dispatch's light.
                KeyGrille().frame(height: 18)
                DispatchLight()
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(AlertKeyStyle())
            }
            .buttonStyle(KeyButtonStyle())
        }
        .padding(14)
        .frame(width: 330)
        .background {
            ZStack {
                RubberSurface()
                GrilleTexture().opacity(0.9)
            }
        }
        .environment(\.colorScheme, .dark)
        .onAppear { store.openMainWindow = store.openMainWindow ?? { openWindow(id: "main") } }
    }

    private func open(_ action: () -> Void) {
        if MainWindow.open == nil { MainWindow.open = { openWindow(id: "main") } }
        action()
    }

    /// The count's detail, on hover: how many agents, working, and waiting on the Chief.
    private var boardHelp: String {
        let working = store.agents.filter { store.runtime(for: $0.id).status == .working }.count
        var parts = ["\(store.agents.count) agent\(store.agents.count == 1 ? "" : "s")"]
        if working > 0 { parts.append("\(working) working") }
        if store.attentionCount > 0 { parts.append("\(store.attentionCount) need\(store.attentionCount == 1 ? "s" : "") you") }
        return parts.joined(separator: " · ")
    }
}

/// A small dark phosphor screen, recessed into the panel (the limits and the Dispatch line sit in these).
private struct PanelScreen<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Phosphor.screenOff, in: .rect(cornerRadius: 8))
            .overlay(Scanlines().clipShape(.rect(cornerRadius: 8)).allowsHitTesting(false))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.black.opacity(0.85), lineWidth: 1.5))
            .overlay(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.08), lineWidth: 1).offset(y: 1)
                    .mask(Rectangle().frame(height: 3).frame(maxHeight: .infinity, alignment: .bottom))
            }
    }
}

/// The lit key: brighter under the pointer, sinking a little when pressed.
private struct LitKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { LitKey(configuration: configuration) }

    private struct LitKey: View {
        var configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .overlay(RoundedRectangle(cornerRadius: 8).fill(Phosphor.lit.opacity(hovering ? 0.1 : 0)).allowsHitTesting(false))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Phosphor.lit.opacity(hovering ? 0.5 : 0), lineWidth: 1))
                .shadow(color: Phosphor.lit.opacity(hovering ? 0.25 : 0), radius: 6)
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .brightness(configuration.isPressed ? -0.05 : 0)
                .trackingHover { hovering = $0 }
                .animation(.easeOut(duration: 0.1), value: hovering)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

/// One subscription's 5-hour limit: who, a lit battery and what's left (or why there's no reading).
private struct MenuLimitRow: View {
    @Environment(AppStore.self) private var store
    var account: Account

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: account.provider.symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Phosphor.dim)
                .frame(width: 14)
            Text(account.label).font(.callout).foregroundStyle(Color(white: 0.85)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            if case .signedOut = store.authStates[account.id] {
                Text("SIGNED OUT").font(.lcd(10)).foregroundStyle(.red)
            } else if account.provider == .opencode {
                Text("NO LIMITS").font(.lcd(10)).foregroundStyle(Phosphor.dim)
            } else if let five = store.usage[account.id]?.fiveHour {
                let left = 1 - five.current / 100
                LCDCells(remaining: left, lit: true, cellWidth: 3, cellHeight: 9)
                Text("\(Int((left * 100).rounded()))%").font(.lcd(11))
                    .foregroundStyle(left <= 0.1 ? Color.red : left <= 0.3 ? Color.orange : Phosphor.lit)
                    .frame(width: 34, alignment: .trailing)
            } else {
                Text("NO READING").font(.lcd(10)).foregroundStyle(Phosphor.dim)
            }
        }
        .help(helpText)
    }

    private var helpText: String {
        guard let five = store.usage[account.id]?.fiveHour, let reset = five.resetsAt, reset > .now else { return account.label }
        return "\(account.label): resets \(reset.formatted(date: .omitted, time: .shortened))"
    }
}

/// The line to Dispatch, as the console's screen: type an order, Return sends it.
private struct MenuDispatchField: View {
    @Environment(AppStore.self) private var store
    @State private var text = ""
    @State private var feedback = ""
    @FocusState private var focused: Bool

    var body: some View {
        PanelScreen {
            VStack(alignment: .leading, spacing: 5) {
                ZStack(alignment: .leading) {
                    if text.isEmpty {
                        Text("MESSAGE DISPATCH…").font(.lcd(12)).foregroundStyle(Phosphor.dim)
                    }
                    TextField("", text: $text)
                        .textFieldStyle(.plain)
                        .font(.lcd(12))
                        .foregroundStyle(Phosphor.lit)
                        .tint(Phosphor.lit)
                        .focused($focused)
                        .onSubmit {
                            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                            feedback = store.dispatch(text)
                            text = ""
                        }
                }
                if !feedback.isEmpty {
                    Text(feedback.uppercased()).font(.lcd(10)).foregroundStyle(Phosphor.dim).lineLimit(2)
                }
            }
        }
        .contentShape(.rect)
        .onTapGesture { focused = true }
    }
}

/// Push-to-talk hint, plus a way to grant Accessibility so the hotkey works in any app.
private struct VoiceStatusRow: View {
    @Environment(VoiceController.self) private var voice

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if voice.hasAccessibility {
                // Allowed: said plainly, with a lit light, so it's clear the setup worked.
                HStack(spacing: 8) {
                    LEDLayer(color: NSColor(Phosphor.lit), blinking: false).frame(width: 7, height: 7)
                    Text("RIGHT OPTION WORKS IN ANY APP").font(.lcd(10)).foregroundStyle(Phosphor.dim)
                }
                .help("Hold Right Option anywhere to talk to Dispatch")
            } else {
                HStack(alignment: .center, spacing: 10) {
                    LEDLayer(color: .systemOrange, blinking: false).frame(width: 7, height: 7)
                    Text("Right Option talks to Dispatch only while Rogerdat is in front, unless you allow all apps.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Allow All") { voice.requestAccessibility() }
                        .buttonStyle(KeyButtonStyle())
                        .fixedSize()
                        .help("Opens System Settings to let Rogerdat hear Right Option in any app (Accessibility)")
                }
            }
            if let note = voice.modelNote {
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 2)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The red key: the hardware key with a red cap (Quit, like a radio's power key).
private struct AlertKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        AlertKey(configuration: configuration)
    }

    private struct AlertKey: View {
        var configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 6)
            configuration.label
                .font(.lcd(11))
                .textCase(.uppercase)
                .foregroundStyle(Color.white.opacity(hovering ? 1 : 0.92))
                .padding(.horizontal, 9)
                .frame(minHeight: 24)
                .background(Color(red: 0.72, green: 0.16, blue: 0.14).opacity(configuration.isPressed ? 0.75 : (hovering ? 1 : 0.88)),
                            in: shape)
                .overlay(shape.strokeBorder(Color.black.opacity(0.55), lineWidth: 1))
                .overlay(alignment: .top) {
                    // Light catching the cap's top edge.
                    shape.stroke(Color.white.opacity(0.18), lineWidth: 1)
                        .mask(Rectangle().frame(height: 3).frame(maxHeight: .infinity, alignment: .top))
                }
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .contentShape(shape)
                .trackingHover { hovering = $0 }
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

/// Dispatch's light, as on the speaker in the main window: lit while it listens or talks, amber while it
/// thinks, red on a problem, dark standing by.
private struct DispatchLight: View {
    @Environment(VoiceController.self) private var voice

    var body: some View {
        let color: NSColor? = switch voice.phase {
        case .listening, .replying: NSColor(Phosphor.lit)
        case .thinking, .preparing: .systemOrange
        case .error: .systemRed
        case .idle: nil
        }
        LEDLayer(color: color, blinking: voice.phase == .thinking || voice.phase == .replying)
            .frame(width: 7, height: 7)
            .help(voice.phase == .idle ? "Dispatch: standing by" : "Dispatch: on the air")
    }
}

/// A strip of speaker holes on the lit key, filling the space it's given.
private struct KeyGrille: View {
    var body: some View {
        Canvas { context, size in
            let pitch: CGFloat = 4.5, hole: CGFloat = 2.2
            let rows = max(1, Int((size.height + pitch - hole) / pitch))
            let columns = max(1, Int((size.width + pitch - hole) / pitch))
            let x0 = (size.width - (CGFloat(columns - 1) * pitch + hole)) / 2
            let y0 = (size.height - (CGFloat(rows - 1) * pitch + hole)) / 2
            var holes = Path()
            for row in 0..<rows {
                for col in 0..<columns {
                    holes.addEllipse(in: CGRect(x: x0 + CGFloat(col) * pitch, y: y0 + CGFloat(row) * pitch, width: hole, height: hole))
                }
            }
            context.fill(holes, with: .color(.black.opacity(0.55)))
        }
        .frame(maxWidth: .infinity)
    }
}
