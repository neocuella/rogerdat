import AppKit

/// Brings the main window forward when the Dock icon is clicked. Apps that also live in the menu bar
/// don't get this reliably by default.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        InputDiagnostics.start()
        #endif
        // With the main window closed Rogerdat lives in the menu bar only (agents keep running, Dispatch keeps
        // listening): no Dock icon, no ⌘-Tab. Opening the window brings both back.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let closing = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard MainWindow.isMain(closing) else { return }
                DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        #if DEBUG
        NSLog("Rogerdat: reopen (visible windows: %d)", flag ? 1 : 0)
        #endif
        MainWindow.bringToFront()
        return true
    }
}

enum MainWindow {
    /// Set by the SwiftUI side; reopens the main window if it was closed.
    @MainActor static var open: (() -> Void)?

    static func isMain(_ window: NSWindow?) -> Bool {
        (window?.identifier?.rawValue ?? "").hasPrefix("main")
    }

    @MainActor static func bringToFront() {
        // Back in the Dock while the window is open.
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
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
