import Foundation
import Observation
import TasksKit

/// The state of the Properties of the open note and the changes of them (docs/09), shared by the right panel of the
/// Mac and the sheet of the iPhone and the iPad. Every change is an edit of the open editor
/// (`OpenNote.editProperties`); nothing is written to the disk behind it.
@MainActor
@Observable
public final class NotePropertiesModel {
    public private(set) var state: PropertiesState = .none
    /// The last change was refused (it would have damaged the text), so it was not applied.
    public private(set) var isRefused = false
    /// The note `state` was read from.
    @ObservationIgnored public private(set) var notePath: String?
    /// What is typed in a field and not written yet, by the key of the property.
    private var drafts: [String: Draft] = [:]
    /// What is typed in the field that adds items to a list, by the key of the property.
    private var itemDrafts: [String: String] = [:]
    /// The revision of the path changes that ``follow(_:)`` has seen.
    @ObservationIgnored private var seenPathChange: Int?

    private struct Draft {
        /// What the field showed when the typing started: an untouched field writes nothing.
        var base: String
        var text: String
    }

    public init() {}

    /// Reads the frontmatter of `note`; another note drops what was typed for the previous one.
    public func read(_ note: OpenNote?) {
        if note?.path != notePath {
            drafts = [:]
            itemDrafts = [:]
            isRefused = false
            notePath = note?.path
        }
        state = note.map { FrontmatterEditing.state(of: $0.editor.text) } ?? .none
    }

    /// Keeps the sheet over the note with its note: after a rename or a move it goes on with what was typed, at the
    /// new path. `false`: that note is not in the editor any more (locked, deleted, another one was opened), so the
    /// sheet closes; what was typed is dropped and never written.
    public func follow(_ session: VaultSession) -> Bool {
        let change = session.pathChange
        if let seenPathChange, change.revision != seenPathChange, let path = notePath {
            notePath = VaultSession.moved(path, by: change.moves.map { ($0.from, $0.to) })
        }
        seenPathChange = change.revision
        session.pendingForms.add(self)
        let stays =
            switch session.note {
            case .locked, .none: false
            // A note that stopped being readable keeps its editor while it has unsaved changes.
            case .failed(let path, _): session.openNote?.path == path && (notePath == nil || notePath == path)
            case .loading(let path), .loaded(let path, _): notePath == nil || notePath == path
            }
        guard stays else {
            drafts = [:]
            itemDrafts = [:]
            return false
        }
        // While the note is read from its new place there is no editor yet: the sheet shows what it had.
        if let note = session.openNote, notePath == nil || notePath == note.path { read(note) }
        return true
    }

    /// Applies a change to `note` as one edit of its editor.
    public func apply(_ change: (String) -> String?, to note: OpenNote) {
        // A refused change (nil) is told to the user; an unchanged text is not a refusal.
        isRefused = change(note.editor.text) == nil
        note.editProperties(change)
        // The change shows at once, not after the pause of the reading.
        state = FrontmatterEditing.state(of: note.editor.text)
        notePath = note.path
    }

    // MARK: Changes of the note that was read

    /// The open note when it is still the one that was read: a change never lands in another note.
    private func target(in session: VaultSession) -> OpenNote? {
        session.openNote.flatMap { $0.path == notePath ? $0 : nil }
    }

    public func set(_ value: PropertyValue, for key: String, in session: VaultSession) {
        // A value chosen by a control replaces what is being typed for it.
        drafts[key] = nil
        guard let note = target(in: session) else { return }
        apply({ FrontmatterEditing.setting(value, for: key, in: $0) }, to: note)
    }

    public func remove(_ key: String, in session: VaultSession) {
        drafts[key] = nil
        itemDrafts[key] = nil
        guard let note = target(in: session) else { return }
        apply({ FrontmatterEditing.removing(key, from: $0) }, to: note)
    }

    public func add(_ kind: NewPropertyKind, named key: String, in session: VaultSession) {
        guard NewPropertyKind.problem(of: key, existing: state.properties.map(\.key)) == nil else { return }
        set(kind.defaultValue, for: key.trimmingCharacters(in: .whitespaces), in: session)
    }

    // MARK: Typing

    /// What the field of `property` shows: what is typed, else the value of the note.
    public func fieldText(of property: Property, locale: Locale = .current) -> String {
        drafts[property.key]?.text ?? property.value.fieldText(locale: locale) ?? ""
    }

    public func type(_ text: String, in property: Property, locale: Locale = .current) {
        let base = drafts[property.key]?.base ?? property.value.fieldText(locale: locale) ?? ""
        // A field that only writes back what it shows (the Mac does on focus) is not typing.
        if drafts[property.key] == nil, text == base { return }
        drafts[property.key] = Draft(base: base, text: text)
    }

