import AppKit
import SwiftUI

/// Lets the user drag the height of the Settings window and names it “Settings” (the system adds the name of the app).
///
/// The window of the `Settings` scene has no resize control whatever the frame of its content says, so the style of
/// the window is set here. The width stays the one of the tabs.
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
            apply()
        }

        func apply() {
            guard let window else { return }
            if window.title != title { window.title = title }
            window.styleMask.insert(.resizable)
            window.contentMinSize = NSSize(width: width, height: minHeight)
            window.contentMaxSize = NSSize(width: width, height: .greatestFiniteMagnitude)
            // Zoom would stretch the window over the screen: the green button stays off.
            window.standardWindowButton(.zoomButton)?.isEnabled = false
        }
    }
}
