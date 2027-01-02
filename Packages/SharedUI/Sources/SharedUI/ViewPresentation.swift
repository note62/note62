import CoreTransferable
import Foundation
import TasksKit
import UniformTypeIdentifiers
import VaultKit
import ViewsKit

// What the views of notes (docs/18) need on both platforms: the texts, what a drag carries and what a card says.

/// What is dragged in a view: a card of a board or a task of the calendar (its identity, docs/07).
public struct ViewDragItem: Codable, Transferable {
    public let id: String
    /// The vault the item comes from: ids are paths, so a view of another vault must not accept it.
    public let vault: UUID
    /// What the source view showed when the drag started (`ViewPanelModel.dragSnapshot()`): the drop builds its
    /// edit from it, so a change of the note during the drag is refused, not overwritten.
    public let snapshot: UUID

    public init(id: String, vault: UUID, snapshot: UUID) {
        self.id = id
        self.vault = vault
        self.snapshot = snapshot
    }

    public static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

/// The texts of a shown view that are not literals in a view.
public enum ViewMessages {
    public static func lane(_ id: String?, by grouping: KanbanGrouping) -> String {
        guard let id else { return String(localized: "No value") }
        if case .state = grouping {
            switch id {
            case "open": return TaskGroupText.open
            case "in-progress": return String(localized: "In Progress")
            case "done": return TaskGroupText.done
            case "cancelled": return String(localized: "Cancelled")
            case "postponed": return String(localized: "Postponed")
            default: break
            }
        }
        return id
    }

    public static func edit(_ error: ViewEditError) -> String {
        switch error {
        case .stale:
            String(localized: "The note changed since the view was loaded. Nothing was written.")
        case .invalidFrontmatter(_, let line, _):
            String(localized: "The frontmatter of the note is not valid YAML (line \(line)). Nothing was written.")
        case .structuredValue(let key):
            String(localized: "The property “\(key)” holds a nested value, which a view cannot edit.")
        case .taskNotFound:
            String(localized: "The task was not found where it was. Nothing was written.")
        case .noteBeingLocked:
            String(localized: "The note is being locked, so nothing was written.")
        case .previewNotEditable:
            String(localized: "A later occurrence of a recurring task cannot be moved; move the task itself.")
        case .invalidKey, .cannotRepresent, .taskEditFailed, .unknownCard, .unknownLane:
            String(localized: "The change cannot be written to the note.")
        }
    }

    /// A failure of an edit of a view: of the file, or of the note.
    public static func failure(_ error: any Error) -> String {
        if let error = error as? ViewEditError { return edit(error) }
        if case .notFound? = error as? VaultError { return String(localized: "The note no longer exists.") }
        return (error as NSError).localizedDescription
    }

    public static func load(_ failure: ViewPanelModel.LoadFailure) -> String {
        switch failure {
        case .noIndex: String(localized: "The index of the vault is not available, so the view cannot be built.")
        case .failed(let message): message
        }
    }
}

extension KanbanCard {
    /// A task that is open and past its date (a time that has come counts today), like the list of tasks.
    public func isOverdue(now: Date = Date()) -> Bool {
        guard let due, line != nil, taskState != .done, taskState != .cancelled, taskState != .postponed,
            let today = TaskDates.day(now)
        else { return false }
        if due.day < today { return true }
        guard due.day == today, let second = due.secondOfDay else { return false }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: now)
        return second <= ((parts.hour ?? 0) * 60 + (parts.minute ?? 0)) * 60
    }

    /// The date of the card as the due date of a task.
    public var taskDue: TaskDue? {
        due.map { date in
            TaskDue(
                date: date.day,
                time: date.secondOfDay.flatMap { TaskTime(hour: $0 / 3600, minute: $0 % 3600 / 60) })
        }
    }
}

extension ViewPanelModel {
    /// Moves a card from a menu or an accessibility action: the same edit a drag makes, from what is shown now.
    public func moveCard(_ cardID: String, toLane lane: String?) async {
        await moveCard(cardID, fromVault: vaultIdentity, snapshot: dragSnapshot(), toLane: lane)
    }
}

extension VaultSession {
    /// Whether the place before the shown note in the history is a view: the platform without tabs offers a way back.
    public var hasViewBehindNote: Bool {
        guard openView == nil, let history = activeTab?.history, history.index > 0 else { return false }
        return history.entries[history.index - 1].view != nil
    }

    /// The view shown now, as a place that can be shown again.
    public var shownViewTarget: ViewTarget? { openView == nil ? nil : activeTab?.view }

    /// Shows the view again. `false` when it cannot be shown any more (a saved view that is gone).
    public func showAgain(_ target: ViewTarget) -> Bool {
        if shownViewTarget != target { openInTab(target) }
        return openView != nil
    }

    /// A model of an unsaved view that the caller keeps itself (the board in the tasks tab of the phone).
    public func detachedViewModel(_ kind: NewViewKind) -> ViewPanelModel? {
        guard case .success(let definition) = ViewDefinition.parse(block: kind.template) else { return nil }
        let model = ViewPanelModel(vault: vault, index: index, definition: definition, now: now)
        model.isBeingLocked = { [weak self] in self?.isHeldByMove($0) ?? false }
        return model
    }

    /// The same for a saved view: a copy of it, not the view of a tab. `nil` when it cannot be read.
    public func detachedViewModel(saved name: String) -> ViewPanelModel? {
        guard let saved = try? SavedViewStore(vault: vault).load(name: name),
            case .success(let definition) = saved.parsedDefinition()
        else { return nil }
        let model = ViewPanelModel(
            vault: vault, index: index, definition: definition, name: name.precomposedStringWithCanonicalMapping,
            sourceText: saved.definition, now: now)
        model.isBeingLocked = { [weak self] in self?.isHeldByMove($0) ?? false }
        return model
    }

    /// Evaluates a model kept by the caller again, with the index that may have been opened since. A saved view
    /// follows its file; one that was deleted stays shown as not saved.
    public func reload(detached model: ViewPanelModel) async {
        model.index = index
        if let name = model.name {
            do {
                let current = try SavedViewStore(vault: vault).load(name: name).definition
                if let saved = model.savedText, !current.utf8.elementsEqual(saved.utf8) {
                    await model.adoptFileText(current)
                }
            } catch SavedViewError.notFound {
                model.didDelete()
            } catch {
                // A file that cannot be read now: the view stays as it was.
            }
        }
        await model.reload()
    }
}
