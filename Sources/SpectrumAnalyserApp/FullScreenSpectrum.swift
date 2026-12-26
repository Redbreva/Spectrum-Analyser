import AppKit
import SwiftUI

/// Shows only the spectrum, filling the screen. The top bar comes back while the pointer is moving.
@MainActor @Observable
final class FullScreenSpectrum {
    private(set) var isOn = false
    private(set) var showsControls = false

    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var madeWindowFullScreen = false      // or it already was
    @ObservationIgnored private var changingSince: Date?              // macOS is animating the window
    @ObservationIgnored private var pointer = CGPoint(x: -1, y: -1)
    @ObservationIgnored private var lastMoved = Date()
    @ObservationIgnored private var openMenus = 0
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var awake: NSObjectProtocol?
    static let barHeight: CGFloat = 46
    private static let hideAfter = 2.5

    func attach(_ w: NSWindow) {
        guard window !== w else { return }
        window = w
        func on(_ name: Notification.Name, _ object: Any?, _ act: @escaping @MainActor (FullScreenSpectrum) -> Void) {
            NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { act(self) } }
            }
        }
        on(NSWindow.willEnterFullScreenNotification, w) { $0.changingSince = Date() }
        on(NSWindow.didEnterFullScreenNotification, w) { $0.changingSince = nil }
        on(NSWindow.willExitFullScreenNotification, w) { $0.changingSince = Date(); $0.finish() }   // however it was asked for
        on(NSWindow.didExitFullScreenNotification, w) { $0.changingSince = nil }
        on(NSMenu.didBeginTrackingNotification, nil) { $0.openMenus += 1 }
        on(NSMenu.didEndTrackingNotification, nil) { $0.openMenus = max(0, $0.openMenus - 1); $0.lastMoved = Date() }
    }

    func toggle() {
        // macOS ignores a second request while the window is still moving.
        if let t = changingSince, Date().timeIntervalSince(t) < 2 { return }
        guard let window else { return }
        let isFull = window.styleMask.contains(.fullScreen)
        if isOn {
            finish()
            if madeWindowFullScreen && isFull { window.toggleFullScreen(nil) }
        } else {
            begin(window)
            madeWindowFullScreen = !isFull
            if !isFull { window.toggleFullScreen(nil) }
        }
    }

    /// Stands in for the real thing when pictures are made for the documentation.
    func pretend(controls: Bool) { isOn = true; showsControls = controls }

    private func begin(_ window: NSWindow) {
        isOn = true
        showsControls = true                          // briefly, to show the way back
        lastMoved = Date()
        pointer = CGPoint(x: -1, y: -1)               // where it was last time no longer matters
        window.acceptsMouseMovedEvents = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .mouseMoved, .leftMouseDown, .leftMouseDragged]) { [weak self] e in
            let isEscape = e.type == .keyDown && e.keyCode == 53, isKey = e.type == .keyDown, p = e.locationInWindow
            let used = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                if isEscape { self.toggle(); return true }
                if !isKey { self.moved(to: p) }
                return false
            }
            return used ? nil : e
        }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        keepAwake(true)
    }

    private func finish() {
        guard isOn else { return }
        isOn = false
        showsControls = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        timer?.invalidate()
        timer = nil
        keepAwake(false)
        NSCursor.setHiddenUntilMouseMoves(false)
    }

    private func moved(to p: CGPoint) {
        guard hypot(p.x - pointer.x, p.y - pointer.y) >= 1 else { return }     // not a real movement
        pointer = p
        lastMoved = Date()
        if !showsControls { showsControls = true }
    }

    private func tick() {
        guard showsControls, openMenus == 0, Date().timeIntervalSince(lastMoved) > Self.hideAfter else { return }
        let height = window?.contentView?.bounds.height ?? 0
        if pointer.y > height - Self.barHeight, pointer.y <= height { return }      // resting on the bar
        showsControls = false
        NSCursor.setHiddenUntilMouseMoves(true)
    }

    /// Holds off sleep, the display turning off and the screen saver for as long as full screen lasts. It does
    /// not depend on music playing: the screen saver would start the moment a long-idle Mac reached a pause.
    private func keepAwake(_ on: Bool) {
        if on, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled],
                                                          reason: "Showing the spectrum full screen")
        } else if !on, let a = awake {
            ProcessInfo.processInfo.endActivity(a)
            awake = nil
        }
    }
}

/// Reports the window a view is in.
struct WindowFinder: NSViewRepresentable {
    let found: @MainActor (NSWindow) -> Void
    final class Finder: NSView {
        var found: (@MainActor (NSWindow) -> Void)?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if let window { found?(window) } }
    }
    func makeNSView(context: Context) -> Finder { let v = Finder(); v.found = found; return v }
    func updateNSView(_ view: Finder, context: Context) {}
}
