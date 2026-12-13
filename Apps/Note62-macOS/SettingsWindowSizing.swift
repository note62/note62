import AppKit
import SwiftUI

/// Lets the user drag the height of the Settings window and names it “Settings” (the system adds the name of the app).
///
/// The window of the `Settings` scene has no resize control whatever the frame of its content says, and the scene
/// takes the control away again whenever it updates the window: setting the style once does nothing. The style and
/// the limits are therefore watched and put back. The width stays the one of the tabs.
struct SettingsWindowSizing: NSViewRepresentable {
    let width: CGFloat
    let minHeight: CGFloat
    let title: String

    func makeNSView(context: Context) -> NSView { SizingView(width: width, minHeight: minHeight, title: title) }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? SizingView)?.apply()
    }

    private final class SizingView: NSView {
        private let width: CGFloat
        private let minHeight: CGFloat
        private let title: String
        private var titleObservation: NSKeyValueObservation?
        private var sizingObservations: [NSKeyValueObservation] = []

        init(width: CGFloat, minHeight: CGFloat, title: String) {
            self.width = width
            self.minHeight = minHeight
            self.title = title
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The scene writes its own title again when it updates: the window keeps ours.
            titleObservation = window?.observe(\.title) { [title] window, _ in
                MainActor.assumeIsolated {
                    if window.title != title { window.title = title }
                }
            }
            let reapply: @Sendable () -> Void = { [weak self] in
                MainActor.assumeIsolated { self?.apply() }
            }
            sizingObservations =
                window.map { window in
                    [
                        window.observe(\.styleMask) { _, _ in reapply() },
                        window.observe(\.contentMinSize) { _, _ in reapply() },
                        window.observe(\.contentMaxSize) { _, _ in reapply() },
                    ]
                } ?? []
            apply()
        }

        /// Writes what is not ours (and only that: the observers call this again for every write).
        func apply() {
            guard let window else { return }
            if window.title != title { window.title = title }
            if !window.styleMask.contains(.resizable) { window.styleMask.insert(.resizable) }
            let minimum = NSSize(width: width, height: minHeight)
            let maximum = NSSize(width: width, height: .greatestFiniteMagnitude)
            if window.contentMinSize != minimum { window.contentMinSize = minimum }
            if window.contentMaxSize != maximum { window.contentMaxSize = maximum }
            // Zoom would stretch the window over the screen: the green button stays off.
            window.standardWindowButton(.zoomButton)?.isEnabled = false
        }
    }
}
