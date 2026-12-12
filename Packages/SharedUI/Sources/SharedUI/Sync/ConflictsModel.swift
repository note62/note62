import Foundation
import Observation
import SyncKit
import VaultKit

// The conflict window of synchronization (docs/06, docs/09): the list of conflicts of the engine, the two versions
// side by side and the three ways to settle one. The model works on `SyncEngine` and never writes a file itself.

/// What the user chooses for a conflict.
public enum ConflictChoice: Sendable, Equatable, CaseIterable {
    /// "Ponechat moje": the local file stays, the copy with the remote version goes to the trash.
    case keepMine
    /// "Ponechat vzdálené": the remote version replaces the local file, the copy goes to the trash.
    case keepRemote
    /// "Ponechat obě": both files stay as ordinary notes.
    case keepBoth

    var resolution: SyncKit.ConflictResolution {
        switch self {
        case .keepMine: .keepMine
        case .keepRemote: .keepRemote
        case .keepBoth: .keepBoth
        }
    }
}

/// A conflict in the list.
public struct ConflictRow: Identifiable, Sendable, Equatable {
    public let id: String
    public var path: String
    public var copyPath: String
    /// The file name of the note (without its folder).
    public var name: String
    /// The folder of the note, empty for the root of the vault.
    public var folder: String
    public var device: String
    public var createdAt: Date
    /// A locked note: its content is shown only while the vault is unlocked.
    public var isLocked: Bool
    /// `nil` while the conflict is open.
    public var resolution: ConflictResolutionKind?
    public var resolvedAt: Date?

    public var isOpen: Bool { resolution == nil }
}

/// What one side of the comparison holds.
public enum ConflictContent: Sendable, Equatable {
    case text(String)
    /// Not a text (an image, an archive): only the size is known.
    case binary(byteCount: Int)
    /// A locked note while the vault is locked: nothing is decrypted, nothing is shown.
    case locked
    /// A locked note that the unlocked keys cannot open.
    case undecryptable
    /// The file is gone (deleted since the conflict was found, or the content is no longer stored).
    case missing

    public var text: String? {
        if case .text(let text) = self { return text }
        return nil
    }
}

/// The versions of a conflict for the window.
public struct ConflictPreview: Sendable, Equatable {
    public var id: String
    /// What is in the local file now (the user may have kept editing after the conflict was found).
    public var mine: ConflictContent
    /// The remote version at the time of the conflict.
    public var remote: ConflictContent
    /// The last synchronized version, only for a text that had one.
    public var base: String?
    /// The local file changed after the conflict was found.
    public var mineChangedSinceConflict: Bool
    /// When the local file was last changed (shown for files that are not texts).
    public var mineModified: Date?
    /// When the conflict was found, that is when the remote version arrived (shown for files that are not texts).
    public var remoteReceived: Date?
    /// Mine against remote line by line, when both are texts.
    public var rows: [ConflictDiffRow]

    public var isHidden: Bool { mine == .locked || remote == .locked }
}

/// Why an action did not happen (the app turns it into a sentence).
public enum ConflictProblem: Sendable, Equatable {
    /// A synchronization runs; it takes a moment.
    case busy
    /// Somebody settled the conflict meanwhile (another window, another run); the list was reloaded.
    case alreadyResolved
    /// The file changed while it was being settled; nothing was changed.
    case changedMeanwhile(String)
    /// The note is open with unsaved changes that could not be saved, so the file stays as it is.
    case unsavedNote(String)
    /// The content of a version is no longer stored.
    case contentMissing
    case other(String)
}

/// The note that the conflict touches, as the editor sees it.
public enum ConflictNoteState: Sendable, Equatable {
    case closed
    case clean
    /// Open with unsaved changes.
    case dirty
    /// Open and the editor has its own unresolved conflict with the file on disk.
    case blocked
}

/// What the model needs from the window and the vault: whether notes are locked, the keys, the open note.
@MainActor
public struct ConflictEnvironment {
    public var isLocked: @MainActor (String) -> Bool
    /// Decrypts a locked file; `nil` while the vault is locked.
    public var decrypt: @MainActor () -> (@Sendable (Data) throws -> Data)?
    public var noteState: @MainActor (String) -> ConflictNoteState
    /// Writes the unsaved changes of the open note through the editor; `false` when the write failed.
    public var saveNote: @MainActor (String) async -> Bool
    /// When the file at a path was last changed; `nil` when unknown.
    public var modified: @MainActor (String) -> Date?

