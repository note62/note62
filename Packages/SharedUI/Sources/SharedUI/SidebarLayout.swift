import CoreGraphics
import Foundation

/// Where the left panel of the Mac window is (docs/09): docked next to the note, hidden, or hidden with a floating
/// layer over the note that shows one section. Pure state and transitions, so that the rules are testable; the
/// window only reads it and draws.
///
/// The layer exists only while the panel is hidden. `isDocked` and `section` are what the window remembers between
/// launches; `layerOpen` never is.
public struct SidebarLayout<Section: Hashable & Sendable>: Equatable, Sendable {
    /// The panel is docked next to the note.
    public private(set) var isDocked: Bool
    /// The section the panel shows (docked, or in the layer).
    public private(set) var section: Section
    /// The floating layer is open (never while docked).
    public private(set) var layerOpen: Bool

    public init(isDocked: Bool, section: Section, layerOpen: Bool = false) {
        self.isDocked = isDocked
        self.section = section
        self.layerOpen = !isDocked && layerOpen
    }

    /// The section that is on screen now (docked or in the layer), `nil` when only the ribbon shows.
    public var shownSection: Section? { isDocked || layerOpen ? section : nil }

    /// A click on the icon of a section in the ribbon. Docked: another section replaces the shown one, the shown
    /// one changes nothing (the panel is hidden by the unpin button in its header). Hidden: the icon opens the
    /// layer with the section; the same icon again closes it, another one switches it.
    public mutating func tapSection(_ tapped: Section) {
        if isDocked {
            section = tapped
        } else if layerOpen && tapped == section {
            layerOpen = false
        } else {
            section = tapped
            layerOpen = true
        }
    }

    /// A click on Tasks in the ribbon (#1330). Returns whether Today is to be chosen: then the panel shows Tasks
    /// and an open layer stays. While the middle shows Today already, the click is a ``tapSection(_:)`` as before.
    public mutating func tapTasks(_ tasks: Section, shown: TaskViewKind?) -> Bool {
        guard shown != .today else {
            tapSection(tasks)
            return false
        }
        reveal(tasks)
        return true
    }

    /// The shortcut or the menu item (⌃⌘S): docks a hidden panel (the layer goes away), hides a docked one.
    public mutating func toggleDocked() {
        isDocked.toggle()
        layerOpen = false
    }

    /// The pin in the header of the layer: the panel stays docked.
    public mutating func pin() {
        isDocked = true
        layerOpen = false
    }

    /// The unpin button in the header of the docked panel: the panel hides; the ribbon opens it as a layer.
    public mutating func unpin() {
        isDocked = false
        layerOpen = false
    }

    /// An action that shows something in the panel (the folder of a breadcrumb, a note in the tree). A docked
    /// panel switches its section; a hidden one opens the layer and stays hidden.
    public mutating func reveal(_ target: Section) {
        section = target
        if !isDocked { layerOpen = true }
    }

    /// The panel follows the content in the middle (`SidebarFollow`): only the shown section changes. A hidden
    /// panel stays hidden and an open layer stays as it is.
    public mutating func follow(_ target: Section) {
        section = target
    }

    /// The content of the middle changed (a note or another item opened): the layer is not needed any more.
    public mutating func contentChanged() {
        layerOpen = false
    }

    /// A click outside the layer.
    public mutating func clickOutside() {
        layerOpen = false
    }

    /// Esc. While something inside the layer is being edited (a rename) the key belongs to that edit and the layer
    /// stays. Returns whether the layer took the key (it was open and closed).
    @discardableResult
    public mutating func escape(isEditingInside: Bool) -> Bool {
        guard layerOpen, !isEditingInside else { return false }
        layerOpen = false
        return true
    }

    /// Another vault in the window, or any other reason to drop the layer without touching the docked state.
    public mutating func closeLayer() {
        layerOpen = false
    }

    /// Whether a click at `point` is outside the layer, both in window coordinates. `layer` is the real frame of
    /// the layer; the strip to the left of it (the ribbon, whose icons toggle the layer themselves) does not count
    /// as outside at any height, but the status bar below the layer does.
    public static func isOutside(_ point: CGPoint, layer: CGRect) -> Bool {
        !layer.contains(point) && point.x >= layer.minX
    }
}
