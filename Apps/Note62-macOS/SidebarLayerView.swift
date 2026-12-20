import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// The left panel as a floating layer over the note (docs/09): the same `SidebarView` as the docked panel, the
/// same width, drawn from the ribbon to the right with a hairline and a soft shadow. It takes no room, so the
/// note does not move. It is open only while the panel is hidden (`SidebarLayout`).
///
/// A click outside closes it (a local event monitor, which also sees the click that goes on to its target, so a
/// click on a tab or in the note still works); the ribbon is not outside, because its icons toggle the layer
/// themselves. Esc closes it unless a text is being edited inside. Keyboard focus moves into the layer when it
/// opens, and the window puts it back into the editor when the layer closes.
struct SidebarLayerView: View {
    let session: VaultSession
    let model: AppModel
    let section: SidebarSection
    let width: CGFloat
    @Binding var lockFlow: LockFlow?
    @Binding var refactor: RefactorModel?
    /// The pin in the header: docks the panel.
    let pin: () -> Void
    /// A click outside of the layer (and outside the ribbon).
    let clickedOutside: @MainActor () -> Void
    /// Esc; the flag says that a text field inside is being edited.
    let escape: (_ isEditing: Bool) -> Void
    /// Shows the notes with a tag (a search of the vault).
    let openTag: (String) -> Void
    @Environment(\.chrome) private var chrome
    @FocusState private var focused: Bool
    @State private var monitor = OutsideClickMonitor()

    var body: some View {
        SidebarView(
            session: session, model: model, section: section, width: width, lockFlow: $lockFlow,
            refactor: $refactor, pin: pin, takesFocus: true, openTag: openTag
        )
        .chromeArea(.sidebar)
        .overlay(alignment: .trailing) { ThinDivider(.vertical, palette: chrome) }
        // The shadow falls to the right only, over the note; the ribbon stays clean.
        .overlay(alignment: .trailing) {
            LinearGradient(
                colors: [chrome.text.opacity(0.16), chrome.text.opacity(0)], startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 9)
            .offset(x: 9)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.escape) {
            escape(Self.isEditingText)
            return Self.isEditingText ? .ignored : .handled
        }
        .background { MonitorAnchor(monitor: monitor) }
        .onAppear {
            // The tree takes the focus itself; the other sections have no field to focus, so the layer does.
            if section != .files { focused = true }
            monitor.start(handler: clickedOutside)
        }
        .onChange(of: section) { if section != .files { focused = true } }
        .onDisappear { monitor.stop() }
    }

    /// A text field inside has the keyboard (a field editor is the first responder): Esc ends that edit first.
    private static var isEditingText: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.isFieldEditor == true
    }
}

/// Watches the mouse buttons of the window that holds the layer.
@MainActor
final class OutsideClickMonitor {
    fileprivate weak var anchor: NSView?
    private var token: Any?

    /// Calls `handler` for a mouse button pressed in the window of the layer outside the frame of the layer (read
    /// from the anchor at the time of the click, so a resize or a full screen change is followed); the ribbon
    /// strip does not count (`SidebarLayout.isOutside`).
    func start(handler: @escaping @MainActor () -> Void) {
        stop()
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        token = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated {
                guard let anchor = self?.anchor, let window = anchor.window, event.window === window,
                    SidebarLayout<SidebarSection>.isOutside(
                        event.locationInWindow, layer: anchor.convert(anchor.bounds, to: nil))
                else { return }
                handler()
            }
            return event
        }
    }

    func stop() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }
}

/// A view without picture that tells the monitor which window it watches.
private struct MonitorAnchor: NSViewRepresentable {
    let monitor: OutsideClickMonitor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        monitor.anchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        monitor.anchor = view
    }
}
