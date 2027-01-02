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
        case .journals: .journals
        case .favorites, .recent, .tags: nil
        }
    }

    init(_ area: SidebarArea) {
        switch area {
        case .files: self = .files
        case .tasks: self = .tasks
        case .views: self = .views
        case .journals: self = .journals
        }
    }
}

extension SidebarFollow {
    /// The area the panel moves to for what the middle column shows now; `nil` keeps the panel as it is.
    @MainActor func target(in session: VaultSession, current: SidebarArea?, afterClick: Bool) -> SidebarArea? {
        afterClick
            ? areaAfterContentClick(session.activeContent, current: current)
            : areaAfterContentChange(in: session, current: current, at: Date())
    }
}

/// Watches the mouse and the keyboard of the main window for the left panel that follows the content (docs/09,
/// #488): a click or a key in the panel means that what opens next comes from the panel, a click into the note
/// column means that the user works with the content. The events are only observed and go on.
@MainActor
final class PanelActivityMonitor {
    /// The panel is nil while it is hidden and its layer closed; the content column is always there.
    fileprivate weak var panel: NSView?
    fileprivate weak var content: NSView?
    fileprivate weak var tabBar: NSView?
    /// The notice of the trash with Undo, while it is shown: it lies over the content and is no part of it (#1754).
    fileprivate weak var trashNotice: NSView?
    private var token: Any?

    /// `overlayActive` tells that the search or the palette covers the window: its clicks are not content clicks.
    func start(
        overlayActive: @escaping @MainActor () -> Bool, panelUsed: @escaping @MainActor () -> Void,
        contentClicked: @escaping @MainActor () -> Void
    ) {
        stop()
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .keyDown]
        token = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let content = self.content, let window = content.window, event.window === window else {
                    return
                }
                let panelFrame = self.panel.map(Self.frame(of:))
                if event.type == .keyDown {
                    // The anchor is a background of the panel, not its container: the focused control is in the
                    // panel when it lies within the frame of the anchor.
                    let responder = window.firstResponder as? NSView
                    if let panelFrame, let responder, panelFrame.contains(Self.frame(of: responder)) {
                        panelUsed()
                    }
                    return
                }
                let hit = PanelHit.classify(
                    event.locationInWindow, panel: panelFrame, content: Self.frame(of: content),
                    excluded: [self.tabBar, self.trashNotice].compactMap { $0 }.filter { $0.window === window }
                        .map(Self.frame(of:)),
                    overlayActive: overlayActive())
                switch hit {
                case .panel: panelUsed()
                case .content: contentClicked()
                case .other: break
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

extension EnvironmentValues {
    /// The monitor of the window, for what lies over its content (the notice of the trash).
    @Entry var panelActivity: PanelActivityMonitor?
}

/// A view without picture that tells the monitor where the panel or the content is.
private struct ActivityAnchor: NSViewRepresentable {
    enum Role { case panel, content, tabBar, trashNotice }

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
        case .tabBar: monitor.tabBar = view
        case .trashNotice: monitor.trashNotice = view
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

extension View {
    /// Marks the bar of the tabs: a click there activates a tab, and the content is followed after that.
    func marksTabBar(for monitor: PanelActivityMonitor) -> some View {
        background { ActivityAnchor(monitor: monitor, role: .tabBar) }
    }

    /// Marks the notice of the trash: a click on its Undo is no click into the content under it. `margin` is how far
    /// the card reaches around the view.
    func marksTrashNotice(for monitor: PanelActivityMonitor?, margin: CGFloat) -> some View {
        background {
            if let monitor { ActivityAnchor(monitor: monitor, role: .trashNotice).padding(-margin) }
        }
    }
}

extension MainWindowView {
    /// A click on the icon of a section in the ribbon. Tasks chooses Today too (#1330): the
    /// change of content that brings Today leaves the layer of this click open (`ribbonOpensToday`).
    func tapRibbon(_ section: SidebarSection) {
        guard section == .tasks else { return changeSidebar { $0.tapSection(section) } }
        var choosesToday = false
        changeSidebar { choosesToday = $0.tapTasks(section, shown: session.taskView?.kind) }
        guard choosesToday else { return }
        ribbonOpensToday = true
        session.showTaskView(.today)
    }
}
