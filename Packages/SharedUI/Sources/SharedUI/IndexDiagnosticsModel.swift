import Foundation
import IndexKit
import Observation
import VaultKit

/// The "Index and disk" check of Settings › Diagnostics (docs/09, docs/01): compares the notes of the index with a
/// fresh walk of the vault and keeps what the pane shows. The check starts only when the user asks, runs off the main
/// thread and changes nothing. The result holds paths and reasons, never the content of a note.
@MainActor
@Observable
public final class IndexDiagnosticsModel {
    public enum State: Equatable, Sendable {
        /// No vault is open in the window the settings follow.
        case noVault
        /// A vault is open and nothing was checked yet.
        case idle
        case running
        case finished(IndexComparison)
        /// The check failed (the text is for the user).
        case failed(String)
    }

    /// The most differences of one side the pane lists (a vault with thousands of them would make the pane
    /// unusable; the counts above the list stay exact).
    public static let listLimit = 200

    public private(set) var state: State

    /// The vault and its index, `nil` while no vault is open (or the index has not been opened yet).
    @ObservationIgnored private let source: @MainActor () -> Subject?
    @ObservationIgnored private let hasVault: @MainActor () -> Bool
    @ObservationIgnored private let indexIsUpToDate: @MainActor () -> Bool
    @ObservationIgnored private var task: Task<Void, Never>?

    struct Subject: Sendable {
        var vault: Vault
        var index: VaultIndex
    }

    /// Follows the vault of `session` (`nil` when none is open).
    public convenience init(session: VaultSession?) {
        self.init(
            hasVault: { session != nil },
            source: {
                guard let session, let index = session.index else { return nil }
                return Subject(vault: session.vault, index: index)
            },
            indexIsUpToDate: { Self.indexIsUpToDate(in: session) })
    }

    /// The index of `session` is open and no run fills it: neither the first one nor one for changes on the disk
    /// (those leave `indexState` at `.ready` and report through the progress).
    static func indexIsUpToDate(in session: VaultSession?) -> Bool {
        guard let session else { return false }
        return session.indexState == .ready && !session.isIndexing
    }

    init(
        hasVault: @escaping @MainActor () -> Bool, source: @escaping @MainActor () -> Subject?,
        indexIsUpToDate: @escaping @MainActor () -> Bool = { true }
    ) {
        self.hasVault = hasVault
        self.source = source
        self.indexIsUpToDate = indexIsUpToDate
        state = hasVault() ? .idle : .noVault
    }

    public var isRunning: Bool { state == .running }

    /// The button works when a vault is open and no check runs.
    public var canRun: Bool { hasVault() && !isRunning }

    /// The index is still being brought up to date, so a difference may be gone by the end of that run.
    public var indexIsBusy: Bool {
        if case .finished = state { return !indexIsUpToDate() }
        return false
    }

    public var comparison: IndexComparison? {
        if case .finished(let comparison) = state { comparison } else { nil }
    }

    /// The differences the pane lists, per side, cut to ``listLimit``.
    public var indexOnlyShown: [IndexComparison.Entry] { Array((comparison?.indexOnly ?? []).prefix(Self.listLimit)) }
    public var diskOnlyShown: [IndexComparison.Entry] { Array((comparison?.diskOnly ?? []).prefix(Self.listLimit)) }

    /// How many differences of both sides the lists leave out.
    public var hiddenEntries: Int {
        guard let comparison else { return 0 }
        return comparison.entries.count - indexOnlyShown.count - diskOnlyShown.count
    }

    /// Starts the check (the button). Ignored while one runs.
    public func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            await self?.run()
            self?.task = nil
        }
    }

    /// Runs the check and returns when it is over.
    func run() async {
        guard canRun else { return }
        guard let subject = source() else {
            state = .failed(IndexDiagnosticsText.indexNotReady)
            return
        }
        state = .running
        do {
            // Off the main thread and off the cooperative pool's cap: walking a big vault blocks for a while.
            let comparison = try await Task.detached(priority: .userInitiated) {
                try await subject.index.compareNotes(with: subject.vault)
            }.value
            state = .finished(comparison)
        } catch {
            state = .failed(VaultSession.indexFailureText(error))
        }
    }
}
