import Observation

/// What the person has open over the notes of a window of the iPhone and the iPad: the question for the name of a
/// new folder, the version history of a note and the selection of notes (docs/09). The window holds it above its
/// layouts, so a rotation or a resize, which swaps the layout, keeps all of it.
@MainActor @Observable
public final class NotesDialogsModel {
    /// The note whose version history is shown.
    public var historyPath: String?
    /// The name of a new folder is being asked for, and the folder it is made in.
    public var isAskingFolderName = false
    public private(set) var newFolderParent = ""
    /// The notes of the tree are being selected, and the ones picked.
    public private(set) var isSelecting = false
    public var picked: Set<String> = []
    /// The dialog of the folder for a move of the picked notes.
    public var moving: BulkMoveModel?
    /// Why a change of the picked notes could not be made.
    public var failure: String?
    /// The name of a new note or template that a row of the tree asked for.
    public var newItem: NewItemModel?

    public init() {}

    public func askNewFolder(in parent: String) {
        newFolderParent = parent
        isAskingFolderName = true
    }

    public func startSelecting(with path: String) {
        picked = [path]
        isSelecting = true
    }

    public func finishSelecting() {
        isSelecting = false
        picked = []
        moving = nil
    }

    /// What could not be handled stays picked and is named; otherwise the selection is over.
    public func done(_ outcome: BulkOutcome, failures message: ([BulkFailure]) -> String) {
        guard !outcome.failures.isEmpty else { return finishSelecting() }
        picked = Set(outcome.failures.map(\.path))
        failure = message(outcome.failures)
    }
}