    public init(
        isLocked: @escaping @MainActor (String) -> Bool = { $0.hasSuffix(".n62lock") },
        decrypt: @escaping @MainActor () -> (@Sendable (Data) throws -> Data)? = { nil },
        noteState: @escaping @MainActor (String) -> ConflictNoteState = { _ in .closed },
        saveNote: @escaping @MainActor (String) async -> Bool = { _ in true },
        modified: @escaping @MainActor (String) -> Date? = { _ in nil }
    ) {
        self.modified = modified
        self.isLocked = isLocked
        self.decrypt = decrypt
        self.noteState = noteState
        self.saveNote = saveNote
    }
}

@MainActor
@Observable
public final class ConflictsModel {
    /// Open conflicts, oldest first.
    public private(set) var open: [ConflictRow] = []
    /// Conflicts settled in the last 30 days, newest first; they can be taken back.
    public private(set) var resolved: [ConflictRow] = []
    public private(set) var selection: String?
    public private(set) var preview: ConflictPreview?
    public private(set) var isLoading = false
    /// An action is in progress (the buttons are disabled).
    public private(set) var isWorking = false
    public private(set) var problem: ConflictProblem?
    /// The open note of the selected conflict has unsaved changes; they are saved (and kept in the history) before
    /// the remote version replaces the file.
    public var selectedNoteIsDirty: Bool {
        guard let row = selectedRow else { return false }
        return environment.noteState(row.path) == .dirty || environment.noteState(row.copyPath) == .dirty
    }

    @ObservationIgnored private let engine: @Sendable () async throws -> SyncEngine
    @ObservationIgnored private let environment: ConflictEnvironment
    @ObservationIgnored private let didChange: @MainActor (_ openCount: Int) -> Void
    @ObservationIgnored private let busyRetries: Int
    @ObservationIgnored private let busyPause: Duration
    @ObservationIgnored private var previewGeneration = 0

    public init(
        engine: @escaping @Sendable () async throws -> SyncEngine, environment: ConflictEnvironment = .init(),
        busyRetries: Int = 8, busyPause: Duration = .milliseconds(400),
        didChange: @escaping @MainActor (_ openCount: Int) -> Void = { _ in }
    ) {
        self.engine = engine
        self.environment = environment
        self.didChange = didChange
        self.busyRetries = busyRetries
        self.busyPause = busyPause
    }

    public var selectedRow: ConflictRow? {
        guard let selection else { return nil }
        return (open + resolved).first { $0.id == selection }
    }

    // MARK: Loading

    /// Shows the conflict `id` (the list, the user).
    public func select(_ id: String?) async {
        guard id != selection else { return }
        selection = id
        await loadPreview()
    }