    /// Writes what was typed in the field of `key` (Return, leaving the field). A number or date that cannot be read
    /// is dropped and the field shows the previous value again.
    public func commit(_ key: String, in session: VaultSession, locale: Locale = .current) {
        // Without the editor of the note (it is being read again) the typed text is kept for later.
        guard let note = target(in: session), let draft = drafts.removeValue(forKey: key), draft.text != draft.base,
            // The property as it is now: one that was removed meanwhile must not come back.
            let property = FrontmatterEditing.state(of: note.editor.text).properties.first(where: { $0.key == key }),
            let value = property.value.typed(draft.text, locale: locale), value != property.value
        else { return }
        set(value, for: key, in: session)
    }

    public func itemText(of key: String) -> String { itemDrafts[key] ?? "" }

    public func typeItem(_ text: String, in key: String) { itemDrafts[key] = text }

    /// Adds what was typed to the list or the tags of `key`, as they are in the note now.
    public func commitItem(_ key: String, in session: VaultSession) {
        guard let note = target(in: session), let text = itemDrafts.removeValue(forKey: key),
            let property = FrontmatterEditing.state(of: note.editor.text).properties.first(where: { $0.key == key })
        else { return }
        switch property.value {
        case .list(let items):
            PropertyChips.adding(text, to: items, isTags: false).map { set(.list($0), for: key, in: session) }
        case .tags(let items):
            PropertyChips.adding(text, to: items, isTags: true).map { set(.tags($0), for: key, in: session) }
        default: return
        }
    }

    /// The sheet closes: what was typed and not confirmed is not lost.
    public func commitAll(in session: VaultSession, locale: Locale = .current) {
        for key in drafts.keys.sorted() { commit(key, in: session, locale: locale) }
        for key in itemDrafts.keys.sorted() { commitItem(key, in: session) }
    }
}

extension VaultSession {
    /// Writes what was typed outside the editor and not confirmed yet (the properties, a task, a cell, a field of a
    /// view query), before the window leaves what is shown: a tap or a shortcut does not take the focus from a field.
    func commitPendingForms() {
        for form in pendingForms.allObjects { form.commitAll(in: self) }
        for edit in fieldEdits { edit.commit() }
    }
}

extension PropertyValue {
    /// The text of the value in a text field; nil for a value that is not typed as text.
    public func fieldText(locale: Locale = .current) -> String? {
        switch self {
        case .text(let text), .number(let text), .dateTime(let text), .link(let text): text
        case .date(let text): TaskDate(text).map { PropertyDateText.text(for: $0, locale: locale) } ?? text
        case .bool, .list, .tags, .unsupported: nil
        }
    }

    /// The value that the text typed in the field gives; nil when it cannot be read as this type.
    public func typed(_ input: String, locale: Locale = .current) -> PropertyValue? {
        switch self {
        case .text: .text(input)
        case .link: .link(input)
        case .number: FrontmatterEditing.isNumber(input) ? .number(input) : nil
        case .date: PropertyDateText.date(from: input, locale: locale).map { .date($0.description) }
        case .dateTime: FrontmatterEditing.isTimestamp(input) ? .dateTime(input) : nil
        case .bool, .list, .tags, .unsupported: nil
        }
    }
}

/// The types a new property can have.
public enum NewPropertyKind: String, CaseIterable, Identifiable, Sendable {
    case text
    case number
    case date
    case checkbox
    case list
    case tags

    public var id: String { rawValue }

    public var defaultValue: PropertyValue {
        switch self {
        case .text: .text("")
        case .number: .number("0")
        case .date: .date((TaskDates.day(Date())?.description ?? "1970-01-01"))
        case .checkbox: .bool(false)
        case .list: .list([])
        case .tags: .tags([])
        }
    }

    public enum NameProblem: Equatable, Sendable {
        case empty
        case exists
        case unusable
    }

    /// Why a property cannot have this name; nil when it can.
    public static func problem(of name: String, existing: [String]) -> NameProblem? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return .empty }
        if existing.contains(trimmed) { return .exists }
        if !FrontmatterEditing.isValidKey(trimmed) { return .unusable }
        return nil
    }
}

/// The items of a list or of tags.
public enum PropertyChips {
    /// The items after the typed text was added (commas split several, tags also spaces and `#`); nil when the text
    /// has no item.
    public static func adding(_ text: String, to items: [String], isTags: Bool) -> [String]? {
        let words = text.split(whereSeparator: { $0 == "," || (isTags && $0.isWhitespace) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .map { isTags && $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }
            .filter { !$0.isEmpty }
        return words.isEmpty ? nil : items + words
    }
}
