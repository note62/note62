import Foundation
import LockKit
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
    /// A lock this device started: "mine" is the locked note at `copyPath`, the other device's edit is at `path`.
    public var mineIsCopy = false
    /// A conflict of a locked note: the resolution decides about the file at `path` only (the copy of an edit), never
    /// about the locked note.
    public var isLockConflict = false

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
    /// Too big to read and compare in the window (see ``ConflictsModel/maxTextBytes``): only the size is known.
    case tooLarge(byteCount: Int)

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
    /// When the local file was last changed (shown when the versions are not compared).
    public var mineModified: Date?
    /// When the conflict was found, that is when the remote version arrived (shown when the versions are not compared).
    public var remoteReceived: Date?
    /// The copy of the remote version next to the note (on the disk) is not what arrived: it was edited or removed.
    /// "Keep Remote" installs the stored remote version, never the copy.
    public var remoteCopyDiffers = false
    /// Mine against remote line by line, when both are texts (or the one that exists against nothing).
    public var rows: [ConflictDiffRow]

    public var isHidden: Bool { mine == .locked || remote == .locked }

    /// The versions are not compared, only their size and time are shown (not a text, or too large).
    public var isSizeOnly: Bool {
        func sizeOnly(_ content: ConflictContent) -> Bool {
            switch content {
            case .binary, .tooLarge: true
            default: false
            }
        }
        return (sizeOnly(mine) || sizeOnly(remote)) && !isHidden && mine != .undecryptable && remote != .undecryptable
    }
}

/// Why an action did not happen (the app turns it into a sentence).
public enum ConflictProblem: Sendable, Equatable {
    /// A synchronization runs; it takes a moment.
    case busy
    /// Somebody settled the conflict meanwhile (another window, another run); the list was reloaded.
    case alreadyResolved
    /// The file changed while it was being settled; nothing was changed.
    case changedMeanwhile(String)
    /// The settling failed and taking it back failed too; the file at the path stays as the settling made it.
    case rollbackFailed(String)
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

/// What the disk says about a file.
public struct ConflictFileInfo: Sendable, Equatable {
    public var size: Int64
    public var modified: Date?

    public init(size: Int64, modified: Date? = nil) {
        self.size = size
        self.modified = modified
    }
}

/// How the model reaches the engine: one call is one action, which the service runs alone, never next to a
/// synchronization (``SyncService/withConflictEngine(_:)``).
public protocol ConflictEngineAccess: Sendable {
    func withEngine<T: Sendable>(_ body: @Sendable (SyncEngine) async throws -> T) async throws -> T
}

/// An engine that nobody else uses (tests).
struct DirectConflictAccess: ConflictEngineAccess {
    let engine: @Sendable () async throws -> SyncEngine

    func withEngine<T: Sendable>(_ body: @Sendable (SyncEngine) async throws -> T) async throws -> T {
        try await body(try await engine())
    }
}

/// What the model needs from the window and the vault: whether notes are locked, the keys, the open note.
@MainActor
public struct ConflictEnvironment {
    public var isLocked: @MainActor (String) -> Bool
    /// Decrypts a locked file; `nil` while the vault is locked.
    public var decrypt: @MainActor () -> (@Sendable (Data) throws -> Data)?
    /// `false` for a path in a protected journal that is closed: it stays locked while the vault is unlocked.
    var stillOpen: @Sendable (String) -> Bool = { _ in true }
    public var noteState: @MainActor (String) -> ConflictNoteState
    /// Writes the unsaved changes of the open note through the editor; `false` when the write failed.
    public var saveNote: @MainActor (String) async -> Bool
    /// Size and time of the file at a path, read from the disk without reading the file; `nil` when it is gone.
    public var fileInfo: @MainActor (String) -> ConflictFileInfo?