    /// Reads the list again (the engine is busy while a synchronization runs: it waits a little).
    public func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let all = try await withBusyRetry { engine in try await engine.conflicts(includeResolved: true) }
            apply(all)
            if problem == .busy { problem = nil }
        } catch {
            problem = Self.problem(for: error)
        }
        await loadPreview()
    }

    private func apply(_ all: [SyncConflict]) {
        let rows = all.map(row)
        open = rows.filter(\.isOpen).sorted { $0.createdAt < $1.createdAt }
        resolved = rows.filter { !$0.isOpen }.sorted {
            ($0.resolvedAt ?? .distantPast) > ($1.resolvedAt ?? .distantPast)
        }
        if let selection, !(open + resolved).contains(where: { $0.id == selection }) { self.selection = nil }
        if selection == nil { selection = open.first?.id }
        didChange(open.count)
    }

    private func row(_ conflict: SyncConflict) -> ConflictRow {
        ConflictRow(
            id: conflict.id, path: conflict.path, copyPath: conflict.copyPath,
            name: VaultPath.name(of: conflict.path), folder: VaultPath.parent(of: conflict.path),
            device: conflict.device, createdAt: Date(timeIntervalSince1970: conflict.createdAt),
            isLocked: environment.isLocked(conflict.path) || environment.isLocked(conflict.copyPath),
            resolution: conflict.resolution, resolvedAt: conflict.resolvedAt.map { Date(timeIntervalSince1970: $0) })
    }

    private func loadPreview() async {
        previewGeneration += 1
        let generation = previewGeneration
        guard let row = selectedRow else {
            preview = nil
            return
        }
        do {
            let detail = try await withBusyRetry { engine in try await engine.detail(of: row.id) }
            guard generation == previewGeneration else { return }
            preview = makePreview(detail, row: row)
        } catch {
            guard generation == previewGeneration else { return }
            preview = nil
            problem = Self.problem(for: error)
        }
    }

    private func makePreview(_ detail: ConflictDetail, row: ConflictRow) -> ConflictPreview {
        let locked = row.isLocked
        let decrypt = environment.decrypt()
        func content(_ data: Data?) -> ConflictContent {
            guard let data else { return .missing }
            var plain = data
            if locked {
                // A locked note shows nothing without the key: not even a prefix of the encrypted bytes.
                guard let decrypt else { return .locked }
                guard let decrypted = try? decrypt(data) else { return .undecryptable }
                plain = decrypted
            }
            guard let text = String(data: plain, encoding: .utf8) else { return .binary(byteCount: plain.count) }
            return .text(text)
        }
        let mine = content(detail.currentLocal)
        let remote = content(detail.remote)
        var base: String?
        if let data = detail.base, !locked { base = content(data).text }
        var rows: [ConflictDiffRow] = []
        if let left = mine.text, let right = remote.text { rows = ConflictDiff.rows(mine: left, remote: right) }
        return ConflictPreview(
            id: row.id, mine: mine, remote: remote, base: base,
            mineChangedSinceConflict: detail.currentLocal != nil && detail.currentLocal != detail.local,
            mineModified: environment.modified(row.path), remoteReceived: row.createdAt, rows: rows)
    }

    // MARK: Actions

    /// Settles the selected conflict. The open note is saved through the editor first, so that nothing typed is
    /// lost: what the resolution replaces goes to the history of the engine.
    public func resolve(_ choice: ConflictChoice) async {
        guard let row = selectedRow, row.isOpen, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        problem = nil
        let touched = choice == .keepRemote ? [row.path, row.copyPath] : choice == .keepMine ? [row.copyPath] : []
        for path in touched {
            switch environment.noteState(path) {
            case .closed, .clean: continue
            case .blocked:
                problem = .unsavedNote(path)
                return
            case .dirty:
                if await !environment.saveNote(path) {
                    problem = .unsavedNote(path)
                    return
                }
            }
        }
        do {
            try await withBusyRetry { engine in try await engine.resolve(row.id, with: choice.resolution) }
        } catch {
            problem = Self.problem(for: error)
            if problem == .alreadyResolved { await reload() }
            return
        }
        let next = open.first { $0.id != row.id }?.id
        selection = next
        await reload()
    }

    /// Takes back a resolution (only possible while the file still has what the resolution made of it).
    public func undo(_ id: String) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        problem = nil
        do {
            try await withBusyRetry { engine in try await engine.undoResolution(of: id) }
        } catch {
            problem = Self.problem(for: error)
            return
        }
        selection = id
        await reload()
    }

    public func dismissProblem() { problem = nil }

    // MARK: Internals

    /// Runs `body` on the engine; while the engine is busy with a synchronization the call is repeated after a pause.
    private func withBusyRetry<T: Sendable>(_ body: @Sendable (SyncEngine) async throws -> T) async throws -> T {
        let engine = try await engine()
        var attempt = 0
        while true {
            do {
                return try await body(engine)
            } catch ConflictError.busy where attempt < busyRetries {
                attempt += 1
                try await Task.sleep(for: busyPause)
            }
        }
    }

    static func problem(for error: any Error) -> ConflictProblem {
        switch error {
        case let error as ConflictError:
            switch error {
            case .busy: return .busy
            case .notOpen, .notFound, .notResolved: return .alreadyResolved
            case .changedMeanwhile(let path): return .changedMeanwhile(path)
            case .contentMissing: return .contentMissing
            }
        default:
            return .other((error as NSError).localizedDescription)
        }
    }
}
