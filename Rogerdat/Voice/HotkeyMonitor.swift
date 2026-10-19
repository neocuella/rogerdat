import AppKit
import ApplicationServices

/// Push-to-talk on Right Option, held on its own. Watching keys while another app is in front needs
/// Accessibility permission; without it the key only works while Rogerdat is in front.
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
        // System-wide key watching only once Accessibility is granted. Through a listen-only event tap on its
        // own thread: NSEvent's global monitor for modifier keys stopped the app from getting any clicks once
        // Accessibility was on (macOS 27), and asking without permission did the same.
        if Self.hasAccessibility {
            tap = GlobalKeyTap { [weak self] keyCode, flags, isFlags in
                DispatchQueue.main.async {
                    guard let self else { return }
                    // The app's own windows already report through the local monitors below.
                    guard !NSApp.isActive else { return }
                    if isFlags { self.handle(keyCode: keyCode, optionDown: flags.contains(.maskAlternate)) }
                    else if self.pressedAt != nil { self.otherKeyDuringHold = true }
                }
            }
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { flags($0); return $0 }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { keys($0); return $0 }) { monitors.append(m) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        tap?.stop()
        tap = nil
    }

    private var tap: GlobalKeyTap?

    private func handleFlags(_ event: NSEvent) {
        handle(keyCode: event.keyCode, optionDown: event.modifierFlags.contains(.option))
    }

    private func handle(keyCode: UInt16, optionDown: Bool) {
        guard keyCode == Self.rightOptionKeyCode else {
            // Another modifier pressed with Right Option (e.g. a shortcut): not push-to-talk.
            if pressedAt != nil { otherKeyDuringHold = true }
            return
        }
        let down = optionDown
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

/// Watches key presses in every app with a listen-only Quartz event tap (it can't hold up or change any
/// event), run on its own thread. Needs Accessibility.
/// Off the main actor throughout: its callback runs on the tap's own thread (a main-actor check there crashed).
private nonisolated final class GlobalKeyTap: @unchecked Sendable {
    typealias Handler = @Sendable (_ keyCode: UInt16, _ flags: CGEventFlags, _ isFlagsChange: Bool) -> Void

    private let handler: Handler
    private var port: CFMachPort?
    private var loop: CFRunLoop?

    init(handler: @escaping Handler) {
        self.handler = handler
        let thread = Thread { [weak self] in self?.run() }
        thread.name = "Rogerdat key tap"
        thread.start()
    }

    private func run() {
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                           eventsOfInterest: CGEventMask(mask), callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<GlobalKeyTap>.fromOpaque(info).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let port = tap.port { CGEvent.tapEnable(tap: port, enable: true) }
            } else {
                let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                tap.handler(code, event.flags, type == .flagsChanged)
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: me) else { return }
        self.port = port
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        loop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(loop, source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        CFRunLoopRun()
    }

    func stop() {
        if let port { CGEvent.tapEnable(tap: port, enable: false); CFMachPortInvalidate(port) }
        if let loop { CFRunLoopStop(loop) }
        port = nil
        loop = nil
    }
}
