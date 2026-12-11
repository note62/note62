import AppKit
import SwiftUI

/// Turns the title bar of the window into the top bar of the design (docs/09): no title, no system toolbar, the
/// window content reaches under it and the traffic lights sit in the middle of its 52 pt. As the background of the
/// top bar it is also the part of the window that drags it (a double click zooms, like a title bar does).
struct WindowChrome: NSViewRepresentable {
    static let barHeight: CGFloat = 52

    func makeNSView(context: Context) -> ChromeView { ChromeView() }
    func updateNSView(_ view: ChromeView, context: Context) {}

    final class ChromeView: NSView {
        private var observers: [any NSObjectProtocol] = []

        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.zoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.toolbar = nil
            let center = NotificationCenter.default
            for name in [
                NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
            ] {
                observers.append(
                    center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.placeTrafficLights() }
                    })
            }
            placeTrafficLights()
            // The system lays the title bar out again after the window appeared.
            DispatchQueue.main.async { [weak self] in self?.placeTrafficLights() }
        }

        /// The traffic lights in the vertical middle of the top bar, 18 pt from the left edge, 20 pt apart.
        private func placeTrafficLights() {
            guard let window, !window.styleMask.contains(.fullScreen),
                let close = window.standardWindowButton(.closeButton),
                let minimize = window.standardWindowButton(.miniaturizeButton),
                let zoom = window.standardWindowButton(.zoomButton),
                let titlebar = close.superview
            else { return }
            // Only the buttons move; the title bar itself keeps its place and size.
            let middle = titlebar.bounds.height - WindowChrome.barHeight / 2
            for (index, button) in [close, minimize, zoom].enumerated() {
                button.setFrameOrigin(NSPoint(x: 18 + CGFloat(index) * 20, y: middle - button.frame.height / 2))
            }
        }
    }
}