    public init(
        isLocked: @escaping @MainActor (String) -> Bool = { $0.hasSuffix(".n62lock") },
        decrypt: @escaping @MainActor () -> (@Sendable (Data) throws -> Data)? = { nil },
        noteState: @escaping @MainActor (String) -> ConflictNoteState = { _ in .closed },
        saveNote: @escaping @MainActor (String) async -> Bool = { _ in true },
        fileInfo: @escaping @MainActor (String) -> ConflictFileInfo? = { _ in nil }
    ) {
        self.fileInfo = fileInfo
        self.isLocked = isLocked
        self.decrypt = decrypt
        self.noteState = noteState
        self.saveNote = saveNote
    }
}

@MainActor
@Observable
public final class ConflictsModel {
    /// The largest file (bytes) whose versions are read and compared in the window; a bigger one shows only its
    /// size, time and the choice.
    nonisolated public static let maxTextBytes = 1_000_000

    /// The biggest file that is read for the comparison. The limit is for the text: the file of a locked note is bigger
    /// than its content (Base64, tag, header), and the decrypted bytes are checked against ``maxTextBytes`` later.
    nonisolated static func fileSizeLimit(locked: Bool) -> Int {
        locked ? LockedFile.maximumContainerSize(forPlainSize: maxTextBytes) : maxTextBytes
    }
    /// The most lines of a text that are compared (the comparison is quadratic).
    nonisolated public static let maxTextLines = 20_000

    /// Open conflicts, oldest first.
    public private(set) var open: [ConflictRow] = []
    /// Conflicts settled in the last 30 days, newest first; they can be taken back.
    public private(set) var resolved: [ConflictRow] = []
    public private(set) var selection: String?
    public private(set) var preview: ConflictPreview?
    public private(set) var isLoading = false
    /// The list was read at least once (before that the window shows that it is loading, not "no conflicts").
    public private(set) var hasLoaded = false
    /// An action is in progress (the buttons are disabled).
    public private(set) var isWorking = false
    public private(set) var problem: ConflictProblem?
    /// The open note of the selected conflict has unsaved changes; they are saved (and kept in the history) before
    /// the remote version replaces the file.
    public var selectedNoteIsDirty: Bool {
        guard let row = selectedRow else { return false }
        return environment.noteState(row.path) == .dirty || environment.noteState(row.copyPath) == .dirty
    }

    @ObservationIgnored private let access: any ConflictEngineAccess
    @ObservationIgnored private let environment: ConflictEnvironment
    @ObservationIgnored private let didChange: @MainActor (_ openCount: Int) -> Void
    @ObservationIgnored private let busyRetries: Int
    @ObservationIgnored private let busyPause: Duration
    @ObservationIgnored private var previewGeneration = 0
    /// The window is closed: nothing is loaded, and nothing that was loaded meanwhile is kept.
    @ObservationIgnored private var isClosed = false

    public init(
        access: any ConflictEngineAccess, environment: ConflictEnvironment = .init(),
        busyRetries: Int = 8, busyPause: Duration = .milliseconds(400),
        didChange: @escaping @MainActor (_ openCount: Int) -> Void = { _ in }
    ) {
        self.access = access
        self.environment = environment
        self.didChange = didChange
        self.busyRetries = busyRetries
        self.busyPause = busyPause
    }

    convenience init(
        engine: @escaping @Sendable () async throws -> SyncEngine, environment: ConflictEnvironment = .init(),
        busyRetries: Int = 8, busyPause: Duration = .milliseconds(400),
        didChange: @escaping @MainActor (_ openCount: Int) -> Void = { _ in }
    ) {
        self.init(
            access: DirectConflictAccess(engine: engine), environment: environment, busyRetries: busyRetries,
            busyPause: busyPause, didChange: didChange)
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
        preview = nil
        await loadPreview()
    }

    /// Reads the list again (the service lets the engine go first to a synchronization that is running; this call
    /// waits for it).
    public func reload() async {
        guard !isClosed else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let all = try await withBusyRetry { engine in try await engine.conflicts(includeResolved: true) }
            apply(all)
            hasLoaded = true
            problem = nil
        } catch {
            problem = Self.problem(for: error)
        }
        await loadPreview()
    }

