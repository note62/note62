import AppKit
import SwiftUI

/// The size of the Settings window: a fixed width and a height the user changes.
enum SettingsWindowSize {
    static let width: CGFloat = 520
    static let minHeight: CGFloat = 420
    static let defaultHeight: CGFloat = 720
}

/// Makes the Settings window resizable in height and remembers the height.
///
/// A settings scene makes a window without the resize control. The view sits in the content of the window and,
/// once it is in one, adds the control, limits the resizing to the height and names the frame to save.
struct SettingsWindowResizing: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowProbe() }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class WindowProbe: NSView {
        private static let autosaveName = "Note62Settings"

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.styleMask.insert(.resizable)
            // Only the height changes: the zoom button and the edges of the sides do nothing to the width.
            window.contentMinSize = NSSize(width: SettingsWindowSize.width, height: SettingsWindowSize.minHeight)
            window.contentMaxSize = NSSize(width: SettingsWindowSize.width, height: .greatestFiniteMagnitude)
            if window.frameAutosaveName != Self.autosaveName {
                // The saved frame comes back when there is one; the default height stays otherwise.
                window.setFrameUsingName(Self.autosaveName)
                window.setFrameAutosaveName(Self.autosaveName)
            }
        }
    }
}
