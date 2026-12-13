import AppKit
import SwiftUI

/// Lets the user drag the height of the Settings window.
///
/// The window of the `Settings` scene has no resize control whatever the frame of its content says, so the style of
/// the window is set here. The width stays the one of the tabs.
struct SettingsWindowSizing: NSViewRepresentable {
    let width: CGFloat
    let minHeight: CGFloat

    func makeNSView(context: Context) -> NSView { SizingView(width: width, minHeight: minHeight) }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? SizingView)?.apply()
    }

    private final class SizingView: NSView {
        private let width: CGFloat
        private let minHeight: CGFloat

        init(width: CGFloat, minHeight: CGFloat) {
            self.width = width
            self.minHeight = minHeight
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            guard let window else { return }
            window.styleMask.insert(.resizable)
            window.contentMinSize = NSSize(width: width, height: minHeight)
            window.contentMaxSize = NSSize(width: width, height: .greatestFiniteMagnitude)
            // Zoom would stretch the window over the screen: the green button stays off.
            window.standardWindowButton(.zoomButton)?.isEnabled = false
        }
    }
}
