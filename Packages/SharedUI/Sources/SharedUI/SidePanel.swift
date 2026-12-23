import Foundation
import Observation

// The outline, the links, the properties and the agent of the iPhone and the iPad (docs/09): beside the note in the
// inspector of the system where the window has room, otherwise in a sheet. This is the logic; the app draws it.

/// What can be shown, in the order of the tabs of the right panel of the Mac.
public enum SidePanelPart: String, CaseIterable, Identifiable, Sendable {
    case agent
    case outline
    case links
    case properties

    public var id: String { rawValue }

    /// Whether it describes the open note (the agent has something to say without one).
    public var describesNote: Bool { self != .agent }
}

public enum SidePanelPlace: Sendable {
    case panel
    case sheet
}

/// What a part that describes the note has to show, the same as on the Mac.
public enum SidePanelContent: Equatable, Sendable {
    case part
    /// Nothing is open, or the note is locked.
    case noNote
    /// A view, a list of tasks, an attachment, a diagram source or a data file: not a note.
    case notANote

    public static func of(_ part: SidePanelPart, hasNote: Bool, showsNonNote: Bool) -> SidePanelContent {
        guard part.describesNote else { return .part }
        if showsNonNote { return .notANote }
        return hasNote ? .part : .noNote
    }
}

public enum SidePanelPolicy {
    /// The width that the note needs beside the panel.
    public static let minimumNoteWidth: CGFloat = 440
    public static let widthRange: ClosedRange<CGFloat> = 300...480
    public static let defaultWidth: CGFloat = 340

    /// Where the parts open; nil while the window is not measured yet.
    public static func place(isPhone: Bool, isRegularWidth: Bool, windowWidth: CGFloat?) -> SidePanelPlace? {
        guard !isPhone, isRegularWidth else { return .sheet }
        guard let windowWidth else { return nil }
        return windowWidth >= minimumNoteWidth + widthRange.lowerBound ? .panel : .sheet
    }
}

/// What a window remembers about its panel: whether it is open, which part it shows and how wide it is.
public struct SidePanelMemory: Equatable, Sendable {
    public var isOpen: Bool
    public var part: SidePanelPart
    public var width: CGFloat

    public init(isOpen: Bool = false, part: SidePanelPart = .outline, width: CGFloat = SidePanelPolicy.defaultWidth) {
        self.isOpen = isOpen
        self.part = part
        self.width = width
    }

    public var stored: String { "\(isOpen ? 1 : 0),\(part.rawValue),\(Int(width.rounded()))" }

    public init?(stored: String) {
        let fields = stored.split(separator: ",").map(String.init)
        guard fields.count == 3, let part = SidePanelPart(rawValue: fields[1]), let width = Int(fields[2]) else {
            return nil
        }
        let range = SidePanelPolicy.widthRange
        self.init(
            isOpen: fields[0] == "1", part: part,
            width: min(max(CGFloat(width), range.lowerBound), range.upperBound))
    }
}

extension VaultSession {
    /// Whether a note is in the editor or being read, for example from its new place after a rename.
    public var hasNoteForPanel: Bool {
        if case .loading = note { return true }
        return openNote != nil
    }

    /// Whether the path in the editor changed because the note was renamed or moved.
    public func isRename(from old: String?, to new: String?) -> Bool {
        guard let old, let new, old != new else { return false }
        return VaultSession.moved(old, by: pathChange.moves.map { ($0.from, $0.to) }) == new
    }
}

/// Which part is open in one window, and whether in the panel or in a sheet.
@MainActor
@Observable
public final class SidePanelModel {
    public private(set) var place = SidePanelPlace.sheet
    public private(set) var isOpen = false
    public private(set) var part = SidePanelPart.outline
    public private(set) var width = SidePanelPolicy.defaultWidth
    /// Open, but waiting for the panel: restored into a narrow window, or left with nothing to show in a sheet.
    private var waitsForPanel = false

    /// The property that is being added (its kind and the typed name). It is kept here so that it is not lost when
    /// the properties move between the panel and a sheet.
    public var addedKind: NewPropertyKind?
    public var addedName = ""

    public init() {}

    public var panelPart: SidePanelPart? { place == .panel && isOpen ? part : nil }

    public var sheetPart: SidePanelPart? { place == .sheet && isOpen && !waitsForPanel ? part : nil }

    public var memory: SidePanelMemory { SidePanelMemory(isOpen: isOpen, part: part, width: width) }

    /// A restored window shows its panel again, but a narrow one does not start with a sheet over the note.
    public func restore(_ memory: SidePanelMemory) {
        part = memory.part
        width = memory.width
        isOpen = memory.isOpen
        waitsForPanel = place == .sheet
    }

    public func show(_ part: SidePanelPart) {
        self.part = part
        isOpen = true
        waitsForPanel = false
    }

    /// The shortcuts of the Mac: shows the part, or hides it when it is shown already.
    public func toggle(_ part: SidePanelPart) {
        if (panelPart ?? sheetPart) == part { close() } else { show(part) }
    }

    public func close() {
        isOpen = false
        forgetAddedProperty()
    }

    /// The window changed its size. What is open moves with it.
    public func move(to place: SidePanelPlace, hasNote: Bool) {
        guard place != self.place else { return }
        self.place = place
        waitsForPanel = place == .sheet && isOpen && part.describesNote && !hasNote
    }

    /// Another path in the editor, or none. The panel follows it; a sheet of the previous note closes. The sheet of
    /// the properties decides for itself (`NotePropertiesModel.follow`): it stays with its note through a rename.
    public func noteChanged(renamed: Bool = false) {
        if !renamed { forgetAddedProperty() }
        if let shown = sheetPart, shown.describesNote, shown != .properties { isOpen = false }
    }

    /// The width the user dragged the panel to.
    public func resize(to width: CGFloat) {
        if place == .panel, SidePanelPolicy.widthRange.contains(width) { self.width = width }
    }

    public func forgetAddedProperty() {
        addedKind = nil
        addedName = ""
    }
}
