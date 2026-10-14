import SwiftUI

@main
struct RoundTableApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: AppStore
    @State private var voice: VoiceController

    init() {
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
        }
        .defaultSize(width: 1320, height: 860)

        MenuBarExtra {
            MenuBarView()
                .environment(store)
                .environment(voice)
        } label: {
            Image(systemName: store.attentionCount > 0 ? "circle.hexagongrid.fill" : "circle.hexagongrid")
        }
        .menuBarExtraStyle(.window)
    }
}