    /// The window is open (again): the list and the preview are read.
    public func windowDidOpen() async {
        isClosed = false
        await reload()
    }

    /// The window is closed: nothing that was read (and may have been decrypted) stays in memory, and a read that is
    /// still going on stores nothing when it ends.
    public func windowDidClose() {
        isClosed = true
        previewGeneration += 1
        preview = nil
    }

    /// The vault was locked or unlocked. What was decrypted for the window goes away at once (the preview of a locked
    /// note is dropped before anything else happens), then the preview is made again from what the keys allow now.
    public func vaultLockDidChange() async {
        previewGeneration += 1
        preview = nil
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

    func row(_ conflict: SyncConflict) -> ConflictRow {
        // The row of a conflict of a locked note names the note, not the copy of the edit.
        let shown = conflict.isLockConflict == true ? conflict.copyPath : conflict.path
        return ConflictRow(
            id: conflict.id, path: conflict.path, copyPath: conflict.copyPath,
            name: VaultPath.name(of: shown), folder: VaultPath.parent(of: shown),
            device: conflict.device, createdAt: Date(timeIntervalSince1970: conflict.createdAt),
            isLocked: environment.isLocked(conflict.path) || environment.isLocked(conflict.copyPath),
            resolution: conflict.resolution, resolvedAt: conflict.resolvedAt.map { Date(timeIntervalSince1970: $0) },
            mineIsCopy: conflict.editIsRemote == true, isLockConflict: conflict.isLockConflict == true)
    }

    /// What the engine gave for the preview: the sizes when a version is too large to load, else the versions.
    private enum Loaded: Sendable {
        case sizes(ConflictVersionSizes)
        case detail(ConflictDetail)
    }

    private func loadPreview() async {
        previewGeneration += 1
        let generation = previewGeneration
        guard !isClosed, let row = selectedRow else {
            preview = nil
            return
        }
        let mineInfo = environment.fileInfo(row.mineIsCopy ? row.copyPath : row.path)
        let copyInfo = environment.fileInfo(row.mineIsCopy ? row.path : row.copyPath)
        // A locked note while the vault is locked shows nothing and reads nothing.
        if row.isLocked, environment.decryptor(for: [row.path, row.copyPath]) == nil {
            preview = Self.lockedPreview(row, mine: mineInfo)
            return
        }
        do {
            let limit = Self.fileSizeLimit(locked: row.isLocked)
            let isText = Self.isText(row.path)
            // The files on the disk count too (the engine reads the current local file and the copy in `detail`).
            let mineTooBig = [mineInfo, copyInfo].contains(where: { ($0?.size ?? 0) > limit })
            let loaded = try await withBusyRetry { engine -> Loaded in
                let sizes = try await engine.versionSizes(of: row.id)
                let tooBig = [sizes.base, sizes.local, sizes.remote].contains(where: { ($0 ?? 0) > limit })
                if !isText || mineTooBig || tooBig { return .sizes(sizes) }
                return .detail(try await engine.detail(of: row.id))
            }
            guard generation == previewGeneration, !isClosed else { return }
            // The keys are asked for only now: the vault may have been locked while the engine was busy.
            let decrypt = environment.decryptor(for: [row.path, row.copyPath])
            if row.isLocked, decrypt == nil {
                preview = Self.lockedPreview(row, mine: mineInfo)
                return
            }
            let made: ConflictPreview
            switch loaded {
            case .sizes(let sizes):
                made = Self.sizeOnly(row, sizes: sizes, mine: mineInfo, copy: copyInfo, isText: isText)
            case .detail(let detail):
                made = await OffMain.job {
                    Self.makePreview(detail, row: row, decrypt: decrypt, mine: mineInfo)
                }.value
            }
            guard generation == previewGeneration, !isClosed else { return }
            // Decrypting took a while too: what was decrypted is shown only if the vault is still unlocked.
            if row.isLocked, environment.decryptor(for: [row.path, row.copyPath]) == nil {
                preview = Self.lockedPreview(row, mine: mineInfo)
            } else {
                preview = made
            }
        } catch {
            guard generation == previewGeneration, !isClosed else { return }
            preview = nil
            problem = Self.problem(for: error)
        }
    }

    private static func lockedPreview(_ row: ConflictRow, mine: ConflictFileInfo?) -> ConflictPreview {
        ConflictPreview(
            id: row.id, mine: .locked, remote: .locked, base: nil, mineChangedSinceConflict: false,
            mineModified: mine?.modified, remoteReceived: row.createdAt, rows: [])
    }

    /// Only sizes and times: not a text, or too large. The remote size is the one of the stored version (the one
    /// "Keep Remote" installs), the local one is the file as it is now.
    private static func sizeOnly(
        _ row: ConflictRow, sizes: ConflictVersionSizes, mine: ConflictFileInfo?, copy: ConflictFileInfo?,
        isText: Bool
    ) -> ConflictPreview {
        func sized(_ size: Int?) -> ConflictContent {
            guard let size else { return .missing }
            return isText ? .tooLarge(byteCount: size) : .binary(byteCount: size)
        }
        return ConflictPreview(
            id: row.id, mine: sized(mine.map { Int($0.size) }), remote: sized(sizes.remote), base: nil,
            mineChangedSinceConflict: false, mineModified: mine?.modified, remoteReceived: row.createdAt,
            remoteCopyDiffers: copy.map { Int($0.size) } != sizes.remote, rows: [])
    }

    /// Notes and other texts that the window compares (the others show only what the disk says).
    static func isText(_ path: String) -> Bool {
        let name = VaultPath.name(of: path)
        if LockedNoteName.isLocked(name) { return true }
        return ["md", "markdown", "mdown", "txt", "text", "csv", "json", "yaml", "yml", "xml", "html"]
            .contains((name as NSString).pathExtension.lowercased())
    }

    /// Decodes the versions and compares them; runs off the main thread (a large text takes a while).
    nonisolated private static func makePreview(
        _ detail: ConflictDetail, row: ConflictRow, decrypt: (@Sendable (Data) throws -> Data)?,
        mine mineInfo: ConflictFileInfo?
    ) -> ConflictPreview {
        func content(_ data: Data?) -> ConflictContent {
            guard let data else { return .missing }
            var plain = data
            if row.isLocked {
                // A locked note shows nothing without the key: not even a prefix of the encrypted bytes.
                guard let decrypt else { return .locked }
                guard let decrypted = try? decrypt(data) else { return .undecryptable }
                plain = decrypted
            }
            if plain.count > maxTextBytes { return .tooLarge(byteCount: plain.count) }
            guard let text = String(data: plain, encoding: .utf8) else { return .binary(byteCount: plain.count) }
            return .text(text)
        }
        var mine = content(detail.currentLocal)
        var remote = content(detail.remote)
        var base: String?
        if let data = detail.base, !row.isLocked { base = content(data).text }
        var rows: [ConflictDiffRow] = []
        // A side that is gone (the note deleted or moved here) is compared with nothing, so that the other is shown.
        let oneSideGone = (mine == .missing && remote.text != nil) || (remote == .missing && mine.text != nil)
        if oneSideGone {
            let text = mine.text ?? remote.text ?? ""
            if lineCount(text) > maxTextLines {
                if mine.text != nil { mine = .tooLarge(byteCount: text.utf8.count) }
                if remote.text != nil { remote = .tooLarge(byteCount: text.utf8.count) }
                base = nil
            } else {
                rows = ConflictDiff.rows(mine: mine.text ?? "", remote: remote.text ?? "")
            }
        } else if let left = mine.text, let right = remote.text {
            if lineCount(left) > maxTextLines || lineCount(right) > maxTextLines {
                mine = .tooLarge(byteCount: left.utf8.count)
                remote = .tooLarge(byteCount: right.utf8.count)
                base = nil
            } else {
                rows = ConflictDiff.rows(mine: left, remote: right)
            }
        }
        if let text = base, lineCount(text) > maxTextLines { base = nil }
        return ConflictPreview(
            id: row.id, mine: mine, remote: remote, base: base,
            mineChangedSinceConflict: detail.currentLocal != nil && detail.currentLocal != detail.local,
            mineModified: mineInfo?.modified, remoteReceived: row.createdAt,
            remoteCopyDiffers: detail.currentCopy != detail.remote, rows: rows)
    }

    nonisolated private static func lineCount(_ text: String) -> Int { text.utf8.reduce(0) { $1 == 10 ? $0 + 1 : $0 } }

    // MARK: Actions

    /// Settles the selected conflict. The open note is saved through the editor first, so that nothing typed is
    /// lost: what the resolution replaces goes to the history of the engine.
    public func resolve(_ choice: ConflictChoice) async {
        guard let row = selectedRow, row.isOpen, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        problem = nil
        let touched = Self.pathsToSave(for: choice, in: row)
        guard await saveNotes(at: touched) else { return }
        do {
            try await withBusyRetry { engine in try await engine.resolve(row.id, with: choice.resolution) }
        } catch {
            await failed(error)
            return
        }
        selection = open.first { $0.id != row.id }?.id
        await reload()
    }

    /// The notes that are written to disk before the resolution: every file it replaces, trashes or discards, so
    /// that an unsaved change in an editor (also in another window) is kept in the history or stops the resolution.
    nonisolated static func pathsToSave(for choice: ConflictChoice, in row: ConflictRow) -> [String] {
        var paths = choice == .keepRemote ? [row.path, row.copyPath] : choice == .keepMine ? [row.copyPath] : []
        if row.isLockConflict {
            // The engine discards the copy of the edit at `path`: when the other device made the lock (the edit is
            // mine) "keep remote" does, when this device made it (the edit is the other one's) "keep mine" does.
            let discards = (choice == .keepMine && row.mineIsCopy) || (choice == .keepRemote && !row.mineIsCopy)
            if discards, !paths.contains(row.path) { paths.append(row.path) }
        }
        return paths
    }

    /// Takes back a resolution (only possible while the file still has what the resolution made of it).
    public func undo(_ id: String) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        problem = nil
        // Undo writes the file again like a resolution does: the open note goes through the editor first.
        if let row = (open + resolved).first(where: { $0.id == id }), row.resolution != .keepBoth {
            guard await saveNotes(at: [row.path]) else { return }
        }
        do {
            try await withBusyRetry { engine in try await engine.undoResolution(of: id) }
        } catch {
            await failed(error)
            return
        }
        selection = id
        await reload()
    }

