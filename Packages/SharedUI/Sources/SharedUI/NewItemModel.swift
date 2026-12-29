import Foundation
import Observation
import VaultKit

/// What the "new item" dialog creates once the user has chosen the name.
public enum NewItemKind: Sendable, Equatable {
    case note
    /// A note rendered from the template at this path.
    case template(String)
    case diagram(DiagramFile)
    /// A new, empty template in the templates folder.
    case newTemplate
    /// A template made of the note at this path ("Save as Template").
    case saveAsTemplate(String)
    /// A note with a goal in the key `habit` (New Habit…).
    case habit

    /// The extension the file gets (without the dot).
    var fileExtension: String {
        switch self {
        case .note, .template, .newTemplate, .saveAsTemplate, .habit: "md"
        case .diagram(let language): language.defaultExtension
        }
    }
}

/// Why the typed name cannot be used.
public enum NewItemNameError: Sendable, Equatable {
    case empty
    /// Nothing is left of the name once the characters that do not work in a file name are dropped.
    case invalid
    /// A file of that name is in the folder already.
    case exists
}

/// The state of the dialog that asks for the name of a new note or diagram before the file is written (docs/09).
/// The name is checked as the rename dialog checks it (`VaultSession.fileName(forTitle:)`); a name that is taken in
/// the folder is refused, so the file is never numbered behind the user's back.
@MainActor
@Observable
public final class NewItemModel: Identifiable {
    public let id = UUID()
    public let kind: NewItemKind
    /// The folder of the new file (`""` is the vault itself).
    public let folder: String
    /// The user chose ``folder`` in its menu: a note from a template goes there, not to the `folder:` of the template.
    public let folderPicked: Bool
    public var name: String
    /// How often, for New Habit….
    public var habit = HabitDraft()
    public private(set) var isCreating = false
    /// Why the last ``create()`` of a note from a template made nothing.
    public private(set) var failure: TemplateNoteFailure?

    @ObservationIgnored private weak var session: VaultSession?

    init(session: VaultSession, kind: NewItemKind, folder: String, folderPicked: Bool = false) {
        self.session = session
        self.kind = kind
        self.folder = folder
        self.folderPicked = folderPicked
        name = String(localized: "Untitled")
    }

    /// The name without the extension the file gets anyway (`Plan.md` typed for a note is the note `Plan`).
    var baseName: String {
        var base = VaultSession.fileName(forTitle: name)
        let suffix = "." + kind.fileExtension
        if base.lowercased().hasSuffix(suffix) { base = String(base.dropLast(suffix.count)) }
        return base.trimmingCharacters(in: .whitespaces)
    }

    /// `nil` when the name can be used.
    public var error: NewItemNameError? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .empty }
        let base = baseName
        if base.isEmpty { return .invalid }
        return exists(base) ? .exists : nil
    }

    /// Why New Habit… makes nothing in ``folder``.
    public var habitRefusal: HabitFolderRefusal? {
        kind == .habit ? session?.habitRefusal(inFolder: folder) : nil
    }

    public var canCreate: Bool {
        error == nil && !isCreating && session != nil && habitRefusal == nil && (kind != .habit || habit.goal != nil)
    }

    /// The message under the field; `nil` when there is nothing to say (an empty name is not scolded).
    public var message: String? {
        switch error {
        case .invalid: String(localized: "The name cannot be used as a file name.")
        case .exists: String(localized: "A file with this name exists already in this folder.")
        case .empty, nil: nil
        }
    }

    /// Everything the dialog says under the field: what is wrong with the name and why the last ``create()`` made
    /// nothing.
    public var messages: [String] {
        let noDay = kind == .habit && habit.goal == nil ? String(localized: "Choose at least one day.") : nil
        return [habitRefusal?.message, message, noDay, failure?.message].compactMap { $0 }
    }

    private func exists(_ base: String) -> Bool {
        guard let session else { return false }
        var paths = [VaultPath.join(folder, base + "." + kind.fileExtension)]
        // A locked note of the name takes the name too (`B.md.n62lock`).
        if kind.fileExtension == "md" { paths.append(paths[0] + Vault.lockedSuffix) }
        return paths.contains { path in
            session.root.item(at: path) != nil
                || FileManager.default.fileExists(atPath: session.vault.rootURL.path + "/" + path)
        }
    }

    /// Writes the file and opens it to be written in (`VaultSession.openCreated`). Returns its path, or `nil` when the name is not usable or the write failed.
    @discardableResult
    public func create() async -> String? {
        guard canCreate, let session else { return nil }
        isCreating = true
        defer { isCreating = false }
        failure = nil
        let base = baseName
        switch kind {
        case .note: return await session.createNote(named: base, in: folder)
        case .template(let path):
            let made = await session.makeNote(
                fromTemplate: path, named: base, in: folder, folderPicked: folderPicked)
            switch made {
            case .success(let created): return created
            case .failure(let reason):
                failure = reason
                return nil
            }
        case .diagram(let language): return await session.createDiagram(language, named: base, in: folder)
        case .newTemplate: return await session.createNote(named: base, in: folder)
        case .saveAsTemplate(let path): return await session.saveAsTemplate(path, named: base)
        case .habit: return await session.createHabit(named: base, draft: habit, in: folder)
        }
    }
}

extension VaultSession {
    /// The dialog for a new note (or diagram) in `folder`, which is `newNoteFolder` unless said otherwise.
    public func newItemModel(_ kind: NewItemKind, in folder: String? = nil) -> NewItemModel {
        NewItemModel(session: self, kind: kind, folder: folder ?? newNoteFolder)
    }

    /// "New Note from Template" in the menu of `folder`.
    public func newItemModel(fromTemplate template: String, inPickedFolder folder: String) -> NewItemModel {
        NewItemModel(session: self, kind: .template(template), folder: folder, folderPicked: true)
    }

    /// The dialog "New Template": the note goes to the templates folder, which is made when it is missing.
    public func newTemplateModel() -> NewItemModel {
        NewItemModel(session: self, kind: .newTemplate, folder: settings.templatesFolder)
    }

    /// The dialog "Save as Template" for the note at `path`, with its name filled in; `nil` when the note cannot
    /// become a template.
    public func saveAsTemplateModel(for path: String) -> NewItemModel? {
        guard canSaveAsTemplate(path), let item = root.item(at: path) else { return nil }
        let model = NewItemModel(session: self, kind: .saveAsTemplate(path), folder: settings.templatesFolder)
        model.name = item.displayName
        return model
    }
}
