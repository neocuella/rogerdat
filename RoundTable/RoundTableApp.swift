import SwiftUI

@main
struct RoundTableApp: App {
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
        Window("Round Table", id: "main") {
            MainView()
                .environment(store)
                .environment(voice)
                .frame(minWidth: 820, minHeight: 520)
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
