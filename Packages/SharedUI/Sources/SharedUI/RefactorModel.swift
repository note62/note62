import Foundation
import IndexKit
import Observation
import VaultKit

/// The model of the rename and move dialog: the name (or the destination), the preview of what changes and the
/// result. The view shows what ``phase`` says.
@MainActor
@Observable
public final class RefactorModel: Identifiable {
    public enum Kind: Sendable, Equatable {
        case rename
        case move
    }

    public enum Phase: Equatable {
        /// The user types the new name (or chooses the folder).
        case input
        /// The plan is being made.
        case planning
        /// The user sees what changes and confirms.
        case preview(RefactorPreview)
        case applying
        case failed(RefactorError)
        case done(RefactorOutcome)
    }

    public let path: String
    public let kind: Kind
    /// The new name of a rename, without `.md` for a note.
    public var name: String
    /// The folder of a move (`""` is the vault itself).
    public var destinationFolder = ""
    public private(set) var phase: Phase = .input
    /// The plan is made as soon as the dialog shows (a drop has chosen the folder already).
    public var autoSubmit = false
    /// The move is the archive action: the destination is the folder of the role Archive and is not chosen.
    public internal(set) var isArchive = false
    /// There is a page to type the name or choose the folder; an archive has none, so the views offer no way back to it.
    public var hasInputStep: Bool { !isArchive }

    @ObservationIgnored private weak var session: VaultSession?
    @ObservationIgnored private var locksWhileApplying = false
    /// Removes the observer of the lock; called when the model goes (a closure that is only called, never kept).
    @ObservationIgnored private nonisolated(unsafe) var stopObservingLock: (@MainActor @Sendable () -> Void)?

    public nonisolated var id: String { "\(kind)|\(path)" }

    init(session: VaultSession, path: String, kind: Kind) {
        self.session = session
        self.path = path
        self.kind = kind
        let item = session.root.item(at: path)
        name = item?.displayName ?? VaultPath.name(of: path)
        // The preview of a change that read locked notes shows pieces of their text: it goes with the unlocking.
        stopObservingLock = session.locks.onLocked { [weak self] in self?.sessionDidLock() }
    }

    deinit {
        let stop = stopObservingLock
        Task { @MainActor in stop?() }
    }

    /// The notes were locked: a plan that read locked notes is dropped, with the pieces of text it holds.
    func sessionDidLock() {
        switch phase {
        case .preview(let preview): if preview.plan.usesLockedNotes { phase = .failed(.lockedNote) }
        // The change in progress ends with an outcome that holds the text of the locked notes it rewrote: it is
        // dropped when it arrives.
        case .applying: locksWhileApplying = true
        case .done(let outcome): if outcome.receipt.usesLockedNotes { phase = .done(outcome.discardingLockedText()) }
        default: break
        }
    }

    /// The outcome of the change; without the text of locked notes when the notes were locked meanwhile.
    private func finished(_ outcome: RefactorOutcome) -> Phase {
        defer { locksWhileApplying = false }
        return .done(locksWhileApplying ? outcome.discardingLockedText() : outcome)
    }

    /// The name of the item as the tree shows it.
    public var displayName: String { session?.root.item(at: path)?.displayName ?? VaultPath.name(of: path) }

    /// What the item is: the dialog says "note", "folder" or "file".
    public var itemKind: TreeItem.Kind { session?.root.item(at: path)?.kind ?? .note }

    public var request: RefactorRequest {
        switch kind {
        case .rename: .rename(path: path, name: name)
        case .move: .move(path: path, folder: destinationFolder)
        }
    }

    /// The new name is not empty and differs from the old one.
    public var canSubmit: Bool {
        switch kind {
        case .rename:
            let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let current = session?.root.item(at: path)?.displayName ?? ""
            return !typed.isEmpty && typed != current
        case .move:
            return VaultPath.normalized(destinationFolder) != VaultPath.normalized(VaultPath.parent(of: path))
        }
    }

    /// Called when the dialog shows: a model whose destination was chosen already (a drop, the archive) makes its plan
    /// at once, without asking for anything.
    public func startIfAutomatic() async {
        if autoSubmit, phase == .input { await submit() }
    }

    /// Makes the plan. A change that touches no other note is done at once; otherwise the preview is shown.
    public func submit() async {
        guard let session, canSubmit, phase == .input || isFailed else { return }
        phase = .planning
        do {
            let preview = try await session.planRefactor(request)
            if preview.isTrivial {
                phase = .applying
                phase = finished(try await session.applyRefactor(preview))
            } else {
                phase = .preview(preview)
            }
        } catch {
            phase = .failed(Self.describe(error))
        }
    }

    /// The user confirmed the preview.
    public func confirm() async {
        guard let session, case .preview(let preview) = phase else { return }
        phase = .applying
        do {
            phase = finished(try await session.applyRefactor(preview))
        } catch {
            phase = .failed(Self.describe(error))
        }
    }

    /// Back from the preview or from an error to the input.
    public func back() {
        switch phase {
        case .preview, .failed: if hasInputStep { phase = .input }
        default: break
        }
    }

    private var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    private static func describe(_ error: Error) -> RefactorError {
        (error as? RefactorError) ?? .other((error as NSError).localizedDescription)
    }
}
