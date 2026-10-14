#if DEBUG
import AppKit

/// Debug-only input diagnostics: records which mouse events actually reach the app, window moves it hears
/// about, and activation changes, to /tmp/roundtable-input.log.
nonisolated enum InputDiagnostics {
    private static let url = URL(fileURLWithPath: "/tmp/roundtable-input.log")
    nonisolated(unsafe) private static var lastMove = Date.distantPast

    static func start() {
        try? "start \(Date())\n".write(to: url, atomically: true, encoding: .utf8)
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .mouseMoved,
                                                     .mouseEntered, .scrollWheel]) { event in
            if event.type == .mouseMoved {
                guard Date.now.timeIntervalSince(lastMove) > 1 else { return event }
                lastMove = .now
            }
            write("event \(event.type.rawValue) window=\(event.window?.title ?? "nil") loc=\(event.locationInWindow)")
            return event
        }
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didMoveNotification, object: nil, queue: .main) { note in
            let w = note.object as? NSWindow
            write("window moved \(w?.title ?? "?") frame=\(w?.frame ?? .zero)")
        }
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in write("app active") }
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in write("app inactive") }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            for w in NSApp.windows {
                write("window \(w.title) class=\(type(of: w)) level=\(w.level.rawValue) visible=\(w.isVisible) ignoresMouse=\(w.ignoresMouseEvents) frame=\(w.frame) canKey=\(w.canBecomeKey)")
            }
        }
    }

    static func write(_ line: String) {
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        handle.seekToEndOfFile()
        handle.write(Data("\(Date().formatted(.dateTime.hour().minute().second())) \(line)\n".utf8))
        try? handle.close()
    }
}
#endif
