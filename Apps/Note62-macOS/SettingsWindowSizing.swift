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
    /// The window of the Settings scene, once it was shown.
    @MainActor private(set) static weak var window: NSWindow?

    /// Closes the Settings window so that what was just asked for is in front; with a sheet open it stays, so that
    /// nothing typed is lost.
    @MainActor static func closeUnlessSheetOpen() {
        guard let window, window.isVisible, window.attachedSheet == nil else { return }
        window.close()
    }

    let minWidth: CGFloat
    let minHeight: CGFloat
    /// The content height the list needs; a window opened lower (a saved frame) is made this high (#910).
    let defaultHeight: CGFloat
    let title: String
    /// The background of the theme (`chrome.background`); a new one comes with every change of theme or appearance.
    let background: NSColor

    func makeNSView(context: Context) -> NSView {
        SizingView(
            minSize: NSSize(width: minWidth, height: minHeight), defaultHeight: defaultHeight, title: title,
            background: background)
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let view = view as? SizingView else { return }
        view.background = background
        view.apply()
    }

    private final class SizingView: NSView {
        private let minSize: NSSize
        private let defaultHeight: CGFloat
        private let title: String
        var background: NSColor
        private var observations: [NSKeyValueObservation] = []

        init(minSize: NSSize, defaultHeight: CGFloat, title: String, background: NSColor) {
            self.minSize = minSize
            self.defaultHeight = defaultHeight
            self.title = title
            self.background = background
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { SettingsWindowSizing.window = window }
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
            growToDefaultHeight()
        }

        /// A saved frame lower than the list needs is made as high as the default: the width and the top edge stay.
        private func growToDefaultHeight() {
            guard let window else { return }
            let content = window.contentRect(forFrameRect: window.frame)
            let wanted = SettingsWindowLayout.openingHeight(saved: content.height, default: defaultHeight)
            guard wanted > content.height else { return }
            var frame = window.frame
            let delta = wanted - content.height
            frame.size.height += delta
            frame.origin.y -= delta
            window.setFrame(window.constrainFrameRect(frame, to: window.screen), display: false)
        }

        func apply() {
            guard let window else { return }
            SettingsWindowStyle.apply(to: window, title: title, background: background, minSize: minSize)
        }
    }
}