    public func dismissProblem() { problem = nil }

    // MARK: Internals

    /// Writes the unsaved changes of the open notes at `paths` through the editor; `false` (and the problem set)
    /// when a note could not be saved or the editor has a conflict of its own.
    private func saveNotes(at paths: [String]) async -> Bool {
        for path in paths {
            switch environment.noteState(path) {
            case .closed, .clean: continue
            case .blocked:
                problem = .unsavedNote(path)
                return false
            case .dirty:
                if await !environment.saveNote(path) {
                    problem = .unsavedNote(path)
                    return false
                }
            }
        }
        return true
    }

    /// An action stopped with an error. The engine may have done a part of it (the file replaced, the copy not yet
    /// moved), so the list and the preview are read again and show what is true now.
    private func failed(_ error: any Error) async {
        let failure = Self.problem(for: error)
        if failure != .busy { await reload() }
        problem = failure
    }

    /// Runs `body` on the engine, as one action of the service; while a synchronization or another change of the
    /// account is in the way the call is repeated after a pause (the engine is taken anew each time).
    private func withBusyRetry<T: Sendable>(_ body: @Sendable (SyncEngine) async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try await access.withEngine(body)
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
            case .rollbackFailed(let path): return .rollbackFailed(path)
            case .contentMissing: return .contentMissing
            case .notForLockedNote:
                return .other(String(localized: "This choice is not available for a protected note."))
            }
        default:
            return .other((error as NSError).localizedDescription)
        }
    }
}
