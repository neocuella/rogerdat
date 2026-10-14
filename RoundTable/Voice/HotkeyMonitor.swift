import AppKit
import ApplicationServices

/// Push-to-talk on Right Option, held on its own. Watching keys while another app is in front needs
/// Accessibility permission; without it the key only works while Round Table is in front.
final class HotkeyMonitor {
    private static let rightOptionKeyCode: UInt16 = 61
    /// A shorter press is treated as a tap (or part of typing) and ignored.
    private static let minimumHold: TimeInterval = 0.25

    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}
    var onCancel: () -> Void = {}

    private var monitors: [Any] = []
    private var pressedAt: Date?
    private var otherKeyDuringHold = false

    static var hasAccessibility: Bool { AXIsProcessTrusted() }

    static func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func start() {
        stop()
        let flags: (NSEvent) -> Void = { [weak self] event in
            MainActor.assumeIsolated { self?.handleFlags(event) }
        }
        let keys: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { if self?.pressedAt != nil { self?.otherKeyDuringHold = true } }
        }
        // System-wide key watching only once Accessibility is granted. Asking for it without permission
        // made macOS stop delivering any events to the app (clicks, hovers, focus changes).
        if Self.hasAccessibility {
            if let m = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: flags) { monitors.append(m) }
            if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: keys) { monitors.append(m) }
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { flags($0); return $0 }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { keys($0); return $0 }) { monitors.append(m) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    private func handleFlags(_ event: NSEvent) {
        guard event.keyCode == Self.rightOptionKeyCode else {
            // Another modifier pressed with Right Option (e.g. a shortcut): not push-to-talk.
            if pressedAt != nil { otherKeyDuringHold = true }
            return
        }
        let down = event.modifierFlags.contains(.option)
        if down, pressedAt == nil {
            pressedAt = .now
            otherKeyDuringHold = false
            onPress()
        } else if !down, let start = pressedAt {
            pressedAt = nil
            if otherKeyDuringHold || Date.now.timeIntervalSince(start) < Self.minimumHold { onCancel() } else { onRelease() }
        }
    }
}
