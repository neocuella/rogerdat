import AppKit

/// Brings the main window forward when the Dock icon is clicked. Apps that also live in the menu bar
/// don't get this reliably by default.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        InputDiagnostics.start()
        #endif
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        #if DEBUG
        NSLog("RoundTable: reopen (visible windows: %d)", flag ? 1 : 0)
        #endif
        MainWindow.bringToFront()
        return true
    }
}

enum MainWindow {
    /// Set by the SwiftUI side; reopens the main window if it was closed.
    @MainActor static var open: (() -> Void)?

    @MainActor static func bringToFront() {
        if let window = NSApp.windows.first(where: { ($0.identifier?.rawValue ?? "").hasPrefix("main") }),
           window.canBecomeMain {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            open?()
        }
        NSApp.activate()
    }
}
