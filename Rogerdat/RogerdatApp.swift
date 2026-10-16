import SwiftUI

@main
struct RogerdatApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: AppStore
    @State private var voice: VoiceController

    init() {
        HardwareFont.register()
        let store = AppStore()
        _store = State(initialValue: store)
        _voice = State(initialValue: VoiceController(store: store))
    }

    var body: some Scene {
        Window("Rogerdat", id: "main") {
            Group {
                #if DEBUG
                // Debug: ROGERDAT_DEMO_PANEL=1 shows the menu bar panel in the main window, for screenshots.
                if ProcessInfo.processInfo.environment["ROGERDAT_DEMO_PANEL"] != nil {
                    MenuBarView().fixedSize().background(.background)
                } else {
                    MainView().frame(minWidth: 820, minHeight: 520)
                }
                #else
                MainView().frame(minWidth: 820, minHeight: 520)
                #endif
            }
                .environment(store)
                .environment(voice)
                // The radio's phosphor green is the app's accent: links, selections, toggles, prominent buttons.
                .tint(Phosphor.accent)
        }
        .defaultSize(width: 1320, height: 860)
        // Always open the main window at launch, even if it was closed when the app last quit;
        // otherwise there's no window and nothing to reopen it from.
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)

        MenuBarExtra {
            MenuBarView()
                .environment(store)
                .environment(voice)
                .tint(Phosphor.accent)
        } label: {
            // While the Chief talks or Dispatch answers, the icon becomes a waveform.
            Image(systemName: voice.overlayVisible ? "waveform"
                              : (store.attentionCount > 0 ? "circle.hexagongrid.fill" : "circle.hexagongrid"))
        }
        .menuBarExtraStyle(.window)
    }
}
