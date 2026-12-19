import AppKit
import SharedUI
import SwiftUI

/// Turns the title bar of the window into the bars of the columns (docs/09): no title, no system toolbar, the
/// window content reaches under it and the traffic lights sit in the middle of the 40 pt of the first bar. It
/// draws nothing and takes no clicks; the bars drag the window with `WindowDragArea`.
struct WindowChrome: NSViewRepresentable {
    static let barHeight: CGFloat = 40
    /// The top bar of the Settings window: as high as the title bar of a system window, so the traffic lights have
    /// the same margin above and below.
    static let settingsBarHeight: CGFloat = SettingsWindowLayout.barHeight

    /// Height of the bar the traffic lights are centred in.
    var height: CGFloat = WindowChrome.barHeight

    /// Whether the window that holds this top bar is in full screen (the traffic lights are gone then).
    @Binding var isFullScreen: Bool

    func makeNSView(context: Context) -> ChromeView {
        let view = ChromeView()
        view.barHeight = height
        view.fullScreenChanged = { value in
            if isFullScreen != value { isFullScreen = value }
        }
        return view
    }

    func updateNSView(_ view: ChromeView, context: Context) {
        view.barHeight = height
        view.fullScreenChanged = { value in
            if isFullScreen != value { isFullScreen = value }
        }
    }

    /// Empty space that drags the window; a double click zooms it, like a title bar does.
    class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.zoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }

    final class ChromeView: NSView {
        private var observers: [any NSObjectProtocol] = []
        var fullScreenChanged: (Bool) -> Void = { _ in }
        var barHeight: CGFloat = WindowChrome.barHeight {
            didSet { if oldValue != barHeight { placeTrafficLights() } }
        }

        override var mouseDownCanMoveWindow: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            window.tabbingMode = .disallowed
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
            for (name, value) in [
                (NSWindow.willEnterFullScreenNotification, true), (NSWindow.didExitFullScreenNotification, false),
            ] {
                observers.append(
                    center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.fullScreenChanged(value) }
                    })
            }
            fullScreenChanged(window.styleMask.contains(.fullScreen))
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
            let middle = titlebar.bounds.height - barHeight / 2
            for (index, button) in [close, minimize, zoom].enumerated() {
                let x = SettingsWindowLayout.buttonsLeading + CGFloat(index) * SettingsWindowLayout.buttonsPitch
                button.setFrameOrigin(NSPoint(x: x, y: middle - button.frame.height / 2))
            }
        }
    }
}

/// A part of the top of the window that only drags it (the traffic lights hang over it).
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowChrome.DragView { WindowChrome.DragView() }
    func updateNSView(_ view: WindowChrome.DragView, context: Context) {}
}

extension View {
    /// No title and no background of the system window toolbar. The title bar is the app's own top bar
    /// (`WindowChrome`); the toolbar background (a blur with the scroll edge effect) would be drawn over it
    /// and cover all but its bottom edge.
    func withoutWindowToolbarChrome() -> some View {
        toolbar(removing: .title)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
}
