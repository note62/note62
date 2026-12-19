import AppKit
import SharedUI
import SwiftUI

/// Makes the window of the `Settings` scene an ordinary window (`SettingsWindowStyle`, #896): the system title
/// “Settings” (the system adds the name of the app in the Window menu), the title bar in the background colour of
/// the theme, a resize control and a minimum size.
///
/// The window of the `Settings` scene has no resize control whatever the frame of its content says, and the scene
/// takes the control away again and writes its own title whenever it updates the window: setting the style once does
/// nothing. The style, the title and the limits are therefore watched and put back.
struct SettingsWindowSizing: NSViewRepresentable {
    let minWidth: CGFloat
    let minHeight: CGFloat
    let title: String
    /// The background of the theme (`chrome.background`); a new one comes with every change of theme or appearance.
    let background: NSColor

    func makeNSView(context: Context) -> NSView {
        SizingView(minSize: NSSize(width: minWidth, height: minHeight), title: title, background: background)
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let view = view as? SizingView else { return }
        view.background = background
        view.apply()
    }

    private final class SizingView: NSView {
        private let minSize: NSSize
        private let title: String
        var background: NSColor
        private var observations: [NSKeyValueObservation] = []

        init(minSize: NSSize, title: String, background: NSColor) {
            self.minSize = minSize
            self.title = title
            self.background = background
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let reapply: @Sendable () -> Void = { [weak self] in
                MainActor.assumeIsolated { self?.apply() }
            }
            observations =
                window.map { window in
                    [
                        window.observe(\.title) { _, _ in reapply() },
                        window.observe(\.styleMask) { _, _ in reapply() },
                        window.observe(\.contentMinSize) { _, _ in reapply() },
                        window.observe(\.contentMaxSize) { _, _ in reapply() },
                    ]
                } ?? []
            apply()
        }

        func apply() {
            guard let window else { return }
            SettingsWindowStyle.apply(to: window, title: title, background: background, minSize: minSize)
        }
    }
}
