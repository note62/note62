import AppKit
import SharedUI
import SwiftUI

extension SidebarSection {
    /// The area of `SidebarFollow` this section is, `nil` for the sections that show no content of the middle.
    var area: SidebarArea? {
        switch self {
        case .files: .files
        case .tasks: .tasks
        case .views: .views
        case .favorites, .tags: nil
        }
    }

    init(_ area: SidebarArea) {
        switch area {
        case .files: self = .files
        case .tasks: self = .tasks
        case .views: self = .views
        }
    }
}

extension SidebarFollow {
    /// The area the panel moves to for what the middle column shows now; `nil` keeps the panel as it is.
    @MainActor func target(in session: VaultSession, current: SidebarArea?, afterClick: Bool) -> SidebarArea? {
        let content = session.activeContent
        return afterClick
            ? areaAfterContentClick(content, current: current)
            : areaAfterContentChange(content, current: current, at: Date())
    }
}

/// Watches the mouse and the keyboard of the main window for the left panel that follows the content (docs/09,
/// #488): a click or a key in the panel means that what opens next comes from the panel, a click into the note
/// column means that the user works with the content. The events are only observed and go on.
@MainActor
final class PanelActivityMonitor {
    fileprivate weak var panel: NSView?
    fileprivate weak var content: NSView?
    private var token: Any?

    func start(panelUsed: @escaping @MainActor () -> Void, contentClicked: @escaping @MainActor () -> Void) {
        stop()
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .keyDown]
        token = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, let window = panel.window, event.window === window else {
                    return
                }
                if event.type == .keyDown {
                    if let responder = window.firstResponder as? NSView, responder.isDescendant(of: panel) {
                        panelUsed()
                    }
                } else if Self.frame(of: panel).contains(event.locationInWindow) {
                    panelUsed()
                } else if let content = self.content, Self.frame(of: content).contains(event.locationInWindow) {
                    contentClicked()
                }
            }
            return event
        }
    }

    func stop() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }

    private static func frame(of view: NSView) -> CGRect { view.convert(view.bounds, to: nil) }
}

/// A view without picture that tells the monitor where the panel or the content is.
private struct ActivityAnchor: NSViewRepresentable {
    enum Role { case panel, content }

    let monitor: PanelActivityMonitor
    let role: Role

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        attach(view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { attach(view) }

    private func attach(_ view: NSView) {
        switch role {
        case .panel: monitor.panel = view
        case .content: monitor.content = view
        }
    }
}

extension View {
    /// Marks the view as the left panel for `PanelActivityMonitor`.
    func marksPanel(for monitor: PanelActivityMonitor) -> some View {
        background { ActivityAnchor(monitor: monitor, role: .panel) }
    }

    /// Marks the view as the content column for `PanelActivityMonitor`.
    func marksContent(for monitor: PanelActivityMonitor) -> some View {
        background { ActivityAnchor(monitor: monitor, role: .content) }
    }
}
