/// What the list screen of Notes shows in the phone layout, chosen in the strip of icons above it (docs/09, "iPhone").
public enum NotesSection: String, CaseIterable, Hashable, Sendable {
    /// The tree of the vault.
    case files
    case favorites
    case recent
    case tags
    case views
    case search

    /// The place that opens Notes with this section, when it is in the bottom bar; the files have none but Notes.
    public var place: AppPlace? {
        switch self {
        case .files: nil
        case .favorites: .favorites
        case .recent: .recent
        case .tags: .tags
        case .views: .views
        case .search: .search
        }
    }

    /// The section that `place` is a shortcut to; `nil` for the places with a screen of their own, and for Notes.
    public init?(place: AppPlace) {
        guard let section = Self.allCases.first(where: { $0.place == place }) else { return nil }
        self = section
    }

    /// The same list in the column beside the rail of the iPad.
    public var column: ContentSection {
        switch self {
        case .files: .notes
        case .favorites: .favorites
        case .recent: .recent
        case .tags: .tags
        case .views: .views
        case .search: .search
        }
    }

    public init?(column: ContentSection) {
        guard let section = Self.allCases.first(where: { $0.column == column }) else { return nil }
        self = section
    }
}

/// The choice in the strip of Notes, and what the bottom bar makes of it: one screen with several ways in.
public struct NotesStrip: Equatable, Sendable {
    public static let storageKey = "phone.notesSections"

    /// The sections that were chosen, the last one first; never empty.
    private var chosen: [NotesSection]

    /// The tag whose notes are in the place of the tags; not stored.
    public private(set) var tag: String?

    /// A stored choice of another version of the app: a section this one does not know is left out.
    public init(stored: String = "") {
        var sections: [NotesSection] = []
        for name in stored.split(separator: ",") {
            guard let section = NotesSection(rawValue: String(name)), !sections.contains(section) else { continue }
            sections.append(section)
        }
        chosen = sections.isEmpty ? [.files] : sections
    }

    public var stored: String { chosen.map(\.rawValue).joined(separator: ",") }

    public var selected: NotesSection { chosen[0] }

    /// Shows the list of `section`; Tags with all the tags, also when the notes of one were there.
    public mutating func select(_ section: NotesSection) {
        chosen.removeAll { $0 == section }
        chosen.insert(section, at: 0)
        tag = nil
    }

    /// A tap on a tag: its notes take the place of the tags.
    public mutating func showNotes(of tag: String) {
        select(.tags)
        self.tag = tag
    }

    /// Whether the list of Notes is on screen. In a wide window (a large phone in landscape) it is beside the note
    /// unless it is hidden; a hidden list with no note beside it still counts, as there is nothing else to come back to.
    public static func showsList(isWide: Bool, isListHidden: Bool, isNoteOnTop: Bool, hasNote: Bool) -> Bool {
        isWide ? !(isListHidden && hasNote) : !isNoteOnTop
    }

    /// What a window keeps of `place` for a restart (``AppPlace/stored``). A note over the list of Notes comes back
    /// itself, so the list is then not kept.
    public func stored(on place: AppPlace, showsList: Bool) -> String {
        guard place == .notes else { return place.stored }
        return showsList ? selected.place?.stored ?? "" : ""
    }

    /// The place on screen after a restart that brings back `place`; selects its section when it is a list of Notes.
    public mutating func restore(_ place: AppPlace) -> AppPlace {
        guard let section = NotesSection(place: place) else { return place }
        select(section)
        return .notes
    }

    /// The item of `bar` that is marked while `place` is on screen: in Notes the one of the selected section, or Notes
    /// when that section is not in the bar. `nil`: the bar has no item for what is on screen, so More is marked.
    public func marked(on place: AppPlace, bar: [AppPlace]) -> AppPlace? {
        if place == .notes, let own = selected.place, bar.contains(own) { return own }
        return bar.contains(place) ? place : nil
    }

    /// What a tap on an item of the bar brings on screen.
    public enum Tap: Equatable, Sendable {
        /// The item has a screen of its own.
        case otherPlace
        /// Notes as it was left, which may be a note.
        case notesAsLeft
        /// The list of Notes: of another section than before, or the second tap on the marked item.
        case notesList
    }

    /// A tap on `item` of `bar` while `place` is on screen; selects the section it opens. Notes opens the section
    /// chosen last that has no item of its own in the bar.
    public mutating func tap(_ item: AppPlace, on place: AppPlace, bar: [AppPlace]) -> Tap {
        let section: NotesSection
        if item == .notes {
            section = chosen.first { $0.place.map(bar.contains) != true } ?? .files
        } else if let own = NotesSection(place: item) {
            section = own
        } else {
            return .otherPlace
        }
        // As it was left: also with the notes of a tag.
        if section == selected, place != .notes { return .notesAsLeft }
        select(section)
        return .notesList
    }
}
